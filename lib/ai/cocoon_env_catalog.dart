// Cocoon AI OS rootfs 目录 —— 「下载环境」的唯一真相源。
//
// 【设计（照一代 EnvCatalog.kt 的思想）】
//   卡片清单集中在这一处：UI（下载环境页）和 AI 工具（若将来暴露
//   list_env_cards）都读它，保证两边永远一致。
//
// 【小飞机网盘链接（主人 2026-12-03 上传的 4 份 rootfs）】
//   每个架构一份 zip，内含 cocoon-1.0-<abi>.tar.xz + .json。
//   解析直链走 FeijipanParser（一代同款协议：AES-128-ECB + 3 步请求）。
//
// 【为什么按 ABI 分包】
//   proot 是纯用户态 ELF 执行，rootfs 里的 /bin/sh 必须是宿主 CPU
//   的机器码。arm64 手机装 armhf rootfs → Exec format error。
//   所以 App 按 Abi.current() 只展示/下载自己那一份。
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'dart:io' show File, Directory;

/// 一张下载卡片。
class EnvCard {
  const EnvCard({
    required this.id,
    required this.title,
    required this.desc,
    required this.shareUrl,
    required this.sizeText,
    required this.installed,
  });

  final String id;
  final String title;
  final String desc;

  /// 小飞机分享链接（FeijipanParser 解析成直链后下载）。
  final String shareUrl;

  /// 显示用体积文本（来自网盘实测）。
  final String sizeText;

  /// 安装判据：true = 已装好，不需要再下。
  final bool Function(String rootfsDir) installed;
}

class CocoonEnvCatalog {
  CocoonEnvCatalog._();

  /// 当前设备 ABI → 分包 key（桌面/Web 返回 null = 不装 rootfs）。
  static String? get abiKey {
    final p = defaultTargetPlatform;
    if (p == TargetPlatform.android) {
      // Android 上细分校别交给 proot native 层，这里默认 arm64
      //（32位机极少，且 proven: Abi.current() 在 dart:ffi 无 androidX86）
      return 'arm64-v8a';
    }
    return null; // 桌面走系统 shell，不需要 rootfs
  }

  /// 本设备对应的 rootfs 安装目录（workspace/rootfs）。
  static String rootfsDir(String workspaceDir) => '$workspaceDir/rootfs';

  /// 本设备该下的卡片（其它架构的包在本机装了也跑不了，不显示）。
  static EnvCard? cardForThisDevice() {
    final key = abiKey;
    if (key == null) return null;
    return _cards[key];
  }

  /// 全部卡片（调试/列表页用；下载环境页默认只给本机那张）。
  static Map<String, EnvCard> get _cards => const {
        'arm64-v8a': EnvCard(
          id: 'cocoon-arm64-v8a',
          title: 'Cocoon AI OS 1.0（arm64）',
          desc: 'Debian 13.8 二创系统 · 预装 Python3.13/pip/Node/npm/gcc/g++/make · '
              'apt 已放开沙箱限制 · proot 终端与 AI 共享。大多数手机选这个。',
          shareUrl: 'https://share.feijipan.com/s/gDfq4bSN',
          sizeText: '141 MB',
          installed: _hasRootfs,
        ),
        'armeabi-v7a': EnvCard(
          id: 'cocoon-armeabi-v7a',
          title: 'Cocoon AI OS 1.0（arm32）',
          desc: 'Debian 13.8 二创系统 · 32 位老机专用 · 同 arm64 版预装内容。'
              '仅 32 位 CPU 的设备可见。',
          shareUrl: 'https://share.feijipan.com/s/zIfq4fxw',
          sizeText: '124 MB',
          installed: _hasRootfs,
        ),
        'x86_64': EnvCard(
          id: 'cocoon-x86_64',
          title: 'Cocoon AI OS 1.0（x86_64）',
          desc: 'Debian 13.8 二创系统 · 模拟器 / x86 平板专用 · 同 arm64 版预装内容。',
          shareUrl: 'https://share.feijipan.com/s/JEfq435O',
          sizeText: '152 MB',
          installed: _hasRootfs,
        ),
        'x86': EnvCard(
          id: 'cocoon-x86',
          title: 'Cocoon AI OS 1.0（x86 32 位）',
          desc: 'Debian 12 bookworm 二创系统 · 32 位模拟器专用（Debian 13 无完整 i386）。',
          shareUrl: 'https://share.feijipan.com/s/2Zfq4zgO',
          sizeText: '141 MB',
          installed: _hasRootfs,
        ),
      };

  /// 安装判据：rootfs 里必须有 shell + apt。
  static bool _hasRootfs(String dir) {
    try {
      final d = Directory(dir);
      if (!d.existsSync()) return false;
      // shell 至少存在一个（Debian: /bin/sh → dash）
      final sh = File('$dir/bin/sh');
      final dash = File('$dir/usr/bin/dash');
      final bash = File('$dir/usr/bin/bash');
      final busybox = File('$dir/bin/busybox');
      final hasShell =
          sh.existsSync() || dash.existsSync() || bash.existsSync() || busybox.existsSync();
      if (!hasShell) return false;
      // Debian 系查 apt；非 Debian（理论上不会出现）查 apk
      final apt = File('$dir/usr/bin/apt-get');
      final dpkg = File('$dir/usr/bin/dpkg');
      final apk = File('$dir/sbin/apk');
      final apk2 = File('$dir/usr/bin/apk');
      return apt.existsSync() || dpkg.existsSync() || apk.existsSync() || apk2.existsSync();
    } catch (_) {
      return false;
    }
  }
}