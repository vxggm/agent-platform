// RootfsInstaller —— rootfs 下载 + 解包（无校验、无解析版）。
//
// 【2026-12-04 主人定案：砍掉一切校验与解析】
//   删掉的（它们会弄坏正确的数据）：
//     · xz 魔数校验        —— 删
//     · _looksInstalled()  —— 删（误判会把刚解好的 4 万文件全删掉，元凶）
//     · tar 输出逐行解析   —— 删（stdout 直接丢弃，不数条目）
//     · 装完的硬失败判据   —— 删（exitCode==0 就是装好了）
//   唯一保留的判断：Process.exitCode。这不是校验，是命令自己报告成败。
//
// 【解包通路（按优先级，谁在就用谁）】
//   1) 有 libxz.so（jniLibs，NDK 编，系统保证可 exec）
//        libxz.so -dc <tar.xz> | toybox tar -xf - -C <base>
//   2) 系统自带 xz（少数 ROM 有）
//        xz -dc <tar.xz> | toybox tar -xf - -C <base>
//   3) 包本身就是 tar.gz
//        toybox tar -xzf <tar.gz> -C <base>
//   4) 包是裸 tar
//        toybox tar -xf <tar> -C <base>
//   —— 全部走 toybox，零第三方依赖；toybox 的 z（gzip）一定在。
//   注意 toybox tar **没有 J**（实测 0.8.0-android：只有 c x t j z h m v O），
//   所以绝不写 -xJf。
//
// 【路径约定】
//   rootfs 目录 = <workspace>/rootfs
//   tar 包落点   = <workspace>/cocoon-rootfs.<ext>（解完即删）
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'cocoon_env_catalog.dart';
import 'feijipan_parser.dart';

/// 安装阶段（页面映射成 UI 状态）。
enum InstallPhase { idle, resolving, downloading, extracting, done }

/// 一次进度回调。
class InstallProgress {
  const InstallProgress(
    this.phase, {
    this.progress,
    this.received = 0,
    this.total = 0,
    this.message = '',
  });

  final InstallPhase phase;

  /// 下载阶段 0~1；总长未知时为 null（UI 转圈）。
  final double? progress;
  final int received;
  final int total;
  final String message;
}

/// 安装失败（页面红字直接显示 message）。
class RootfsInstallException implements Exception {
  const RootfsInstallException(this.message);
  final String message;
  @override
  String toString() => message;
}

class RootfsInstaller {
  RootfsInstaller._();

  /// 下载停顿超时：CDN 断流时靠它把 `await for` 打断。
  static const int _idleSeconds = 15;

  /// 解包总超时。
  static const Duration _extractTimeout = Duration(minutes: 15);

  /// 主入口。
  ///
  /// [xzToolPath] 是 jniLibs 里 libxz.so 的绝对路径；null 表示没有，
  /// 这时只能解 tar.gz / tar。
  static Future<void> install({
    required String shareUrl,
    required String fileMatch,
    required String workspaceDir,
    required void Function(InstallProgress) onProgress,
    String? xzToolPath,
    bool Function()? isCancelled,
  }) async {
    final base = CocoonEnvCatalog.rootfsDir(workspaceDir);

    // 【红线：rootfs 绝不能落在外部存储】
    //   /sdcard 是 FUSE/sdcardfs，建不了 symlink。Debian rootfs 的
    //   lib→usr/lib、bin→usr/bin 全是软链，解到那儿会变成空文件，
    //   proot 起来就 Exec format error / No such file。
    //   直接拦住，好过让用户白等 141MB 下载 + 3 分钟解包。
    if (CocoonEnvCatalog.isExternalStorage(workspaceDir)) {
      throw RootfsInstallException(
          '工作区在外部存储（$workspaceDir），无法保留 rootfs 的软链接。\n'
          '请把工作区切到 App 私有目录（默认工作区即为私有目录）后再安装。');
    }

    // 目录先建好（tar 落点 + 解包目标）
    final ws = Directory(workspaceDir);
    if (!ws.existsSync()) await ws.create(recursive: true);
    if (!Directory(base).existsSync()) await Directory(base).create(recursive: true);

    // ---- 1) 直链（FeijipanParser 内部已把 302/风控/gzip 全处理掉）----
    onProgress(const InstallProgress(InstallPhase.resolving,
        message: '正在解析网盘直链…'));
    String url;
    String remoteName;
    try {
      final raw = await FeijipanParser()
          .resolve(shareUrl, nameContains: fileMatch)
          .timeout(const Duration(seconds: 60));
      final map = jsonDecode(raw);
      url = '${(map as Map)['url'] ?? ''}';
      remoteName = '${map['name'] ?? ''}';
    } on TimeoutException {
      throw const RootfsInstallException('解析直链超时（60 秒）');
    } on FeijipanException catch (e) {
      throw RootfsInstallException('直链解析失败：${e.message}');
    } catch (e) {
      throw RootfsInstallException('直链解析失败：$e');
    }
    if (url.isEmpty) {
      throw const RootfsInstallException('直链为空，分享可能已失效或需要提取码');
    }

    // ---- 2) 下载 ----
    // 后缀只影响解包通路选择；网盘文件名里带 .tar.xz / .tar.gz / .tar
    final ext = remoteName.toLowerCase().endsWith('.gz')
        ? '.tar.gz'
        : (remoteName.toLowerCase().endsWith('.xz') ? '.tar.xz' : '.tar');
    final tarFile = File('$workspaceDir/cocoon-rootfs$ext');
    if (await tarFile.exists()) {
      try {
        await tarFile.delete();
      } catch (_) {}
    }

    onProgress(InstallProgress(InstallPhase.downloading,
        message: '正在下载 ${remoteName.isEmpty ? 'rootfs' : remoteName}…'));
    await _download(url, tarFile, onProgress, isCancelled);

    // ---- 3) 解包（isolate，主线程不冻结）----
    onProgress(const InstallProgress(InstallPhase.extracting,
        message: '解包 rootfs…（4 万+ 文件，约 1-3 分钟）'));
    await _extract(tarFile.path, base, xzToolPath, onProgress);

    // ---- 4) 收工（不校验，删包即完成）----
    try {
      await tarFile.delete();
    } catch (_) {}
    onProgress(const InstallProgress(InstallPhase.done,
        progress: 1, message: 'Cocoon AI OS 就绪！'));
  }

