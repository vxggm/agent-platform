// 对话控制器：把 AI 客户端、事件累加器、会话消息串起来。
//
// 【这是「让对话真正跑起来」的核心】
//   之前 chat_page 只吃静态 List<ChatMessageVM>，现在换成
//   由本控制器驱动的动态列表。
//
// 【状态机】
//   idle ──send()──> streaming ──Finish──> idle
//                       │
//                       └──error──> error ──retry()──> streaming
//
// 【为什么要节流】
//   SSE 每几毫秒就来一个 chunk，直接 setState 会把 UI 打满。
//   这里用 16ms（约 60fps）合并一次通知，肉眼完全流畅。
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../ai/ai_client.dart';
import '../../ai/message_accumulator.dart';
import '../../ai/models.dart';

/// 对话状态。
enum ChatPhase { idle, streaming, error }

/// 一条可渲染的消息。
class ChatMessage {
  ChatMessage({
    required this.id,
    required this.isUser,
    required this.message,
    this.errorText,
    this.streaming = false,
  });

  final String id;
  final bool isUser;

  /// 消息本体（部件化）。
  UIMessage message;

  /// 出错时显示的文字（红字）。
  String? errorText;

  /// 是否还在流式输出。
  bool streaming;

  /// 正文纯文本（Markdown 源）。
  String get text => message.textContent;

  /// 思考内容拼接。
  String get reasoning => message.reasoningContent;

  /// 是否还有未完成的思考。
  bool get hasStreamingReasoning => message.hasStreamingReasoning;
}

/// 对话控制器。一个会话一个实例。
class ChatController extends ChangeNotifier {
  ChatController({
    required this.config,
    AiClient? client,
  }) : _client = client ?? AiClient();

  /// 当前 provider 配置（可在设置页改）。
  ProviderConfig config;

  final AiClient _client;

  final List<ChatMessage> _messages = [];
  List<ChatMessage> get messages => List.unmodifiable(_messages);

  ChatPhase _phase = ChatPhase.idle;
  ChatPhase get phase => _phase;
  bool get isBusy => _phase == ChatPhase.streaming;

  String? _lastError;
  String? get lastError => _lastError;

  /// 最近一次的 token 用量（底栏显示）。
  TokenUsage? _lastUsage;
  TokenUsage? get lastUsage => _lastUsage;

  StreamSubscription<StreamChunk>? _sub;

  /// 当前流式消息的累加器（用于中断时保留已收到的内容）。
  StreamMessageAccumulator? _acc;
  ChatMessage? _streamingMessage;

  // 节流：16ms 内多次变化只通知一次
  Timer? _notifyTimer;
  bool _notifyPending = false;

  void _notifyThrottled() {
    if (_notifyPending) return;
    _notifyPending = true;
    _notifyTimer ??= Timer(const Duration(milliseconds: 16), () {
      _notifyPending = false;
      _notifyTimer = null;
      notifyListeners();
    });
  }

