// Native 资产部署器 —— 把 CI 构建的 proot / libshxpty 从 APK assets
// 拷到应用私有目录并 chmod，供 dlopen / exec 使用。
//
// 【为什么要拷而不是直接用】
//   · assets 里的文件是压缩态、无执行位，DynamicLibrary.open 和
//     exec 都要求真实文件路径 + x 权限
//   · 拷到 filesDir 后加 0700，版本比对后增量覆盖
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

/// 部署结果。
class NativeDeployResult {
  NativeDeployResult({required this.prootPath, this.ptySoPath});
  final String prootPath;
  final String? ptySoPath;
}

class NativeDeployer {
  /// 当前设备 ABI 对应的 asset 变体名。
  ///
  /// 【为什么不能写死 'arm64'】
  ///   曾经写死成 `static String get _abi => 'arm64';`。后果：
  ///   · armeabi-v7a 分包（32 位老机）里装的是 arm64 proot
  ///     → 一执行就是 Exec format error
  ///   · x86_64 分包（模拟器 / x86 平板）同样拿 arm64 proot
  ///     → 终端按钮点了必崩
  ///   也就是说「出了三个分包」但只有 arm64 那个真能跑，
  ///   另外两个是能装不能用的假货。必须按运行时 ABI 选。
  ///
  /// 【取值来源】
  ///   dart:io 的 Abi.current()，Flutter 3.10+ 稳定 API。
  ///   · Abi.androidArm64  → proot-arm64
  ///   · Abi.androidArm    → proot-arm32
  ///   · Abi.androidX64    → proot-x64
  ///   · 其余（linuxX64/windowsX64/macOS 系列）→ 桌面走系统自带，
  ///     这里返回 null，deploy() 直接不部署（桌面不用 APK 里的 proot）
  static String? get _abi {
    final a = Abi.current();
    if (a == Abi.androidArm64) return 'arm64';
    if (a == Abi.androidArm) return 'arm32';
    if (a == Abi.androidX64) return 'x64';
    return null;
  }

  /// 部署到 filesDir/native/。幂等：目标已在且大小一致就跳过。
  ///
  /// 返回 null 的情况：
  ///   · 非 Android（桌面/Web 不用 assets 里的 proot）
  ///   · 当前 ABI 不在三档支持范围内（如 x86 32 位模拟器，CI 未编 proot-x86）
  static Future<NativeDeployResult?> deploy() async {
    final abi = _abi;
    if (abi == null) return null;

    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}/native');
      await dir.create(recursive: true);

      final prootPath = '${dir.path}/proot';
      await _deployAsset('native/proot-$abi', prootPath, executable: true);

      String? ptyPath;
      try {
        ptyPath = '${dir.path}/libshxpty.so';
        await _deployAsset(
          'native/libshxpty-$abi.so',
          ptyPath,
          executable: false,
        );
      } catch (_) {
        ptyPath = null; // so 缺失不阻塞 proot 部署
      }

      return NativeDeployResult(prootPath: prootPath, ptySoPath: ptyPath);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _deployAsset(
    String asset,
    String dest, {
    required bool executable,
  }) async {
    final data = await rootBundle.load(asset);
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);

    final f = File(dest);
    var skip = false;
    if (await f.exists()) {
      // 大小一致就认为已部署（assets 内容随构建变化，大小是足够信号）
      final old = await f.length();
      skip = old == bytes.length;
    }
    if (!skip) {
      await f.writeAsBytes(bytes, flush: true);
    }
    // chmod：dart:io 没有 chmod，用 Process.run 走系统命令。
    // 静态 proot 是自家产物，/system/bin/linker64 可执行链路无依赖。
    final r = await Process.run('chmod', ['0700', dest]);
    if (r.exitCode != 0) {
      throw Exception('chmod 失败: ${r.stderr}');
    }
    if (!executable) {
      // so 只要可读就行，0700 也够（dlopen 同 uid）
    }
  }
}