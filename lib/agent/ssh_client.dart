// 远程工作区 SSH/SFTP 客户端 —— 内置纯 Dart SSH 协议栈（dartssh2 2.14.0）。
//
// 【为什么不走终端 ssh 命令】
//   用户终端 proot 里不一定装 openssh / sshpass；且外部 ssh 命令密码交互麻烦、
//   二进制传输（zip/图片）容易被 shell 转义搞坏。
//   内置 dartssh2 直接在 App 进程内完成 TCP + SSH 握手 + 认证 + SFTP 协议，
//   零外部命令依赖，arm64 / arm32 / x86_64 与桌面端通用。
//
// 【为什么锁 dartssh2 2.14.0】
//   2.14 是最后一代依赖 pointycastle ^3.9.1 的版本，与项目原有
//   encrypt 5.0.3（pointycastle ^3.6.2）完全兼容；2.15+ 升到 pointycastle ^4 冲突。
//
// 【2.14 源码接口铁律（已逐行核对 lib/src/ 源码）】
//   · SSHClient.close() 返回 void（不 await）
//   · SftpClient.close() 返回 void；SftpFile.close() 返回 Future<void>
//   · 无 handshakeTimeout / authTimeout 参数 → 用 .timeout() 包 authenticated
//   · 无 waitForExit() → 用 session.done + Future.delayed 竞速 + session.exitCode
//   · onVerifyHostKey(type, Uint8List fingerprint) 中 fingerprint 为 MD5 字节数组，
//     用 base64Encode 存比较，显示用 hex 冒号分隔
//   · 私钥 SSHKeyPair.fromPem(pem, [passphrase]) 静态方法
import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';

import '../data/remote_workspace_store.dart';

class SshHostKeyChangedException implements Exception {
  SshHostKeyChangedException(this.expected, this.actual);
  final String expected;
  final String actual;
  @override
  String toString() => '主机公钥已变更！期望 $expected，实际 $actual（请确认是否重装系统或网络被劫持）';
}

class SshProbeResult {
  const SshProbeResult({
    required this.fingerprintHex,
    required this.fingerprintB64,
    required this.hostKeyType,
    this.homeDir = '',
    this.shell = '',
    this.remoteDirExists = false,
  });
  final String fingerprintHex;
  final String fingerprintB64;
  final String hostKeyType;
  final String homeDir;
  final String shell;
  final bool remoteDirExists;
}

class SshCommandResult {
  const SshCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    this.timedOut = false,
    this.truncated = false,
  });
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;
  final bool truncated;
}

class SshConnection {
  SshConnection._(this.client, this.config, this.fingerprintB64, this.fingerprintHex);

  final SSHClient client;
  final RemoteWorkspaceConfig config;
  final String fingerprintB64;
  final String fingerprintHex;
  bool _closed = false;

  bool get isConnected => !_closed && !client.isClosed;