  // ==========================================================
  // 下载（无校验，收满/超时/取消三条路都必须能退出）
  // ==========================================================

  static Future<void> _download(
    String url,
    File target,
    void Function(InstallProgress) onProgress,
    bool Function()? isCancelled,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30)
      ..autoUncompress = false;

    RandomAccessFile? raf;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.followRedirects = true;
      req.maxRedirects = 5;
      // CDN keep-alive 发完字节不关连接 → 不显式 close 就永远等下一 chunk
      req.headers.set(HttpHeaders.connectionHeader, 'close');
      final resp = await req.close();

      if (resp.statusCode != HttpStatus.ok &&
          resp.statusCode != HttpStatus.partialContent) {
        String err = '';
        try {
          err = await resp.transform(utf8.decoder).fold<String>('', (a, b) => a + b);
          if (err.length > 300) err = err.substring(0, 300);
        } catch (_) {}
        throw RootfsInstallException(
            '下载 HTTP ${resp.statusCode}${err.isEmpty ? '' : '：$err'}');
      }

      final total = resp.contentLength;
      raf = await target.open(mode: FileMode.write);
      var got = 0;
      var lastMs = -100000;
      final sw = Stopwatch()..start();

      try {
        await for (final chunk
            in resp.timeout(const Duration(seconds: _idleSeconds))) {
          if (isCancelled?.call() ?? false) {
            throw const RootfsInstallException('已取消下载');
          }
          raf.writeFromSync(chunk);
          got += chunk.length;
          final ms = sw.elapsedMilliseconds;
          if (ms - lastMs >= 120 || (total > 0 && got >= total)) {
            lastMs = ms;
            onProgress(InstallProgress(
              InstallPhase.downloading,
              progress: total > 0 ? (got / total).clamp(0.0, 1.0).toDouble() : null,
              received: got,
              total: total,
              message: total > 0
                  ? '正在下载 rootfs… ${_mb(got)}/${_mb(total)} MB'
                  : '正在下载 rootfs… ${_mb(got)} MB',
            ));
          }
          if (total > 0 && got >= total) break; // 收满即断
        }
      } on TimeoutException {
        throw RootfsInstallException(
            '下载中断：$_idleSeconds 秒没有新数据（已收 $got 字节）');
      }

      try {
        await raf.close();
      } catch (_) {}
      raf = null;

