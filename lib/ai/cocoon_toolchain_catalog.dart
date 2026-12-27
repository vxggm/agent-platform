// CocoonToolchainCatalog —— 编译工具链的全局共享目录 + 网盘卡片 + ABI 筛选。
//
// 【2026-12-06 定案】
//   工具链是「第二个全局共享目录」（第一个是 rootfs），与任何会话工作区无关：
//     <appSupportDir>/toolchain/   全局共享，所有对话共用
//     <appSupportDir>/rootfs/      （已有，系统底座）
//   给 AI 的路径映射：/toolchain → <appSupportDir>/toolchain
//
// 【网盘 4 个分链接（主人 2026-12-06 提供）】
//   toolchain-v2 包（jar 工具）+ 7 个 aapt2 + 6 个 JRE 拆 4 批上传。
//   App 按当前 ABI 只下一份 aapt2（下载模式进 rootfs/usr/local/bin）。
//   jar 工具包（CocoonAI-工具链.tar.gz）解压到 toolchain/。
//
// 【版本】全平台 aapt2 2.19 / AOSP 35，带 Cocoon AI 标识；android.jar API35。
import 'dart:ffi' show Abi;
import 'dart:io' show File, Directory, Platform;

import 'cocoon_mcp_template.dart';

/// 工具链卡片（下载环境页用；复用 InstallPhase 的流程）。
class ToolchainCard {
  const ToolchainCard({
    required this.id,
    required this.title,
    required this.desc,
    required this.shareUrl,
    required this.fileMatch,
    required this.sizeText,
    required this.kind,
  });

  final String id;
  final String title;
  final String desc;
  final String shareUrl;
  final String fileMatch;
  final String sizeText;

  /// 'jar' = jar 工具包（解压到 toolchain/ 根）；'aapt2' = 当前 ABI 的 aapt2 二进制。
  final String kind;
}

class CocoonToolchainCatalog {
  CocoonToolchainCatalog._();

  /// 第二全局共享目录 = <base>/toolchain（与 rootfs 平级）。
  static String globalToolchainDir(String base) => '$base/toolchain';

  /// 探测可写的工具链基目录（桌面端用：appSupport 可能被 OS 限制）。
  /// 依次试候选，找第一个能真正创建+写+删探针文件的目录。
  /// 返回的是 base（调用方再拼 /toolchain）。都不行返回 null。
  static Future<String?> probeWritableBase(List<String> candidates) async {
    for (final base in candidates) {
      try {
        final d = Directory(base);
        if (!d.existsSync()) await d.create(recursive: true);
        final probe = File('$base/.cocoon_write_probe');
        await probe.writeAsString('ok');
        final readback = await probe.readAsString();
        await probe.delete();
        if (readback == 'ok') return base;
      } catch (_) {}
    }
    return null;
  }

  /// 桌面端默认候选基目录（只放持久位置，绝不放 temp——系统清理会丢工具链）。
  static List<String> desktopBaseCandidates(String appSupportDir) {
    final home = Platform.environment['USERPROFILE'] ??  // Windows
        Platform.environment['HOME'] ?? '';              // macOS/Linux
    final c = <String>[appSupportDir];
    if (home.isNotEmpty) {
      c.add('$home${Platform.pathSeparator}CocoonAI');
      c.add('$home${Platform.pathSeparator}Documents${Platform.pathSeparator}CocoonAI');
    }
    // 不追加 systemTemp：临时目录会被清理，工具链必须持久化。
    return c;
  }

  /// AI 侧虚拟前缀 → 真机全局目录。
  static const String aiPrefix = '/toolchain';

  // 提示文档与 writeNotice/deployBuildScript 见本文件后段（2026-12-27 扩展编译脚本）。

