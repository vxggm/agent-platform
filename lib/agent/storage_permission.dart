// StoragePermission —— 「所有文件访问」授权通道（Dart 侧封装）。
//
// 【为什么要它】
//   rootfs 装在 App 私有目录（getApplicationSupportDirectory）其实不需要
//   任何储存权限；但只要用户在「工作区」里选了 /sdcard 下的目录当 workspace
//   （WorkspaceStore.current 可以是外部路径），proot 就写不进去。
//   照一代方案：Android 11+ 申请 MANAGE_EXTERNAL_STORAGE，10- 走 runtime。
//
// 【Kotlin 对端】android/native_floating/MainActivity.kt → channel
//   "workspace2/system" 的 isManageStorageGranted / requestManageStorage /
//   requestLegacyStorage 三个方法。prepare_android.py 会把它装进 src/main。
//
// 【为什么不阻塞启动】
//   授权页会盖在 App 上，await 它会导致启动白屏。所以 fire-and-forget，
//   用户回来时下次 _start() 自然复查。
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class StoragePermission {
  StoragePermission._();

  static const MethodChannel _system = MethodChannel('workspace2/system');
  static const _keyOnboarded = 'permissions_onboarded_v1';

  /// 是否已经走过权限引导页（存本地，别每次启动都弹）。
  static Future<bool> isOnboarded() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
    final sp = await SharedPreferences.getInstance();
    return sp.getBool(_keyOnboarded) ?? false;
  }

  static Future<void> markOnboarded() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_keyOnboarded, true);
  }

  /// 重置引导（设置里可加入口，重新走权限页）。
  static Future<void> resetOnboarded() async {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_keyOnboarded);
  }

  /// 是否已拿到完整储存访问权（桌面/Web 恒 true）。
  static Future<bool> isGranted() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
    try {
      final v = await _system.invokeMethod<bool>('isManageStorageGranted');
      return v ?? true;
    } catch (_) {
      return true; // 通道异常不挡路（真写不进时会在解包阶段报错）
    }
  }

  /// 申请：11+ 跳系统「所有文件访问」页，10- 弹 runtime 对话框。
  /// 返回 true = 已经拥有；false = 已把用户送去授权页/弹窗。
  static Future<bool> request() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
    try {
      if (await isGranted()) return true;
      final v = await _system.invokeMethod<bool>('requestManageStorage');
      if (v == true) return true;
      // 10- 的 runtime 弹窗
      try {
        await _system.invokeMethod<bool>('requestLegacyStorage');
      } catch (_) {}
      return false;
    } catch (_) {
      return false;
    }
  }

  /// 【2026-12-24】是否已就「使用情况访问」提示过老用户（避免跳过时无限重弹）。
  static const _keyUsagePrompted = 'usage_stats_prompted_v1';
  static Future<bool> isUsagePrompted() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getBool(_keyUsagePrompted) ?? false;
  }
  static Future<void> markUsagePrompted() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_keyUsagePrompted, true);
  }

  /// 【2026-12-24】是否已授予「使用情况访问」权限（get_usage_stats 依赖）。
  static Future<bool> isUsageStatsGranted() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
    try {
      return await _system.invokeMethod<bool>('hasUsageStatsPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 跳系统「使用情况访问」授权页。
  static Future<void> requestUsageStats() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _system.invokeMethod<void>('openUsageAccessSettings');
    } catch (_) {}
  }

  /// 启动即申请（fire-and-forget，绝不 await 阻塞 _boot）。
  static void requestOnBoot() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    // 故意不 await：授权页盖上来时启动流程已经跑完
    request().catchError((_) => false);
  }
}