      if (got == 0) {
        throw const RootfsInstallException('下载 0 字节（直链可能已失效）');
      }
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
      client.close(); // 无参（forceClose 命名参数不存在）
    }
  }

  // ==========================================================
  // 解包（isolate；不数条目、不查文件、不解析 stdout）
  // ==========================================================

  static Future<void> _extract(
    String tarPath,
    String base,
    String? xzToolPath,
    void Function(InstallProgress) onProgress,
  ) async {
    final port = ReceivePort();
    final done = Completer<Map>();
    final sub = port.listen((msg) {
      if (msg is Map && !done.isCompleted) {
        done.complete(msg.cast<String, dynamic>());
      }
    });

    Isolate? iso;
    try {
      iso = await Isolate.spawn(_extractWorker,
          <Object?>[port.sendPort, tarPath, base, xzToolPath ?? '']);
      final res = await done.future.timeout(
        _extractTimeout,
        onTimeout: () =>
            <String, dynamic>{'ok': false, 'error': '解包超时（15 分钟），已放弃'},
      );
      if (res['ok'] != true) {
        throw RootfsInstallException('${res['error'] ?? '解包失败'}');
      }
    } finally {
      iso?.kill(priority: Isolate.immediate);
      await sub.cancel();
      port.close();
    }
  }

  /// isolate 入口（必须是静态/顶层函数）。
  static Future<void> _extractWorker(List<Object?> args) async {
    final send = args[0] as SendPort;
    final tarPath = args[1] as String;
    final base = args[2] as String;
    final xzTool = args[3] as String;

    const sh = '/system/bin/sh';
    const pathEnv =
        '/system/bin:/system/xbin:/sbin:/bin:/usr/bin:/usr/local/bin:/data/local/bin';

    // 清空目标目录（只在开解前清一次，中途绝不删）
    try {
      final d = Directory(base);
      if (d.existsSync()) d.deleteSync(recursive: true);
      d.createSync(recursive: true);
    } catch (_) {}

    final lower = tarPath.toLowerCase();
    final isGz = lower.endsWith('.tar.gz') || lower.endsWith('.tgz');
    final isXz = lower.endsWith('.tar.xz') || lower.endsWith('.txz');

    // 组装候选命令
    final attempts = <List<String>>[];

    if (isXz) {
      if (xzTool.isNotEmpty && File(xzTool).existsSync()) {
        // 主通路：jniLibs 里的 libxz.so
        attempts.add(<String>[
          sh,
          '-c',
          '"$xzTool" -dc "$tarPath" | toybox tar -xf - -C "$base"',
        ]);
      }
      // 少数 ROM 自带 xz
      attempts.add(<String>[
        sh,
        '-c',
        'xz -dc "$tarPath" | toybox tar -xf - -C "$base"',
      ]);
    } else if (isGz) {
      attempts.add(<String>[sh, '-c', 'toybox tar -xzf "$tarPath" -C "$base"']);
    } else {
      attempts.add(<String>[sh, '-c', 'toybox tar -xf "$tarPath" -C "$base"']);
    }

    // 兜底：极老设备没有 toybox 命令（有 tar 直连）
    if (isGz) {
      attempts.add(<String>[sh, '-c', 'tar -xzf "$tarPath" -C "$base"']);
    } else if (!isXz) {
      attempts.add(<String>[sh, '-c', 'tar -xf "$tarPath" -C "$base"']);
    }

    final failures = <String>[];
    for (final cmd in attempts) {
      try {
        final proc = await Process.start(
          cmd[0],
          cmd.sublist(1),
          environment: <String, String>{'PATH': pathEnv},
          includeParentEnvironment: true,
        );

        // 【不解析、不计数】stdout/stderr 全丢弃，只留最后 1500 字符做错误提示
        final errBuf = StringBuffer();
        final outSub = proc.stdout.listen((_) {}); // 直接扔
        final errSub = proc.stderr.transform(utf8.decoder).listen((s) {
          if (errBuf.length < 1500) errBuf.write(s);
        });

        final code = await proc.exitCode;
        await outSub.cancel();
        await errSub.cancel();

        if (code == 0) {
          send.send(<String, Object?>{'ok': true});
          return;
        }
        failures.add('exit=$code${errBuf.isEmpty ? '' : '：${errBuf.toString().trim()}'}');
      } catch (e) {
        failures.add('$e');
      }
      // 只有真失败（exit != 0）才清目录重来
      try {
        final d = Directory(base);
        if (d.existsSync()) d.deleteSync(recursive: true);
        d.createSync(recursive: true);
      } catch (_) {}
    }

    send.send(<String, Object?>{
      'ok': false,
      'error': '解包失败（${attempts.length} 条通路均不成立）：${failures.join(' | ')}'
          '${isXz && (xzTool.isEmpty || !File(xzTool).existsSync()) ? ' —— 注意：当前没有 xz 解码器，请换 tar.gz 源，或把 libxz.so 放回 jniLibs' : ''}',
    });
  }

  static String _mb(int bytes) => (bytes / 1048576).toStringAsFixed(1);
}