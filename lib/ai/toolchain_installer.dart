// ToolchainInstaller —— 编译工具链下载 + 自动筛选 ABI + jar 工具自动解压。
//
// 【复用】下载/解压通路照 lib/ai/rootfs_installer.dart（同一套 FeijipanParser +
//   GZipCodec + toybox tar，四条红线不变）。这里只做工具链特有的三件事：
//     1) 按 ABI 自动挑对的 aapt2（不靠用户选）
//     2) 4 个网盘分链接逐个尝试（按 fileMatch 找文件）
//     3) jar 工具包解压后自动整理到 toolchain/ 根 + 写提示文档
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'cocoon_env_catalog.dart';
import 'cocoon_toolchain_catalog.dart';
import 'feijipan_parser.dart';
import 'rootfs_installer.dart' show InstallPhase, InstallProgress, RootfsInstallException;

class ToolchainInstaller {
  ToolchainInstaller._();

  /// 主入口。
  ///
  /// [kind] = 'jar' / 'aapt2' / 'jre'（JRE 装进 rootfs/usr/local/jre17）。
  /// [appSupportDir] 决定落点 = <appSupportDir>/toolchain（全局共享）。
  /// [rootfsDir] JRE 部署目标 rootfs；null 时用 <appSupportDir>/rootfs。
  /// [cacheDir] 下载包暂存（App 私有缓存）。
  static Future<void> install({
    required String kind,
    required String appSupportDir,
    required void Function(InstallProgress) onProgress,
    String? cacheDir,
    String? xzToolPath,
    String? rootfsDir,
    bool Function()? isCancelled,
  }) async {
    final base = CocoonToolchainCatalog.globalToolchainDir(appSupportDir);
    if (CocoonToolchainCatalog.isExternalPath(appSupportDir)) {
      throw const RootfsInstallException(
          '工具链必须装在 App 私有目录，不能放外部存储。');
    }
    await Directory(base).create(recursive: true);

    // JRE 装进 rootfs，不占 toolchain 目录
    final jreBase = rootfsDir ?? CocoonEnvCatalog.globalRootfsDir(appSupportDir);

    // ---- 1) 选卡片：jar 或当前 ABI 的 aapt2（自动筛选运行环境）----
    ToolchainCard? card;
    if (kind == 'jar') {
      card = CocoonToolchainCatalog.jarCard;
    } else if (kind == 'jre') {
      card = CocoonToolchainCatalog.jreCard();
    } else {
      card = CocoonToolchainCatalog.aapt2Card();
    }
    if (card == null) {
      throw RootfsInstallException(
          '当前设备架构不支持自动选择 $kind（32 位 x86 模拟器降级）。');
    }

    // ---- 2) 4 个分链接逐个尝试解析，找到含 fileMatch 的那个 ----
    onProgress(const InstallProgress(InstallPhase.resolving,
        message: '正在定位工具链文件（4 个分链接）…'));
    String? url;
    String remoteName = '';
    FeijipanException? lastErr;
    for (final share in CocoonToolchainCatalog.shareUrls) {
      try {
        final raw = await FeijipanParser()
            .resolve(share, nameContains: card.fileMatch)
            .timeout(const Duration(seconds: 45));
        final map = jsonDecode(raw) as Map;
        final u = '${map['url'] ?? ''}';
        if (u.isNotEmpty) {
          url = u;
          remoteName = '${map['name'] ?? ''}';
          break;
        }
      } on FeijipanException catch (e) {
        lastErr = e; // 这个分享里没有该文件，试下一个
      } on TimeoutException {
        lastErr = FeijipanException('解析超时');
      } catch (_) {}
    }
    if (url == null || url.isEmpty) {
      throw RootfsInstallException(
          '4 个分链接里都没找到 ${card.fileMatch}'
          '${lastErr == null ? '' : '（最后错误：${lastErr.message}）'}');
    }

    // ---- 3) 下载（App 私有缓存，不放 toolchain 根）----
    final cdir = cacheDir ?? Directory.systemTemp.path;
    final cacheRoot = Directory('$cdir/toolchain-dl');
    if (!cacheRoot.existsSync()) await cacheRoot.create(recursive: true);
    final ext = remoteName.toLowerCase().endsWith('.gz')
        ? '.tar.gz'
        : (remoteName.toLowerCase().endsWith('.xz') ? '.tar.xz' : '.bin');
    final dlFile = File('${cacheRoot.path}/${card.id}$ext');

    onProgress(InstallProgress(InstallPhase.downloading,
        message: '正在下载 ${remoteName.isEmpty ? card.title : remoteName}…'));
    await _download(url, dlFile, onProgress, isCancelled);

    // ---- 4) 按 kind 处理 ----
    onProgress(InstallProgress(InstallPhase.extracting,
        message: '部署 $kind…'));
    if (kind == 'jar') {
      await _deployJar(dlFile, base, xzToolPath);
    } else if (kind == 'jre') {
      await _deployJre(dlFile, jreBase);
    } else {
      await _deployAapt2(dlFile, base);
    }
    // 每次部署都刷新提示文档
    await CocoonToolchainCatalog.writeNotice(base);

    try {
      await dlFile.delete();
    } catch (_) {}
    onProgress(const InstallProgress(InstallPhase.done,
        progress: 1, message: '工具链就绪！'));
  }

