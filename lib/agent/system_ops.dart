// 系统操作通道封装 —— 对齐二代 StandardSystemOperationTools / Music / 设备类工具。
//
// 【为什么单独一层】
//   tool_registry.dart 只认 Dart 接口，不碰 MethodChannel 细节。
//   Android 侧在 native_floating/MainActivity.kt 的 workspace2/system 通道实现。
//   非 Android / 无权限时统一返回「可执行指引」文本，绝不抛异常打断 Agent 循环。
//
// 【方法清单（对齐二代 14+ 项）】
//   toast / setClipboard / sendNotification / modifySystemSetting /
//   getSystemSetting / uninstallApp / listInstalledApps / startApp / stopApp /
//   getNotifications / getAppUsageTime / getDeviceLocation / deviceInfo /
//   captureScreenshot / installApp(复用 open_file 通道)
library;

import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class SystemOps {
  SystemOps({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('workspace2/system');

  final MethodChannel _channel;

  static final SystemOps instance = SystemOps();

  bool get _isAndroid =>
      !kIsWeb && Platform.isAndroid;

  /// 通用调用：非 Android 直接返回提示，不抛异常。
  Future<String> _call(String method, [Map<String, dynamic>? args]) async {
    if (!_isAndroid) {
      return '错误：$method 仅 Android 可用（当前桌面/Web 端不支持）。';
    }
    try {
      final r = await _channel.invokeMethod<String>(method, args);
      return r ?? '';
    } on PlatformException catch (e) {
      return '错误：$method 调用失败：${e.code} ${e.message ?? ''}';
    } catch (e) {
      return '错误：$method 异常：$e';
    }
  }

  Future<String> toast(String text) =>
      _call('toast', {'text': text});

  Future<String> setClipboard(String text) =>
      _call('setClipboard', {'text': text});

  Future<String> sendNotification(String title, String message) =>
      _call('sendNotification', {'title': title, 'body': message});

  /// 对齐二代：namespace(system/secure/global) + setting + value。
  Future<String> modifySystemSetting(
          String namespace, String setting, String value) =>
      _call('modifySystemSetting',
          {'namespace': namespace, 'setting': setting, 'value': value});

  Future<String> getSystemSetting(String namespace, String setting) =>
      _call('getSystemSetting', {'namespace': namespace, 'setting': setting});

  Future<String> uninstallApp(String packageName) =>
      _call('uninstallApp', {'package_name': packageName});

  Future<String> listInstalledApps() =>
      _call('listInstalledApps');

  Future<String> startApp(String packageName) =>
      _call('startApp', {'package_name': packageName});

  Future<String> stopApp(String packageName) =>
      _call('stopApp', {'package_name': packageName});

  Future<String> getNotifications({int limit = 10, bool includeOngoing = false}) =>
      _call('getNotifications', {'limit': limit, 'include_ongoing': includeOngoing});

  Future<String> getAppUsageTime({
    String packageName = '',
    int sinceHours = 24,
    int limit = 20,
    bool includeSystemApps = false,
  }) =>
      _call('getAppUsageTime', {
        'package_name': packageName,
        'since_hours': sinceHours,
        'limit': limit,
        'include_system_apps': includeSystemApps,
      });

  Future<String> getDeviceLocation() =>
      _call('getDeviceLocation');

  Future<String> deviceInfo() =>
      _call('deviceInfo');

  Future<String> captureScreenshot() =>
      _call('captureScreenshot');

  /// 动态申请定位权限（由工具在拿到「无权限」提示时主动调一次）。
  Future<String> requestLocationPermission() =>
      _call('requestLocationPermission');

  /// 引导去「通知使用权」设置页。
  Future<String> openNotificationAccessSettings() =>
      _call('openNotificationAccessSettings');

  /// 引导去「使用情况访问」设置页。
  Future<String> openUsageAccessSettings() =>
      _call('openUsageAccessSettings');

  /// 引导去「修改系统设置」授权页。
  Future<String> openWriteSettings() =>
      _call('openWriteSettings');
}
