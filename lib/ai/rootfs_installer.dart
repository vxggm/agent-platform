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
//   3) 包本身就是 tar.gz（2026-12-05 改：内置 gzip 解压）
//        dart:io GZipCodec 解成裸 tar → toybox tar -xf <tar> -C <base>
//        —— 不再用 tar -xzf：-z 会 fork gunzip，32 位安卓 7 的 /data
//           noexec 下 gunzip 执行被拒（Permission denied）。
//   4) 包是裸 tar
//        toybox tar -xf <tar> -C <base>
//   —— 全部走 toybox tar -xf（不带 z/J），gzip/xz 都在进 tar 之前解好。
//   注意 toybox tar **没有 J**（实测 0.8.0-android：只有 c x t j z h m v O），
//   所以绝不写 -xJf；z 也不用（会 fork gunzip）。
//
// 【路径约定】
//   rootfs 目录 = <workspace>/rootfs
//   tar 包落点   = <App 私有缓存>/rootfs-dl/cocoon-rootfs.<ext>（成功解包后删除）
//                 绝不放 workspace：那是用户工作目录，177MB 大包会污染它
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
  ///
  /// [cacheDir] 是下载包的暂存目录（App 私有缓存，如 getTemporaryDirectory）。
  ///   必须与 workspace 分开：workspace 是用户工作目录，177MB 大包
  ///   扔进去会污染它，用户切工作区还会丢。传 null 时退化到系统临时目录。
  ///
  /// [appSupportDir] 决定 rootfs 装到哪：**全局共享** `<appSupportDir>/rootfs`。
  ///   传 null 时退化到 workspaceDir 同级（仅桌面/测试用）。
  static Future<void> install({
    required String shareUrl,
    required String fileMatch,
    required String workspaceDir,
    required void Function(InstallProgress) onProgress,
    String? xzToolPath,
    String? cacheDir,
    String? appSupportDir,
    bool Function()? isCancelled,
    /// 【2026-12-12】指定最终解包目录。下载页传 systems/cocoon-debian，
    ///   与多系统管理对齐；不传则退回老的 <appSupport>/rootfs。
    String? targetDir,
  }) async {
    // 【rootfs 是全局共享的，与 workspace 无关】
    //   每个对话有独立工作区（项目文件），但系统底座只装一份。
    //   优先用调用方指定的 targetDir（多系统 systems/<id>），否则老路径。
    final base = targetDir ?? (appSupportDir != null
        ? CocoonEnvCatalog.globalRootfsDir(appSupportDir)
        : '$workspaceDir/rootfs');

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

    // 【下载包放 App 私有缓存，绝不放 workspace】
    //   workspace 是用户的工作目录（会显示在「工作区管理」里），
    //   177MB 大包扔进去会污染它，用户切工作区还丢。
    //   放私有缓存：系统会自动回收（cache 目录），也不出现在用户视野。
    final cdir = cacheDir ?? Directory.systemTemp.path;
    final cacheRoot = Directory('$cdir/rootfs-dl');
    if (!cacheRoot.existsSync()) {
      await cacheRoot.create(recursive: true);
    }
    // 【固定文件名】缓存复用 + 清理都要靠这个名字稳定
    final tarFile = File('${cacheRoot.path}/cocoon-rootfs$ext');

    // 【断点复用：包已在且体积够大就直接用，不重下】
    //   177MB 重下一遍几分钟，而解包失败（如 chown 报错）时包是好的。
    //   判据只看「存在且 > 1MB」—— 不做完整性校验（主人明确要求不校验），
    //   真坏了顶多解包失败一次，比每次白等 177MB 划算。
    bool reuse = false;
    try {
      if (await tarFile.exists()) {
        final len = await tarFile.length();
        if (len > 1048576) {
          reuse = true;
          onProgress(InstallProgress(InstallPhase.extracting,
              message: '复用已下载的包（${_mb(len)} MB），跳过下载直接解包…'));
        } else {
          await tarFile.delete();
        }
      }
    } catch (_) {}

    if (!reuse) {
      // 顺手清掉其它后缀的旧残留（换过包格式时可能留着 .tar.xz）
      try {
        for (final f in cacheRoot.listSync()) {
          if (f is File &&
              f.path.contains('cocoon-rootfs') &&
              f.path != tarFile.path) {
            await f.delete();
          }
        }
      } catch (_) {}

      onProgress(InstallProgress(InstallPhase.downloading,
          message: '正在下载 ${remoteName.isEmpty ? 'rootfs' : remoteName}…'));
      await _download(url, tarFile, onProgress, isCancelled);
    }

    // ---- 3) 解包（isolate，主线程不冻结）----
    onProgress(const InstallProgress(InstallPhase.extracting,
        message: '解包 rootfs…（4 万+ 文件，约 1-3 分钟）'));
    try {
      await _extract(tarFile.path, base, xzToolPath, onProgress);
    } catch (e) {
      // 【解包失败必须清掉半成品】
      //   2026-12-04 主人踩到的坑：tar 因 can't link 中途 exit=1，
      //   目录里留了一半文件 → 下载页判「已安装」（当时只看目录非空），
      //   而终端查 bin/sh 判「没环境」→ 用户看到「下载了却说没下载」。
      //   现在：失败就删干净，绝不留半成品冒充已安装。
      //   tar 包本身保留（下次点按钮直接复用，不用重下 225MB）。
      try {
        final d = Directory(base);
        if (d.existsSync()) await d.delete(recursive: true);
      } catch (_) {}
      rethrow;
    }

    // ---- 3.5) 修复顶层软链接（2026-12-04 真机实测的致命问题）----
    //   现场证据（主人在 App 内让 AI 列目录拿到的）：
    //     files/rootfs/ 下 bin、lib、sbin、lib64 都是 **0 字节普通文件**，
    //     而 Debian rootfs 里它们本该是指向 usr/bin、usr/lib 的**软链接**。
    //   后果：/bin/sh 不存在（它只是 usr/bin/sh 的软链入口）
    //     → proot -r 起不来 → 终端工具永远「没环境」。
    //
    //   为什么 toybox tar 会写成空文件：
    //     它在解 typeflag='2'（软链）条目时，若目标路径已作为普通文件存在
    //     （上一轮失败残留 / tar 自身的软链处理缺陷），会退化成写空文件；
    //     上一轮 can't link 中途 exit 也可能让这些条目根本没被当成软链处理。
    //
    //   修法：解包完主动重建这几个关键顶层软链。它们的目标在 Debian
    //   usr-merge 布局里是固定的，不依赖 tar 是否成功处理过。
    onProgress(const InstallProgress(InstallPhase.extracting,
        message: '修复系统目录软链接…'));
    await _repairTopLevelSymlinks(base);

    // ---- 4) 收工（成功才删包）----
    // 【为什么成功才删】解包失败时保留包，下次点按钮直接复用，
    //   不用再等 177MB 下载（run#115 这次 chown 报错就是这样白等的）。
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

  /// 【内置 gzip 解压（2026-12-05，32 位安卓 7 实测修复）】
  ///   `tar -xzf` 的 -z 让 toybox tar fork 外部 gunzip，
  ///   而 gunzip 落在 /data 分区（noexec）→ "exec gunzip: Permission denied"。
  ///   32 位老机/system 无内置 gunzip 时必现。
  ///   修法：用 dart:io 的 GZipCodec（纯 Dart 字节流，不 fork 进程）把
  ///   .tar.gz 解压成裸 .tar，再让 tar -xf（不带 -z）解包。
  ///   全程只执行 /system/bin 的 toybox tar，不碰 /data exec。
  static Future<String> _gunzipToTar(String gzPath) async {
    final outPath = '${gzPath.substring(0, gzPath.length - 3)}.tar';
    final out = File(outPath);
    // 断点复用：已解压过且够大就直接用（和下载包复用同思路）
    if (out.existsSync() && out.lengthSync() > 1048576) return outPath;
    final src = File(gzPath).openRead();
    final sink = out.openWrite();
    await src.transform(gzip.decoder).pipe(sink);
    return outPath;
  }

  /// isolate 入口（必须是静态/顶层函数）。
  static Future<void> _extractWorker(List<Object?> args) async {
    final send = args[0] as SendPort;
    final tarPath = args[1] as String;
    final base = args[2] as String;
    final xzTool = args[3] as String;

    // gzip 源会先用 Dart 解压成裸 tar，这里的 effectiveTar 指向真正要解的包。
    // xz / 裸 tar 源就直接用 tarPath。
    var effectiveTar = tarPath;

    const sh = '/system/bin/sh';
    const pathEnv =
        '/system/bin:/system/xbin:/sbin:/bin:/usr/bin:/usr/local/bin:/data/local/bin';

    // 清空目标目录。
    //
    // 【2026-12-05 修「tar: xreadall: File exists」】
    //   原用 Dart deleteSync(recursive)：在 FUSE/sdcardfs 上遇到顽固文件
    //   或软链目录会**静默部分失败**（异常被 catch 吞掉），目录里留着旧
    //   文件 → tar 解包撞上同名文件直接 exit=1「File exists」。
    //   改用 toybox rm -rf：对 FUSE 挂载语义处理正确，删得干净；
    //   rm 失败再走一次 Dart 兜底。
    final clearCmd = 'rm -rf "$base" && mkdir -p "$base"';
    var cleared = false;
    try {
      final p1 = await Process.run(sh, ['-c', clearCmd],
          environment: <String, String>{'PATH': pathEnv});
      cleared = p1.exitCode == 0;
    } catch (_) {}
    if (!cleared) {
      // 兜底：Dart 删（至少比什么都不做强）
      try {
        final d = Directory(base);
        if (d.existsSync()) d.deleteSync(recursive: true);
        d.createSync(recursive: true);
      } catch (_) {}
    }

    final lower = tarPath.toLowerCase();
    final isGz = lower.endsWith('.tar.gz') || lower.endsWith('.tgz');
    final isXz = lower.endsWith('.tar.xz') || lower.endsWith('.txz');

    // 组装候选命令
    //
    // 【必须带 --no-same-owner（2026-12-04 真机实测）】
    //   CI 用 root 跑 debootstrap，包里文件属主是 root/root。
    //   手机 App 身份是 u0_a424（普通用户），tar 解包时会尝试
    //     chown 0:0 -> 每个文件一条 "Operation not permitted"
    //   4 万个文件 → 4 万条错误，最后 exit=1，界面显示「解包失败」。
    //   但文件其实**全部写成功了**，只是属主改不了。
    //   proot 用 -0 跑是 fake root，属主由 proot 自己映射，
    //   包里属主对运行毫无影响 → --no-same-owner 是语义正确的做法。
    //
    // 【必须排除 ./dev/*】
    //   包里有 mknod 出来的字符设备（/dev/null、/dev/zero…），
    //   普通 App 无权限创建设备节点，同样会刷一屏错误。
    //   proot 运行时 -b /dev 绑宿主 /dev，容器里本来就用不到包里的。
    const own = '--no-same-owner';
    const skipDev = "--exclude='./dev/*'";

    final attempts = <List<String>>[];

    if (isXz) {
      if (xzTool.isNotEmpty && File(xzTool).existsSync()) {
        // 主通路：jniLibs 里的 libxz.so
        attempts.add(<String>[
          sh,
          '-c',
          '"$xzTool" -dc "$tarPath" | toybox tar $own -xf - -C "$base" $skipDev',
        ]);
      }
      // 少数 ROM 自带 xz
      attempts.add(<String>[
        sh,
        '-c',
        'xz -dc "$tarPath" | toybox tar $own -xf - -C "$base" $skipDev',
      ]);
    } else if (isGz) {
      // 【内置解压】先 Dart GZipCodec 解成裸 tar，再用 -xf（不带 -z，
      // 不 fork gunzip —— 32 位安卓 7 的 /data noexec 下 gunzip 执行被拒）。
      effectiveTar = await _gunzipToTar(tarPath);
      attempts.add(<String>[
        sh,
        '-c',
        'toybox tar $own -xf "$effectiveTar" -C "$base" $skipDev'
      ]);
    } else {
      attempts.add(<String>[
        sh,
        '-c',
        'toybox tar $own -xf "$tarPath" -C "$base" $skipDev'
      ]);
    }

    // 兜底：极老设备没有 toybox 命令（有 tar 直连）
    if (isGz) {
      // 同样用已解压的裸 tar，绝不再 -xzf fork gunzip
      attempts.add(<String>[
        sh,
        '-c',
        'tar $own -xf "$effectiveTar" -C "$base" $skipDev'
      ]);
    } else if (!isXz) {
      attempts.add(<String>[
        sh,
        '-c',
        'tar $own -xf "$tarPath" -C "$base" $skipDev'
      ]);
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
        final p2 = await Process.run(sh, ['-c', 'rm -rf "$base" && mkdir -p "$base"'],
            environment: <String, String>{'PATH': pathEnv});
        if (p2.exitCode != 0) throw StateError('rm exit ${p2.exitCode}');
      } catch (_) {
        try {
          final d = Directory(base);
          if (d.existsSync()) d.deleteSync(recursive: true);
          d.createSync(recursive: true);
        } catch (_) {}
      }
    }

    send.send(<String, Object?>{
      'ok': false,
      'error': '解包失败（${attempts.length} 条通路均不成立）：${failures.join(' | ')}'
          '${isXz && (xzTool.isEmpty || !File(xzTool).existsSync()) ? ' —— 注意：当前没有 xz 解码器，请换 tar.gz 源，或把 libxz.so 放回 jniLibs' : ''}',
    });
  }

  // ==========================================================
  // 修复顶层软链接（Debian usr-merge 布局）
  // ==========================================================

  /// Debian 12/13 的 usr-merge 布局：这四个顶层项**必须**是指向 usr/*
  /// 的软链接，而不是真实目录、更不是空文件。
  ///
  /// 【为什么不能靠 tar】
  ///   真机实测：toybox tar 解出来它们是 0 字节普通文件。原因可能是
  ///   tar 对已存在路径的软链条目降级处理，或上一轮中途 exit 的残留。
  ///   这些链接的目标是固定不变的，直接自己建最可靠。
  ///
  /// 【幂等】已经是正确软链就跳过；是文件/目录就删掉重建；
  ///   完全不碰已经正确的符号链接，避免无谓 IO。
  static Future<void> _repairTopLevelSymlinks(String base) async {
    // 链接名 → 目标（相对路径，Debian 官方就是这么写的）
    const links = <String, String>{
      'bin': 'usr/bin',
      'sbin': 'usr/sbin',
      'lib': 'usr/lib',
      'lib64': 'usr/lib64',
    };

    for (final e in links.entries) {
      final name = e.key;
      final target = e.value;
      final linkPath = '$base/$name';
      final targetPath = '$base/$target';

      try {
        // 目标目录不存在就没意义（例如 32 位 rootfs 可能没有 lib64）
        if (!Directory(targetPath).existsSync()) {
          continue;
        }

        final link = Link(linkPath);
        final file = File(linkPath);
        final dir = Directory(linkPath);

        // 已经是正确软链 → 跳过
        if (link.existsSync()) {
          try {
            if (link.targetSync() == target) continue;
          } catch (_) {}
        }

        // 删掉现状（软链 / 空文件 / 目录都删）
        try {
          if (link.existsSync()) {
            link.deleteSync();
          } else if (file.existsSync()) {
            file.deleteSync();
          } else if (dir.existsSync()) {
            // 真实目录：Debian usr-merge 下不该是目录。
            // 但保命起见先看里面有没有东西；空目录删，非空则放弃并保留原状。
            final empty = dir.listSync(followLinks: false).isEmpty;
            if (!empty) continue;
            dir.deleteSync();
          }
        } catch (_) {
          continue; // 删不掉就不动它，别把 rootfs 搞坏
        }

        // 建软链
        Link(linkPath).createSync(target);
      } catch (_) {
        // 单个链接失败不阻断整体：至少其它几个能建上。
        // 真全失败的话，后面的 isAvailable 判据会如实报「没环境」。
      }
    }
  }

  static String _mb(int bytes) => (bytes / 1048576).toStringAsFixed(1);
}