  /// jar 工具包：解压到 base，然后自动整理 toolchain-pack/ → base/。
  static Future<void> _deployJar(
      File dlFile, String base, String? xzToolPath) async {
    final lower = dlFile.path.toLowerCase();
    if (lower.endsWith('.tar.gz') || lower.endsWith('.gz')) {
      // 用内置 GZipCodec 解成裸 tar，再 toybox tar -xf（不 fork gunzip）
      final tar = File('${dlFile.path.substring(0, dlFile.path.length - 3)}.tar');
      final src = dlFile.openRead();
      final sink = tar.openWrite();
      await src.transform(gzip.decoder).pipe(sink);
      await sink.flush();
      await sink.close();
      await _untar(tar.path, base);
      try {
        await tar.delete();
      } catch (_) {}
    } else if (lower.endsWith('.tar.xz') || lower.endsWith('.xz')) {
      await _untarXz(dlFile.path, base, xzToolPath);
    } else {
      await _untar(dlFile.path, base);
    }
    await CocoonToolchainCatalog.arrangeJarExtract(base);
  }

  /// JRE：tar.gz 解压到 <rootfs>/usr/local/jre17，然后建 java/javac 软链到 /usr/local/bin。
  static Future<void> _deployJre(File dlFile, String rootfsDir) async {
    final target = '$rootfsDir/usr/local/jre17';
    await Directory(target).create(recursive: true);
    final lower = dlFile.path.toLowerCase();
    if (lower.endsWith('.tar.gz') || lower.endsWith('.gz')) {
      final tar = File('${dlFile.path.substring(0, dlFile.path.length - 3)}.tar');
      final src = dlFile.openRead();
      final sink = tar.openWrite();
      await src.transform(gzip.decoder).pipe(sink);
      await sink.flush();
      await sink.close();
      await _untar(tar.path, target);
      try {
        await tar.delete();
      } catch (_) {}
    } else {
      await _untar(dlFile.path, target);
    }
    // Temurin JRE 顶层常是 jdk-17...-jre/，java 在子目录 bin/。
    // 用 Dart 递归找 java（不依赖 shell find），再用 Link 建软链——
    // 之前用 shell find 的软链在部分 ROM 上没生效，主人实测 JRE 装了 java 找不到。
    final binDir = Directory('$rootfsDir/usr/local/bin');
    if (!binDir.existsSync()) await binDir.create(recursive: true);
    String? javaPath;
    try {
      await for (final ent in Directory(target).list(recursive: true)) {
        if (ent is File && ent.path.endsWith('/bin/java')) {
          javaPath = ent.path;
          break;
        }
      }
    } catch (_) {}
    if (javaPath != null) {
      for (final name in ['java', 'keytool']) {
        final hostSrc = name == 'java'
            ? javaPath!
            : javaPath!.substring(0, javaPath!.length - 4) + name;
        if (!File(hostSrc).existsSync()) continue;
        final link = Link('${binDir.path}/$name');
        try {
          if (link.existsSync()) link.deleteSync();
        } catch (_) {}
        // 【2026-12-11 修】软链目标必须是**容器内路径**（去掉 rootfsDir 宿主前缀）。
        // 之前用宿主绝对路径 /storage/.../rootfs/usr/local/jre17/...，进 proot
        // -r rootfs 后根变了，那个绝对路径在容器内不存在 → java 断链。
        final guestSrc = hostSrc.startsWith(rootfsDir)
            ? hostSrc.substring(rootfsDir.length)
            : hostSrc;
        try {
          link.createSync(guestSrc); // 如 /usr/local/jre17/jdk.../bin/java
        } catch (_) {
          // 软链失败写 wrapper：容器内路径 + 容器内 /system/bin/sh（proot 已 bind /system）
          try {
            final d = '\$';
            File('${binDir.path}/$name').writeAsStringSync(
                '#!/system/bin/sh\nexec "$guestSrc" "${d}@"\n');
          } catch (_) {}
        }
      }
    }
  }

