import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class BatteryOptimization {
  BatteryOptimization._();

  static const _channel = MethodChannel('workspace2/system');
  static const _keyChecked = 'battery_optimization_checked_v1';

  static bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  /// 首次发送时调用：已检查过或非 Android 直接返回；否则检测豁免状态，
  /// 未豁免则弹出系统豁免请求（只弹一次）。
  static Future<void> checkAndRequestOnce() async {
    if (!_isAndroid) return;
    final sp = await SharedPreferences.getInstance();
    if (sp.getBool(_keyChecked) == true) return;
    await sp.setBool(_keyChecked, true);
    try {
      final ignored =
          await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations') ??
              false;
      if (!ignored) {
        await _channel.invokeMethod('requestIgnoreBatteryOptimizations');
      }
    } catch (_) {}
  }
}