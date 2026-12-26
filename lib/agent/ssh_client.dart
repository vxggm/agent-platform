// 远程工作区 SSH/SFTP 客户端 —— 基于 dartssh2 4.5.0（纯 Dart）。
// 对应一代 data/ssh/SshClient.kt（JSch），接口语义对齐：
//   probe / exec / sftp listdir / read / write / ensureParent
//
// 安全：hostKey 校验走 onVerifyHostKey，未保存指纹时抛
// SshUnknownHostKeyException（把指纹交给 UI 让用户确认，再 trustHostKey）。
// 已保存指纹但不一致时抛 SshHostKeyChangedException。
import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';

import '../data/remote_workspace_store.dart';

class SshUnknownHostKeyException implements Exception {
  SshUnknownHostKeyException(this.type, this.fingerprint);
  final String type;
  final String fingerprint;
  @override
  String toString() => '首次连接，需要确认主机公钥：$type $fingerprint';
}

class SshHostKeyChangedException implements Exception {
  SshHostKeyChangedException(this.expected, this.actual);
  final String expected;
  final String actual;
  @override
  String toString() => '主机公钥已变更（期望 $expected，实际 $actual）';
}

class SshProbeResult {
  const SshProbeResult({
    required this.hostKeyFingerprint,
    required this.hostKeyType,
    this.homeDir = '',
    this.shell = '',
    this.remoteDirExists = false,
  });
  final String hostKeyFingerprint;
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
  SshConnection._(this.client, this.config, this.hostKeyFingerprint);

  final SSHClient client;
  final RemoteWorkspaceConfig config;
  final String hostKeyFingerprint;
  bool _closed = false;
  bool get isConnected => !_closed && !client.isClosed;

  /// 打开连接并认证。hostKey 不匹配时抛专门异常供 UI 处理。
  static Future<SshConnection> open(RemoteWorkspaceConfig cfg) async {
    final seen = <String>[];
    final socket = await SSHSocket.connect(cfg.host, cfg.port).timeout(
      const Duration(seconds: 15),
      onTimeout: () => throw TimeoutException('SSH 连接超时', const Duration(seconds: 15)),
    );
    final expected = cfg.hostKeyFingerprint.trim();
    String? unknownType;
    String? unknownFp;
    String? changedFp;
    SSHClient? client;
    try {
      client = SSHClient(
        socket,
        username: cfg.username,
        handshakeTimeout: const Duration(seconds: 15),
        authTimeout: const Duration(seconds: 15),
        keepAliveInterval: const Duration(seconds: 15),
        onVerifyHostKey: (type, fingerprint) {
          final fp = utf8.decode(fingerprint);
          seen.add(type);
          // 返回 false 让 dartssh2 干净关闭握手，再在下面按原因抛专门异常，
          // 避免在 callback 里抛异常被库内部包装成 SSHHostkeyError。
          if (expected.isEmpty) {
            unknownType = type;
            unknownFp = fp;
            return false;
          }
          if (fp != expected) {
            changedFp = fp;
            return false;
          }
          return true;
        },
        onPasswordRequest: cfg.authType == RemoteAuthType.password
            ? () => cfg.password
            : null,
        identities: cfg.authType == RemoteAuthType.privateKey &&
                cfg.privateKey.trim().isNotEmpty
            ? SSHKeyPair.fromPem(cfg.privateKey.trim(), cfg.passphrase.isEmpty ? null : cfg.passphrase)
            : null,
      );
      await client.authenticated;
      return SshConnection._(
        client,
        cfg,
        seen.isNotEmpty ? seen.first : expected,
      );
    } catch (e) {
      try {
        await client?.close();
      } catch (_) {}
      if (unknownFp != null) {
        throw SshUnknownHostKeyException(unknownType ?? 'ssh', unknownFp!);
      }
      if (changedFp != null) {
        throw SshHostKeyChangedException(expected, changedFp!);
      }
      rethrow;
    }
  }