  /// 发送一条用户消息并开始流式接收。
  Future<void> send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || isBusy) return;

    // 1. 落用户消息
    _messages.add(ChatMessage(
      id: 'u-${DateTime.now().microsecondsSinceEpoch}',
      isUser: true,
      message: UIMessage(
        role: MessageRole.user,
        parts: [TextPart(trimmed)],
        createdAt: DateTime.now(),
      ),
    ));
    notifyListeners();

    // 2. 建占位的助手消息
    final assistantId = 'a-${DateTime.now().microsecondsSinceEpoch}';
    final placeholder = ChatMessage(
      id: assistantId,
      isUser: false,
      streaming: true,
      message: UIMessage(role: MessageRole.assistant, parts: const []),
    );
    _messages.add(placeholder);
    _streamingMessage = placeholder;

    final acc = StreamMessageAccumulator(model: config.model);
    _acc = acc;
    _phase = ChatPhase.streaming;
    _lastError = null;
    notifyListeners();

    try {
      // 3. 组请求消息（历史 + 本轮）
      final history = _messages
          .where((m) => m.id != assistantId)
          .map((m) => m.message)
          .toList();

      // 4. 订阅流
      final stream = _client.stream(history, config);
      final completer = Completer<void>();

      _sub = stream.listen(
        (chunk) {
          acc.apply(chunk);
          // 每次事件都刷新占位消息的内容
          placeholder.message = acc.snapshot();
          if (chunk is Finish) {
            _lastUsage = acc.usage;
          }
          _notifyThrottled();
        },
        onError: (Object e, StackTrace st) {
          _lastError = _friendlyError(e);
          placeholder.errorText = _lastError;
          placeholder.streaming = false;
          _phase = ChatPhase.error;
          notifyListeners();
          if (!completer.isCompleted) completer.complete();
        },
        onDone: () {
          placeholder.message = acc.snapshot();
          placeholder.streaming = false;
          _lastUsage = acc.usage;
          if (_phase != ChatPhase.error) _phase = ChatPhase.idle;
          notifyListeners();
          if (!completer.isCompleted) completer.complete();
        },
        cancelOnError: true,
      );

      await completer.future;
    } catch (e) {
      _lastError = _friendlyError(e);
      placeholder.errorText = _lastError;
      placeholder.streaming = false;
      _phase = ChatPhase.error;
      notifyListeners();
    } finally {
      await _sub?.cancel();
      _sub = null;
      acc.dispose();
      _acc = null;
      _streamingMessage = null;
      if (_phase == ChatPhase.streaming) _phase = ChatPhase.idle;
      notifyListeners();
    }
  }

  /// 中断当前生成（保留已收到的内容）。
  Future<void> stop() async {
    if (!isBusy) return;
    await _sub?.cancel();
    _sub = null;
    final msg = _streamingMessage;
    final acc = _acc;
    if (msg != null && acc != null) {
      msg.message = acc.snapshot();
      msg.streaming = false;
    }
    _phase = ChatPhase.idle;
    notifyListeners();
  }

  /// 出错后重发最后一条用户消息。
  Future<void> retry() async {
    if (isBusy) return;
    final lastUser = _messages.lastWhere(
      (m) => m.isUser,
      orElse: () => ChatMessage(
        id: '',
        isUser: true,
        message: UIMessage(role: MessageRole.user, parts: const []),
      ),
    );
    if (lastUser.id.isEmpty) return;
    final text = lastUser.text;
    // 移除那条失败的助手消息和最后一条用户消息，重新发
    _messages.removeWhere((m) => !m.isUser && m.errorText != null);
    if (_messages.isNotEmpty && _messages.last.isUser) {
      _messages.removeLast();
    }
    notifyListeners();
    await send(text);
  }

  /// 清空会话。
  void clear() {
    _messages.clear();
    _phase = ChatPhase.idle;
    _lastError = null;
    _lastUsage = null;
    notifyListeners();
  }

  /// 切模型 / 渠道（不改历史）。
  void updateConfig(ProviderConfig next) {
    config = next;
    notifyListeners();
  }

  /// 把异常翻译成「人话 + 原始信息」。
  ///
  /// 【为什么不能只给一句“网络连接失败”】
  ///   之前的实现把 SocketException 统一换成「网络连接失败，请检查网络或代理」，
  ///   原始信息（哪个域名、哪个端口、什么 errno）全被吃掉，主人根本没法排查。
  ///   现在：前缀给结论，换行后附原始异常文本 + 目标 URL。
  String _friendlyError(Object e) {
    if (e is AiHttpException) {
      // 带上请求 URL，方便判断是打到了真实端点还是打错了
      final u = e.url;
      final base = e.readableMessage;
      return u == null ? base : '$base\n$u';
    }
    if (e is AiProtocolException) return e.message;

    final s = e.toString();
    final url = config.trimmedBase;

    if (s.contains('HandshakeException')) {
      return 'TLS 握手失败（代理证书 / 系统时间 / SNI 拦截）\n目标: $url\n原始: $s';
    }
    if (s.contains('SocketException')) {
      return 'TCP 连接失败（域名不通 / 端口被封 / 无网络 / 缺 INTERNET 权限）\n'
          '目标: $url\n原始: $s';
    }
    if (s.contains('TimeoutException')) {
      return '请求超时\n目标: $url\n原始: $s';
    }
    if (s.contains('FormatException')) {
      return '响应不是合法 JSON（可能被网关/代理返回了 HTML 错误页）\n'
          '目标: $url\n原始: $s';
    }
    return '${e.runtimeType}: $s\n目标: $url';
  }

  @override
  void dispose() {
    _notifyTimer?.cancel();
    _sub?.cancel();
    _acc?.dispose();
    _client.close();
    super.dispose();
  }
}