  static String bytesToHex(Uint8ListLikeHex bytes) {
    final sb = StringBuffer();
    for (var i = 0; i < bytes.length; i++) {
      if (i > 0) sb.write(':');
      sb.write(bytes[i].toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// 打开并认证 SSH 连接。
  /// - 未存指纹：先允许连接拿到真实主机公钥指纹（TOFU 首连信任并返回给调用方保存）。
  /// - 已存指纹：严格比对 base64，不一致抛 [SshHostKeyChangedException]。
  static Future<SshConnection> open(RemoteWorkspaceConfig cfg) async {
    final socket = await SSHSocket.connect(cfg.host, cfg.port)
        .timeout(const Duration(seconds: 15));
    final expectedB64 = cfg.hostKeyFingerprint.trim();
    String gotB64 = '';
    String gotHex = '';
    String gotType = 'ssh';
    String? mismatchB64;

    SSHClient? client;
    try {
      client = SSHClient(
        socket,
        username: cfg.username,
        keepAliveInterval: const Duration(seconds: 15),
        onVerifyHostKey: (type, fpBytes) {
          gotType = type;
          gotB64 = base64Encode(fpBytes);
          gotHex = bytesToHex(fpBytes);
          if (expectedB64.isEmpty) return true;
          if (gotB64 != expectedB64) {
            mismatchB64 = gotHex;
            return false;
          }
          return true;
        },
        onPasswordRequest: cfg.authType == RemoteAuthType.password
            ? () => cfg.password
            : null,
        identities: cfg.authType == RemoteAuthType.privateKey &&
                cfg.privateKey.trim().isNotEmpty
            ? SSHKeyPair.fromPem(
                cfg.privateKey.trim(),
                cfg.passphrase.isEmpty ? null : cfg.passphrase,
              )
            : null,
      );
      await client.authenticated.timeout(const Duration(seconds: 20));
      if (mismatchB64 != null) {
        client.close();
        throw SshHostKeyChangedException(expectedB64, mismatchB64!);
      }
      return SshConnection._(client, cfg, gotB64, gotHex);
    } catch (e) {
      try {
        client?.close();
      } catch (_) {}
      rethrow;
    }
  }

  static Future<SshProbeResult> probe(RemoteWorkspaceConfig cfg) async {
    final conn = await open(cfg);
    try {
      final home = await conn.exec('pwd', timeoutMs: 8000);
      final shell = await conn.exec('command -v bash || command -v sh', timeoutMs: 8000);
      final rd = cfg.remoteDir.trim().isEmpty ? '.' : cfg.remoteDir.trim();
      final rdRes = await conn.exec('test -d ${shellQuote(rd)} && echo yes || echo no', timeoutMs: 8000);
      final shellLines = shell.stdout.trim().split('\n').where((s) => s.trim().isNotEmpty).toList();
      return SshProbeResult(
        fingerprintHex: conn.fingerprintHex,
        fingerprintB64: conn.fingerprintB64,
        hostKeyType: 'ssh',
        homeDir: home.stdout.trim(),
        shell: shellLines.isEmpty ? '/bin/sh' : shellLines.last.trim(),
        remoteDirExists: rdRes.stdout.trim() == 'yes',
      );
    } finally {
      await conn.close();
    }
  }

  Future<SshCommandResult> exec(
    String command, {
    int timeoutMs = 60000,
    int maxStdout = 32768,
    int maxStderr = 16384,
  }) async {
    final rd = config.remoteDir.trim().isEmpty ? '.' : config.remoteDir.trim();
    final full = 'cd ${shellQuote(rd)} && $command';
    final session = await client.execute(full);
    final out = StringBuffer();
    final err = StringBuffer();
    var truncated = false;
    final subOut = session.stdout.listen((chunk) {
      final s = utf8.decode(chunk, allowMalformed: true);
      if (out.length < maxStdout) {
        out.write(s.length > maxStdout - out.length ? s.substring(0, maxStdout - out.length) : s);
      } else {
        truncated = true;
      }
    });
    final subErr = session.stderr.listen((chunk) {
      final s = utf8.decode(chunk, allowMalformed: true);
      if (err.length < maxStderr) {
        err.write(s.length > maxStderr - err.length ? s.substring(0, maxStderr - err.length) : s);
      } else {
        truncated = true;
      }
    });

    var timedOut = false;
    try {
      await Future.any<void>([
        session.done,
        Future<void>.delayed(Duration(milliseconds: timeoutMs), () => timedOut = true),
      ]);
      if (timedOut) {
        session.kill(SSHSignal.KILL);
        session.close();
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
    } catch (_) {
      session.close();
    } finally {
      await subOut.cancel();
      await subErr.cancel();
    }
    return SshCommandResult(
      exitCode: session.exitCode ?? (timedOut ? -1 : 0),
      stdout: out.toString(),
      stderr: err.toString(),
      timedOut: timedOut,
      truncated: truncated,
    );
  }

  Future<SftpClient> sftp() => client.sftp();

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      client.close();
    } catch (_) {}
  }

  static String shellQuote(String s) => "'" + s.replaceAll("'", "'\\''") + "'";
}

typedef Uint8ListLikeHex = List<int>;

/// 按 workspaceId 缓存连接的连接池（空闲 60 秒自动断开回收）。
class SshPool {
  SshPool._();
  static final SshPool instance = SshPool._();

  static const _idleTimeout = Duration(seconds: 60);
  final Map<String, _PoolEntry> _cache = {};

  Future<SshConnection> get(String workspaceId, RemoteWorkspaceConfig cfg) async {
    final now = DateTime.now();
    _cache.removeWhere((_, e) {
      if (now.difference(e.lastUsed) > _idleTimeout || !e.conn.isConnected) {
        e.conn.close();
        return true;
      }
      return false;
    });
    final hit = _cache[workspaceId];
    if (hit != null && hit.conn.isConnected) {
      hit.lastUsed = now;
      return hit.conn;
    }
    final conn = await SshConnection.open(cfg);
    _cache[workspaceId] = _PoolEntry(conn, now);
    return conn;
  }

  void evict(String workspaceId) {
    final e = _cache.remove(workspaceId);
    e?.conn.close();
  }

  void closeAll() {
    for (final e in _cache.values) {
      e.conn.close();
    }
    _cache.clear();
  }
}

class _PoolEntry {
  _PoolEntry(this.conn, this.lastUsed);
  final SshConnection conn;
  DateTime lastUsed;
}