  /// 探测连接（返回主机指纹 + home/shell/remoteDir 是否存在）。
  static Future<SshProbeResult> probe(RemoteWorkspaceConfig cfg) async {
    final conn = await open(cfg);
    try {
      final home = await conn.exec('pwd', timeoutMs: 8000);
      final shell = await conn.exec('command -v bash || command -v sh', timeoutMs: 8000);
      final rd = cfg.remoteDir.trim().isEmpty ? '.' : cfg.remoteDir.trim();
      final rdRes = await conn.exec(
        'test -d ${_shellQuote(rd)} && echo yes || echo no',
        timeoutMs: 8000,
      );
      return SshProbeResult(
        hostKeyFingerprint: conn.hostKeyFingerprint,
        hostKeyType: 'ssh',
        homeDir: home.stdout.trim(),
        shell: shell.stdout.trim().split('\n').lastOrNull ?? '',
        remoteDirExists: rdRes.stdout.trim() == 'yes',
      );
    } finally {
      await conn.close();
    }
  }

  /// 执行命令（先 cd 到 remoteDir）。
  Future<SshCommandResult> exec(
    String command, {
    int timeoutMs = 60000,
    int maxStdout = 8000,
    int maxStderr = 4000,
  }) async {
    final rd = config.remoteDir.trim().isEmpty ? '.' : config.remoteDir.trim();
    final full = 'cd ${_shellQuote(rd)} && $command';
    final session = await client.execute(full);
    final out = StringBuffer();
    final err = StringBuffer();
    var truncated = false;
    var timedOut = false;
    final subOut = session.stdout.listen((chunk) {
      final s = utf8.decode(chunk, allowMalformed: true);
      if (out.length < maxStdout) {
        out.write(s.length > maxStdout - out.length
            ? s.substring(0, maxStdout - out.length)
            : s);
      } else {
        truncated = true;
      }
    });
    final subErr = session.stderr.listen((chunk) {
      final s = utf8.decode(chunk, allowMalformed: true);
      if (err.length < maxStderr) {
        err.write(s.length > maxStderr - err.length
            ? s.substring(0, maxStderr - err.length)
            : s);
      } else {
        truncated = true;
      }
    });
    var exitCode = -1;
    try {
      final code = await session.waitForExit(
        timeout: Duration(milliseconds: timeoutMs),
      );
      if (code == null) {
        timedOut = true;
        session.kill(SSHSignal.KILL);
      } else {
        exitCode = code;
      }
    } on TimeoutException {
      timedOut = true;
      session.kill(SSHSignal.KILL);
    } finally {
      await subOut.cancel();
      await subErr.cancel();
      // 只结束本条 exec 通道，不关整个 SSH 连接 —— 连接池才能复用。
    }
    return SshCommandResult(
      exitCode: exitCode,
      stdout: out.toString(),
      stderr: err.toString(),
      timedOut: timedOut,
      truncated: truncated,
    );
  }

  /// 打开 SFTP 会话（调用方用完必须 close）。
  Future<SftpClient> sftp() => client.sftp();

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await client.close();
    } catch (_) {}
  }

  static String _shellQuote(String s) =>
      "'" + s.replaceAll("'", "'\\''") + "'";
}

/// 按 workspaceId 缓存连接的轻量连接池（空闲 60s 回收）。
class SshPool {
  SshPool._();
  static final SshPool instance = SshPool._();

  static const _idleTimeout = Duration(seconds: 60);
  final Map<String, _Entry> _cache = {};

  Future<SshConnection> get(RemoteWorkspaceConfig cfg, {String? key}) async {
    final k = key ?? '${cfg.username}@${cfg.host}:${cfg.port}';
    _evictExpired();
    final hit = _cache[k];
    if (hit != null && hit.connection.isConnected) {
      hit.lastUsed = DateTime.now();
      return hit.connection;
    }
    final conn = await SshConnection.open(cfg);
    _cache[k] = _Entry(conn, DateTime.now());
    return conn;
  }

  void evict(String key) {
    final e = _cache.remove(key);
    e?.connection.close();
  }

  void closeAll() {
    for (final e in _cache.values) {
      e.connection.close();
    }
    _cache.clear();
  }

  void _evictExpired() {
    final now = DateTime.now();
    _cache.removeWhere((_, e) {
      if (now.difference(e.lastUsed) > _idleTimeout || !e.connection.isConnected) {
        e.connection.close();
        return true;
      }
      return false;
    });
  }
}

class _Entry {
  _Entry(this.connection, this.lastUsed);
  final SshConnection connection;
  DateTime lastUsed;
}