  /// 当前设备 ABI 对应的 aapt2 网盘文件名匹配片段。
  ///   x86 用 'x86.' 防止匹配到 x86_64；这里文件名是 aapt2-x86.elf / aapt2-x86_64.elf。
  static String? get aapt2FileMatch {
    final a = Abi.current();
    if (a == Abi.androidArm64) return 'aapt2-arm64-v8a.elf';
    if (a == Abi.androidArm) return 'aapt2-armeabi-v7a.elf';
    if (a == Abi.androidX64) return 'aapt2-x86_64.elf';
    // dart:ffi 无 32 位 x86 枚举 → 如实降级（与 rootfs 一致）
    return null;
  }

  /// 当前 ABI 对应的 aapt2 落盘文件名（放 toolchain/aapt2）。
  static String? get aapt2InstallName {
    final a = Abi.current();
    if (a == Abi.androidArm64) return 'aapt2';
    if (a == Abi.androidArm) return 'aapt2';
    if (a == Abi.androidX64) return 'aapt2';
    return null;
  }

  /// 网盘 4 个分链接（每个链接含哪几个文件以实现为准；按 fileMatch 在分享内挑）。
  ///   jar 工具包与 aapt2 可能在不同分享，逐个尝试解析。
  static const List<String> shareUrls = [
    'https://share.feijipan.com/s/cmgOCDwH',
    'https://share.feijipan.com/s/RTgOCTAb',
    'https://share.feijipan.com/s/hqgOBpwJ',
    'https://share.feijipan.com/s/QhgOD2MT',
  ];

  /// jar 工具包卡片（CocoonAI-工具链.tar.gz，解压到 toolchain/ 根）。
  ///   【不能 const】shareUrls.first 不是常量表达式（kernel build 会报 Not a constant expression）。
  static final ToolchainCard jarCard = ToolchainCard(
    id: 'cocoon-toolchain-jar',
    title: 'Cocoon AI 编译工具链（jar 核心）',
    desc: 'ecj / d8 / apksigner / dexlib2 / guava / util + android.jar(API35) '
        '+ debug.keystore。解压到全局 toolchain/ 目录。',
    shareUrl: 'https://share.feijipan.com/s/cmgOCDwH',
    fileMatch: 'CocoonAI-工具链.tar.gz',
    sizeText: '40 MB',
    kind: 'jar',
  );

  /// 当前 ABI 的 aapt2 卡片（按需生成）。
  static ToolchainCard? aapt2Card() {
    final match = aapt2FileMatch;
    if (match == null) return null;
    return ToolchainCard(
      id: 'cocoon-aapt2',
      title: 'Cocoon AI aapt2（2.19 / AOSP35）',
      desc: '带 Cocoon AI 版本标识，当前设备 ABI 专用。下载到 toolchain/aapt2。',
      shareUrl: 'https://share.feijipan.com/s/cmgOCDwH',
      fileMatch: match,
      sizeText: '3~6 MB',
      kind: 'aapt2',
    );
  }

  /// 外部存储判定（与 rootfs 同规则：sdcardfs 建不了软链/权限受限）。
  static bool isExternalPath(String dir) {
    final d = dir.trimRight();
    return d.startsWith('/storage/') || d.startsWith('/sdcard');
  }

  /// 当前 ABI 对应的 JRE 17 网盘文件名匹配片段。
  ///   arm64→aarch64, arm32→arm32, x86_64→x64（与 jre17-*.tar.gz 对应）。
  static String? get jreFileMatch {
    final a = Abi.current();
    if (a == Abi.androidArm64) return 'jre17-linux-aarch64.tar.gz';
    if (a == Abi.androidArm) return 'jre17-linux-arm32.tar.gz';
    if (a == Abi.androidX64) return 'jre17-linux-x64.tar.gz';
    return null;
  }

