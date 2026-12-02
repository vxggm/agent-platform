// 对话小窗 MethodChannel 服务端 —— 一代 FloatingSessionHub 的 Dart 等价物。
//
// 【语义（与一代 FloatingSessionHub 逐条对应）】
//   Kotlin 悬浮窗（AgentFloatingService）经 channel 拉取状态 / 发送 / 停止：
//     getState(sessionId) → {title, busy, messages:[{user, text}]}
//     send({sessionId, text}) → bool（busy 时 false，照一代 floatingSend）
//     stop(sessionId) → void（照一代 floatingStop）
//   小窗**不是第二个引擎**：三条消息全部落在同一个 ChatController 上，
//   与一代「同一 ChatStore 两个视图」铁律一致。
//
// 【engine id】Kotlin 侧用 FlutterEngineCache 拿主引擎（id: workspace2_main_engine）。
//   在 MainActivity 里缓存引擎由 prepare_android.py 注入（下一步）。
import 'package:flutter/services.dart';

import 'chat_controller.dart';

/// 全局持有当前 controller（main.dart 的 _chat 直接赋值进来）。
class FloatingChannel {
  FloatingChannel._();

  static const MethodChannel _ch = MethodChannel('workspace2/floating');

  static ChatController? _controller;
  static bool _installed = false;

  /// 绑定 controller（每次 _chat 重建后调用）。
  static void bind(ChatController controller) {
    _controller = controller;
    _install();
  }

  static void _install() {
    if (_installed) return;
    _installed = true;
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'getState':
          return _stateSnapshot('${call.arguments ?? ''}');
        case 'send':
          final args = call.arguments as Map?;
          final sid = '${args?['sessionId'] ?? ''}';
          final text = '${args?['text'] ?? ''}';
          return _send(sid, text);
        case 'stop':
          _controller?.stop();
          return null;
        default:
          throw MissingPluginException();
      }
    });
  }

  /// 快照（照一代 Snapshot：title/busy/messages，小窗只吃文本与 busy）。
  static Map<String, dynamic> _stateSnapshot(String sessionId) {
    final c = _controller;
    if (c == null || (sessionId.isNotEmpty && c.sessionId != sessionId)) {
      return {'title': '对话小窗', 'busy': false, 'messages': const []};
    }
    return {
      'title': c.sessionTitle,
      'busy': c.isBusy,
      // 只给最近 50 条（一代 windowCount=32 的等价缩量），
      // 文本截断 800 字符防大回复把通道打爆。
      'messages': [
        for (final m in c.messages.takeLast(50))
          {
            'user': m.isUser,
            'text': _trim(m.text.trim().isEmpty
                ? (m.errorText ?? (m.streaming ? '…' : ''))
                : m.text),
          },
      ],
    };
  }

  static String _trim(String s) =>
      s.length <= 800 ? s : '${s.substring(0, 800)}…';

  /// 发送（busy 拒绝照一代 floatingSend 返回 false）。
  static bool _send(String sessionId, String text) {
    final c = _controller;
    if (c == null || c.isBusy) return false;
    if (sessionId.isNotEmpty && c.sessionId != sessionId) return false;
    // fire-and-forget：小窗不等待流结束
    Future<void>.microtask(() => c.sendWithImages(text, const []));
    return true;
  }
}

extension _TakeLast<T> on List<T> {
  List<T> takeLast(int n) =>
      length <= n ? List<T>.from(this) : sublist(length - n);
}