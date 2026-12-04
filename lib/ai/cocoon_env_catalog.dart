// Cocoon AI OS rootfs 目录 —— 「下载环境」的唯一真相源。
//
// 【设计（照一代 EnvCatalog.kt 的思想）】
//   卡片清单集中在这一处：UI（下载环境页）和 AI 工具（若将来暴露
//   list_env_cards）都读它，保证两边永远一致。
//
// 【小飞机网盘链接（主人 2026-12-03 整合版）】
//   4 个架构的 tar.xz 裸包整合进一个分享（WEftisVb），
//   按文件名匹配对应架构下载。四直链已实测 302 → xz 魔数（fd377a585a00）。
//
// 【为什么按 ABI 分包】
//   proot 是纯用户态 ELF 执行，rootfs 里的 /bin/sh 必须是宿主 CPU
//   的机器码。arm64 手机装 armhf rootfs → Exec format error。
//   所以 App 按 Abi.current() 只展示/下载自己那一份。
import 'dart:io' show File, Directory;
import 'dart:ffi' show Abi;

/// 一张下载卡片。
class EnvCard {
  const EnvCard({
    required this.id,
    required this.title,
    required this.desc,
    required this.shareUrl,
    required this.fileMatch,
    required this.sizeText,
    required this.installed,
  });

  final String id;
  final String title;
  final String desc;

  /// 小飞机分享链接（FeijipanParser 解析成直链后下载）。
  final String shareUrl;

  /// 分享内按文件名匹配的架构片段（如 'arm64-v8a'）。
  ///   主人整合成单分享后必须按文件名挑包，x86 用 'x86.' 防 'x86_64' 误匹配。
  final String fileMatch;

  /// 显示用体积文本（来自网盘实测）。
  final String sizeText;

  /// 安装判据：true = 已装好，不需要再下。
  final bool Function(String rootfsDir) installed;
}

class CocoonEnvCatalog {
  CocoonEnvCatalog._();

  /// 当前设备 ABI → 分包 key（桌面/Web 返回 null = 不装 rootfs）。
  static String? get abiKey {
    final a = Abi.current();
    if (a == Abi.androidArm64) return 'arm64-v8a';
    if (a == Abi.androidArm) return 'armeabi-v7a';
    if (a == Abi.androidX64) return 'x86_64';
    // dart:ffi 的 Abi 枚举没有 32 位 x86 项（12-03 坑清单），x86 32 位模拟器
    // 在此返回 null → 下载页显示「当前平台不需要下载 rootfs」，如实降级。
    return null; // 桌面走系统 shell，不需要 rootfs
  }

  /// 全局共享的 rootfs 目录（**唯一位置，与任何工作区无关**）。
  ///
  /// 【2026-12-04 定案：rootfs 全局共享，工作区各自独立】
  ///   · rootfs 是系统底座（177MB 包 / 400MB+ 解包后），全 App 只装一份，
  ///     所有对话共用 —— 每对话一套会白占 GB 级空间。
  ///   · 工作区是项目文件目录，每个对话一个，彼此隔离。
  ///   · proot 启动时 -r <rootfs>，再 -b <工作区>:/root 把项目目录挂进去。
  ///
  /// 【必须放内部 ext4，绝不放 /sdcard】
  ///   sdcardfs 建不了 symlink（2026-12-04 实测 Operation not permitted），
  ///   而 Debian rootfs 的 lib→usr/lib、bin→usr/bin 全是软链，
  ///   解到那儿会变成空文件 → proot 起不来。
  ///
  /// [appSupportDir] = getApplicationSupportDirectory() 的路径，
  ///   即 /data/user/0/<pkg>/files（内部 ext4）。
  static String globalRootfsDir(String appSupportDir) =>
      '$appSupportDir/rootfs';

  /// workspaceDir 是否在会丢软链的外部存储上。
  static bool isExternalStorage(String dir) {
    final d = dir.trimRight();
    return d.startsWith('/storage/') || d.startsWith('/sdcard');
  }

  /// 本设备该下的卡片（其它架构的包在本机装了也跑不了，不显示）。
  static EnvCard? cardForThisDevice() {
    final key = abiKey;
    if (key == null) return null;
    return _cards[key];
  }

  /// 全部卡片（键 = abiKey；下载环境页只给本机那张）。
  static Map<String, EnvCard> get _cards => {
        'arm64-v8a': EnvCard(
          id: 'cocoon-arm64-v8a',
          title: 'Cocoon AI OS 1.0（arm64）',
          desc: 'Debian 13.8 二创系统 · 预装 Python3.13/pip/Node/npm/gcc/g++/make · '
              'apt 已放开沙箱限制 · proot 终端与 AI 共享。大多数手机选这个。',
          shareUrl: 'https://share.feijipan.com/s/BZfIyP1c',
          fileMatch: 'arm64-v8a.tar.gz',
          sizeText: '225 MB',
          installed: _hasRootfs,
        ),
        'armeabi-v7a': EnvCard(
          id: 'cocoon-armeabi-v7a',
          title: 'Cocoon AI OS 1.0（arm32）',
          desc: 'Debian 13.8 二创系统 · 32 位老机专用 · 同 arm64 版预装内容。'
              '仅 32 位 CPU 的设备可见。',
          shareUrl: 'https://share.feijipan.com/s/BZfIyP1c',
          fileMatch: 'armeabi-v7a.tar.gz',
          sizeText: '193 MB',
          installed: _hasRootfs,
        ),
        'x86_64': EnvCard(
          id: 'cocoon-x86_64',
          title: 'Cocoon AI OS 1.0（x86_64）',
          desc: 'Debian 13.8 二创系统 · 模拟器 / x86 平板专用 · 同 arm64 版预装内容。',
          shareUrl: 'https://share.feijipan.com/s/BZfIyP1c',
          fileMatch: 'x86_64.tar.gz',
          sizeText: '233 MB',
          installed: _hasRootfs,
        ),
        'x86': EnvCard(
          id: 'cocoon-x86',
          title: 'Cocoon AI OS 1.0（x86 32 位）',
          desc: 'Debian 12 bookworm 二创系统 · 32 位模拟器专用（Debian 13 无完整 i386）。',
          shareUrl: 'https://share.feijipan.com/s/BZfIyP1c',
          fileMatch: 'x86.tar.gz',
          sizeText: '219 MB',
          installed: _hasRootfs,
        ),
      };

  /// 安装判据（2026-12-04 主人定案：不校验具体文件路径）
  ///
  /// 【为什么改成只看目录非空】
  ///   之前硬编码 `/usr/bin/apt-get`、`/bin/sh` 这些绝对路径，
  ///   Debian 大版本一换路径就变，判据误判 → 页面显示「未安装」、
  ///   已装好的 rootfs 被当成没装，用户还得重下 141MB。
  ///   现在只认「rootfs 目录存在且里面有东西」，够了。
  static bool _hasRootfs(String dir) {
    try {
      final d = Directory(dir);
      if (!d.existsSync()) return false;
      // 解包完必然有大量文件；空目录 = 没装或解包失败
      return d.listSync(followLinks: false).isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}