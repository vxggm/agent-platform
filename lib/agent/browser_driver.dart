// 浏览器驱动 —— 安卓走系统 WebView（MethodChannel），桌面/macOS 走 CDP。
// 控制层 JS 脚本在 browser_control.dart（照二代 RuntimeBrowserAutomationController）。
library;

import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import 'browser_control.dart' show BrowserDriver;
import 'cdp_client.dart' show CdpEndpoint, CdpSession, CdpTarget;

/// 安卓系统 WebView 驱动（离屏，MethodChannel workspace2/browser）。
class AndroidWebViewDriver implements BrowserDriver {
  AndroidWebViewDriver() : _ch = const MethodChannel('workspace2/browser');
  final MethodChannel _ch;

  @override
  bool get available => !kIsWeb && Platform.isAndroid;
  @override
  Future<String> navigate(String url) async =>
      await _ch.invokeMethod<String>('navigate', {'url': url}) ?? 'OK';
  @override
  Future<void> navigateBack() async =>
      await _ch.invokeMethod<void>('navigateBack');
  @override
  Future<void> close() async => await _ch.invokeMethod<void>('close');
  @override
  Future<void> closeAll() async => await _ch.invokeMethod<void>('closeAll');
  @override
  Future<String> tabs(String action, {String? url, int? index}) async =>
      await _ch.invokeMethod<String>('tabs', {
        'action': action,
        if (url != null) 'url': url,
        if (index != null) 'index': index,
      }) ?? '[]';
  @override
  Future<Object?> runJavaScript(String script,
      {bool returningResult = false}) async {
    return _ch.invokeMethod<Object?>('runJavaScript', {
      'script': script, 'returningResult': returningResult,
    });
  }
}

/// 桌面 CDP 驱动 —— chrome-headless-shell（Windows/macOS/Linux）。
class DesktopCdpDriver implements BrowserDriver {
  DesktopCdpDriver({this.port = 9222});
  final int port;
  late final CdpEndpoint _endpoint = CdpEndpoint(port);
  CdpSession? _session;
  String _targetId = '';

  @override
  bool get available => !kIsWeb &&
      (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  Future<CdpSession> _ensure() async {
    if (_session != null) return _session!;
    final targets = await _endpoint.listTargets();
    final CdpTarget target;
    if (targets.isNotEmpty) {
      target = targets.first;
    } else {
      final t = await _endpoint.newTarget(url: 'about:blank');
      if (t == null) {
        throw StateError('CDP 标签创建失败：headless-shell 未启动（下载环境安装后需先启动）');
      }
      target = t;
    }
    _targetId = target.id;
    _session = await CdpSession.connect(target.webSocketDebuggerUrl);
    return _session!;
  }

  @override
  Future<String> navigate(String url) async {
    final s = await _ensure();
    await s.call('Page.navigate', {'url': url});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return url;
  }

  @override
  Future<void> navigateBack() async {
    final s = await _ensure();
    await s.call('Runtime.evaluate', {'expression': 'history.back()'});
  }

  @override
  Future<void> close() async {
    if (_targetId.isNotEmpty) await _endpoint.closeTarget(_targetId);
    _session?.close();
    _session = null;
    _targetId = '';
  }

  @override
  Future<void> closeAll() async {
    for (final t in await _endpoint.listTargets()) {
      await _endpoint.closeTarget(t.id);
    }
    _session?.close();
    _session = null;
  }

  @override
  Future<String> tabs(String action, {String? url, int? index}) async {
    final targets = await _endpoint.listTargets();
    switch (action) {
      case 'list':
        return '[' + targets.map((t) =>
          '{"sessionId":"${t.id}","url":"${t.url}"}').join(',') + ']';
      case 'create':
        return (await _endpoint.newTarget(url: url))?.id ?? '';
      case 'select':
        if (index != null && index < targets.length) {
          await _endpoint.activate(targets[index].id);
          _session = null;
          return targets[index].id;
        }
        return '';
      case 'close':
        if (index != null && index < targets.length) {
          await _endpoint.closeTarget(targets[index].id);
        }
        return 'OK';
      default:
        return 'OK';
    }
  }

  @override
  Future<Object?> runJavaScript(String script,
      {bool returningResult = false}) async {
    final s = await _ensure();
    if (returningResult) return s.evaluate(script);
    await s.evaluate(script);
    return 'OK';
  }
}

BrowserDriver createBrowserDriver() {
  if (!kIsWeb && Platform.isAndroid) return AndroidWebViewDriver();
  return DesktopCdpDriver();
}