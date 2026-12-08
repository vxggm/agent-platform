// 浏览器驱动实现 —— 安卓走系统 WebView（MethodChannel），桌面走 CDP 占位。
// 控制层 JS 脚本在 browser_control.dart（照二代 RuntimeBrowserAutomationController）。
library;

import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import 'browser_control.dart' show BrowserDriver;

/// 安卓系统 WebView 驱动（离屏内核，MethodChannel workspace2/browser）。
class AndroidWebViewDriver implements BrowserDriver {
  AndroidWebViewDriver() : _ch = const MethodChannel('workspace2/browser');
  final MethodChannel _ch;

  @override
  bool get available => !kIsWeb && Platform.isAndroid;

  @override
  Future<String> navigate(String url) async {
    final r = await _ch.invokeMethod<String>('navigate', {'url': url});
    return r ?? 'OK';
  }

  @override
  Future<void> navigateBack() async {
    await _ch.invokeMethod<void>('navigateBack');
  }

  @override
  Future<void> close() async {
    await _ch.invokeMethod<void>('close');
  }

  @override
  Future<void> closeAll() async {
    await _ch.invokeMethod<void>('closeAll');
  }

  @override
  Future<String> tabs(String action, {String? url, int? index}) async {
    final r = await _ch.invokeMethod<String>('tabs', {
      'action': action,
      if (url != null) 'url': url,
      if (index != null) 'index': index,
    });
    return r ?? '[]';
  }

  @override
  Future<Object?> runJavaScript(String script,
      {bool returningResult = false}) async {
    return _ch.invokeMethod<Object?>('runJavaScript', {
      'script': script,
      'returningResult': returningResult,
    });
  }
}

/// 桌面 CDP 驱动占位 —— 下载环境装上 chrome-headless-shell 后启用。
/// 现在返回明确提示，不崩、不悬空。
class DesktopCdpDriver implements BrowserDriver {
  DesktopCdpDriver({this.binaryPath});
  final String? binaryPath;

  @override
  bool get available => false; // 装上 headless-shell 后改 true

  @override
  Future<String> navigate(String url) async => _notReady();
  @override
  Future<void> navigateBack() async => _notReady();
  @override
  Future<void> close() async => _notReady();
  @override
  Future<void> closeAll() async => _notReady();
  @override
  Future<String> tabs(String action, {String? url, int? index}) async =>
      _notReady();
  @override
  Future<Object?> runJavaScript(String script,
      {bool returningResult = false}) async => _notReady();

  Never _notReady() => throw StateError(
      '桌面浏览器内核未就绪：请在「设置 → 下载环境」安装 Chrome Headless Shell');
}

/// 按平台选驱动。
BrowserDriver createBrowserDriver() {
  if (!kIsWeb && Platform.isAndroid) return AndroidWebViewDriver();
  return DesktopCdpDriver();
}
