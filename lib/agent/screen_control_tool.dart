// screen_control 工具 —— 屏幕控制（照一代 ScreenControlTools）。
//
// 【一代工具面】11 个 action：observe / tap / long_press / swipe /
//   scroll / type / press / open_app / list_apps / wait / screenshot。
//   坐标 1000×1000 网格（不是像素）；每次 action 返回更新后的屏幕。
//
// 【二代平台路由】
//   Android: MethodChannel → ScreenControlService（无障碍）——本文件。
//   桌面:    DesktopMouseControl（FFI 原生鼠标/键盘），见 desktop_mouse.dart。
//   Web:     不可用（铁律：Web 无 Agent）。
//
// 【无障碍服务连接判断】
//   一代是 ScreenControlManager.allowed。二代在 Kotlin 侧把 connected
//   状态经 MethodChannel 'screen_control' 的 isAvailable 回给 Dart。
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'desktop_screen_control.dart';
import 'tool_registry.dart';
import 'tool_types.dart';

/// 屏幕控制执行通道（Android 桥 + 桌面 FFI 注入）。
abstract class ScreenControlExecutor {
  Future<bool> isAvailable();
  Future<String> execute(Map<String, dynamic> action);
}

/// Android 实现：MethodChannel → ScreenControlService。
class AndroidScreenControl implements ScreenControlExecutor {
  static const _ch = MethodChannel('workspace2/screen_control');

  @override
  Future<bool> isAvailable() async {
    try {
      return await _ch.invokeMethod<bool>('isAvailable') ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String> execute(Map<String, dynamic> action) async {
    try {
      return await _ch.invokeMethod<String>('execute', action) ?? '错误：无返回';
    } on PlatformException catch (e) {
      return '错误：${e.message ?? e.code}';
    }
  }
}

/// screen_control 工具（挂进 ToolRegistry）。
///
/// 【动作语义照一代】
///   observe    → 元素列表（index/label/可点/可输入/坐标/包名）
///   tap / long_press → 元素或 x,y（网格坐标换算像素在 Kotlin 侧做）
///   swipe      → x,y → to_x,to_y
///   scroll     → direction + 可选 element
///   type       → text + submit(API30)
///   press      → key: back/home/recents/notifications/enter
///   open_app   → launcher 名或包名
///   list_apps  → 已装应用
///   wait       → seconds
///   screenshot → JPEG（MediaProjection，Android 8+）
class ScreenControlTool {
  ScreenControlTool({required this.executor});

  final ScreenControlExecutor executor;

  /// 工厂：按平台选执行器（Android=无障碍桥 / 桌面=原生鼠标键盘）。
  static ScreenControlTool? create() {
    if (kIsWebFlag) return null;
    if (Platform.isAndroid) {
      return ScreenControlTool(executor: AndroidScreenControl());
    }
    final desktop = DesktopScreenControl.tryLoad();
    if (desktop != null) {
      return ScreenControlTool(executor: desktop);
    }
    return null;
  }

  static const _spec = ToolSpec(
    'screen_control',
    'Operate the user\'s screen through the explicitly enabled accessibility '
        'service (Android) or native mouse/keyboard control (desktop). '
        'Start with open_app or press home, then observe. Act using indexes '
        'from the latest element list. Each action returns the updated screen. '
        'Coordinates use a 1000 x 1000 grid, not pixels. '
        'tap/long_press: element or x,y; swipe: x,y,to_x,to_y; '
        'scroll: direction and optional element; '
        'type: replace text of element or focused input; '
        'press: back/home/recents/notifications/enter. '
        'Payment/banking apps are excluded. '
        'Ask before irreversible actions unless the user already requested '
        'that exact action.',
    '{"type":"object","properties":{'
        '"action":{"type":"string","enum":["observe","tap","long_press","swipe","scroll","type","press","open_app","list_apps","wait","screenshot"]},'
        '"element":{"type":"integer"},'
        '"x":{"type":"number","minimum":0,"maximum":1000},'
        '"y":{"type":"number","minimum":0,"maximum":1000},'
        '"to_x":{"type":"number","minimum":0,"maximum":1000},'
        '"to_y":{"type":"number","minimum":0,"maximum":1000},'
        '"direction":{"type":"string","enum":["up","down","left","right"]},'
        '"text":{"type":"string"},'
        '"submit":{"type":"boolean"},'
        '"key":{"type":"string","enum":["back","home","recents","notifications","enter"]},'
        '"app":{"type":"string"},'
        '"seconds":{"type":"number","minimum":0.5,"maximum":10}},'
        '"required":["action"]}',
    platform: ToolPlatform.androidOnly,
  );

  ToolSpec spec() => _spec;

  Future<ToolResult> run(ToolCall call) async {
    final a = call.args;
    final available = await executor.isAvailable();
    if (!available) {
      return ToolResult(
        id: call.id,
        name: call.name,
        content:
            '屏幕控制不可用：请到系统设置 → 无障碍 → Workspace2 开启屏幕控制服务',
      );
    }
    final out = await executor.execute(a);
    return ToolResult(id: call.id, name: call.name, content: out);
  }
}

/// 注册进 ToolRegistry（在 main.dart 的 _attachAgent 里调）。
void registerScreenControlTool(ToolRegistry registry) {
  final tool = ScreenControlTool.create();
  if (tool != null) {
    registry.registerScreenControl(tool);
  }
}