  /// JRE 17 卡片（运行时，装进 rootfs /usr/local/jre17）。
  static ToolchainCard? jreCard() {
    final match = jreFileMatch;
    if (match == null) return null;
    return ToolchainCard(
      id: 'cocoon-jre17',
      title: 'Java 17 运行时（JRE）',
      desc: 'Temurin JRE 17，当前 ABI 专用。装进 rootfs /usr/local/jre17，'
          'AI 编译 APK 需要 java/javac。',
      shareUrl: 'https://share.feijipan.com/s/cmgOCDwH',
      fileMatch: match,
      sizeText: '44 MB',
      kind: 'jre',
    );
  }

  /// 安装判据（兼容两种布局）：
  ///   A. 子目录版：compiler/ + platform/android.jar
  ///   B. 平铺版（主人 12-07 上传的包）：android.jar + ecj.jar 直接在根
  static bool isInstalled(String dir) {
    try {
      final d = Directory(dir);
      if (!d.existsSync()) return false;
      // A. 子目录版
      if (File('$dir/platform/android.jar').existsSync() &&
          Directory('$dir/compiler').existsSync()) {
        return true;
      }
      // B. 平铺版：android.jar + 至少一个核心 jar 在根
      if (File('$dir/android.jar').existsSync() &&
          (File('$dir/ecj.jar').existsSync() ||
              File('$dir/d8.jar').existsSync())) {
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// 提示文档名（放到 toolchain 根目录，AI 读它会知道别乱写）。
  static const String noticeFileName = '不要乱读写目录.md';
  static const String noticeContent = '''# 不要乱读写目录

这些是工具用来开发、编译、签名 APK 用的工具目录，不是你的工作区。

- 这里的文件（aapt2、ecj.jar、d8.jar、apksigner.jar、android.jar、debug.keystore、build.sh 等）
  是全局共享的编译工具链，**只读使用，不要修改、删除或写入**。
- 你自己的项目文件请写在你的工作区（workspace）里，不要写到这里。
- 需要自定义编译流程时：复制 `$aiPrefix/build.sh` 到工作区 `.ide-build.sh` 再改，
  用绝对路径指定工具与调用方式；IDE 优先执行工作区脚本。
- 需要编译 APK 时，用这里的工具；输出产物放回工作区。
 ''';

  /// 写提示文档 + 部署默认可扩展编译脚本 build.sh（幂等，每次部署都刷新）。
  static Future<void> writeNotice(String dir) async {
    try {
      await Directory(dir).create(recursive: true);
      await File('$dir/$noticeFileName').writeAsString(noticeContent);
      await deployBuildScript(dir);
    } catch (_) {}
  }

  /// 把 assets/toolchain/build.sh 部署到共享工具链根目录（只读模板）。
  static Future<void> deployBuildScript(String dir) async {
    try {
      final src = File('assets/toolchain/build.sh');
      if (!src.existsSync()) return;
      final dst = File('$dir/build.sh');
      await dst.writeAsString(src.readAsStringSync());
      await dst.setReadOnly();
    } catch (_) {}
  }

  /// jar 工具包解压后整理：把 toolchain-pack/ 里的内容摊到 toolchain 根。
  ///   toolchain-pack/{compiler,platform,jniLibs,export} → toolchain/{compiler,platform,...}
  static Future<void> arrangeJarExtract(String extractedDir) async {
    try {
      final pack = Directory('$extractedDir/toolchain-pack');
      final src = pack.existsSync() ? pack.path : extractedDir;
      // 若已在根（compiler/ 直接在 extractedDir），src 就是 extractedDir
      for (final sub in ['compiler', 'platform', 'jniLibs', 'export']) {
        final from = Directory('$src/$sub');
        if (!from.existsSync()) continue;
        final to = Directory('$extractedDir/$sub');
        if (from.path == to.path) continue;
        if (to.existsSync()) await to.delete(recursive: true);
        await from.rename(to.path);
      }
      // 写提示文档 + 部署 MCP 原生模板（源码/手册/arm64 二进制）
      await writeNotice(extractedDir);
      await CocoonMcpTemplate.deploy(extractedDir);
    } catch (_) {}
  }
}