  /// aapt2：下载的是裸 ELF（.elf 或 .bin），直接放到 base/aapt2 并 chmod +x。
  static Future<void> _deployAapt2(File dlFile, String base) async {
    final dst = File('$base/aapt2');
    if (await dst.exists()) await dst.delete();
    await dlFile.copy(dst.path);
    await Process.run('/system/bin/chmod', ['755', dst.path]);
  }

  static Future<void> _untar(String tarPath, String base) async {
    const sh = '/system/bin/sh';
    const pathEnv =
        '/system/bin:/system/xbin:/sbin:/bin:/usr/bin:/usr/local/bin';
    final p = await Process.run(sh, [
      '-c',
      'toybox tar --no-same-owner -xf "$tarPath" -C "$base" 2>/dev/null '
          '|| tar --no-same-owner -xf "$tarPath" -C "$base"'
    ], environment: <String, String>{'PATH': pathEnv});
    if (p.exitCode != 0) {
      throw RootfsInstallException('jar 工具包解包失败（exit=${p.exitCode}）');
    }
  }

  static Future<void> _untarXz(String xzPath, String base, String? xzTool) async {
    const sh = '/system/bin/sh';
    const pathEnv =
        '/system/bin:/system/xbin:/sbin:/bin:/usr/bin:/usr/local/bin';
    final xz = (xzTool != null && File(xzTool).existsSync()) ? xzTool : 'xz';
    final p = await Process.run(sh, [
      '-c',
      '"$xz" -dc "$xzPath" | toybox tar --no-same-owner -xf - -C "$base"'
    ], environment: <String, String>{'PATH': pathEnv});
    if (p.exitCode != 0) {
      throw RootfsInstallException('jar 工具包解包失败（xz, exit=${p.exitCode}）');
    }
  }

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
      req.headers.set(HttpHeaders.connectionHeader, 'close');
      final resp = await req.close();
      if (resp.statusCode != HttpStatus.ok &&
          resp.statusCode != HttpStatus.partialContent) {
        throw RootfsInstallException('下载 HTTP ${resp.statusCode}');
      }
      final total = resp.contentLength;
      raf = await target.open(mode: FileMode.write);
      var got = 0;
      var lastMs = -100000;
      final sw = Stopwatch()..start();
      await for (final chunk in resp.timeout(const Duration(seconds: 20))) {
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
            message: '正在下载工具链… ${got ~/ 1048576}/${total > 0 ? total ~/ 1048576 : '?'} MB',
          ));
        }
        if (total > 0 && got >= total) break;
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
      client.close();
    }
  }
}