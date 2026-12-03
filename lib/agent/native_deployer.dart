// Native 路径解析器 —— jniLibs 方案（照一代 SandboxInstaller.kt:60-64）。
//
// 【为什么不再从 assets 拷贝】
//   proot（改名 libproot.so）与 libshxpty.so 直接进 APK 的 jniLibs/，
//   --split-per-abi 自动按架构切分；运行时用 applicationInfo.nativeLibraryDir
//   定位 —— Android 保证该目录可 exec，无需部署、无需 chmod。
//
// 【trick】proot 可执行文件改名 lib*.so 就能进 jniLibs
//   （ELF 可执行与共享库格式兼容，Termux 同款做法）。
import 'dart:io' show File;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';

/// 解析结果（字段名保持与旧版一致，调用方无需改动）。
class NativeDeployResult {
  NativeDeployResult({required this.prootPath, this.ptySoPath, this.xzPath});
  final String prootPath;
  final String? ptySoPath;

  /// jniLibs 里的 libxz.so（xz 解码器）。编进 jniLibs 才有值。
  /// 解包 tar.xz 靠它：libxz.so -dc <tar.xz> | toybox tar -xf -
  final String? xzPath;
}

class NativeDeployer {
  static const MethodChannel _system = MethodChannel('workspace2/system');

  /// 解析 jniLibs 内的 native 路径。
  ///
  /// 返回 null：非 Android（桌面/Web 不用 APK 里的 proot）。
  static Future<NativeDeployResult?> deploy() async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final dir = await _nativeLibraryDir();
      if (dir == null || dir.isEmpty) return null;
      // libxz.so 是可选的：编进 jniLibs 才有值（解 tar.xz 靠它）
      final xz = File('$dir/libxz.so');
      return NativeDeployResult(
        prootPath: '$dir/libproot.so',
        ptySoPath: '$dir/libshxpty.so',
        xzPath: xz.existsSync() ? xz.path : null,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _nativeLibraryDir() async {
    try {
      return await _system.invokeMethod<String>('nativeLibraryDir');
    } catch (_) {
      return null;
    }
  }
}