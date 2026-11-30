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
import '../../data/session_store.dart';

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
    String? sessionId,
    String? title,
  })  : _client = client ?? AiClient(),
        sessionId = sessionId ??
            's${DateTime.now().microsecondsSinceEpoch}',
        sessionTitle = title ?? '新对话';

  /// 本会话的稳定 id（持久化文件名用它）。
  ///
  /// 【为什么 id 在构造时就要定】
  ///   之前完全没有会话概念，导致对话无法落盘 —— 主人反馈的
  ///   「你甚至对话数据都无法持久化」就是这个。现在每个 controller
  ///   天生带一个 id，写盘时直接用。
  final String sessionId;

  /// 会话标题（自动从首条用户消息生成，可在侧栏改）。
  String sessionTitle;

  /// 会话最后更新时间（索引排序用）。
  DateTime _updatedAt = DateTime.now();
  DateTime get updatedAt => _updatedAt;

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

  /// 进行中那次 send() 的完成信号。
  ///
  /// 【为什么提到字段层】
  ///   原来它是 send() 里的局部 Completer：只有 onDone/onError 能完成，
  ///   stop() 碰不到它 → 中断后 send() 永远挂在 await 上，
  ///   finally 不执行、isBusy 降不下来。详见 stop() 的注释。
  Completer<void>? _completer;

  /// 当前这一轮流式输出的代号。
  ///
  /// 【为什么需要它】
  ///   中断 / 立刻再发一句之后，旧那轮的网络回调可能还会到达
  ///   （onData / onError / onDone 各来一次）。没有代号的话：
  ///     · 迟到的 chunk 会把已中断的消息又写长一截
  ///     · 迟到的 onDone 会把新一轮的 _phase 误置成 idle
  ///     · 旧 send() 的 finally 会把新一轮的 _sub / _completer 清成 null
  ///       → 新一轮再也收不到「停止」信号
  ///   每次 send() 取号，stop() 与下一次 send() 都 ++，回调一发号即失效。
  int _streamGen = 0;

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

  // ============================================================
  // 持久化
  // ============================================================
  //
  // 【策略】
  //   · 流式期间：500ms 防抖，最多每 0.5s 落一次盘（不能每 16ms 写文件，
  //     那会把闪存写爆，也会卡主线程）
  //   · 流式结束 / 出错 / 中断：立即 flush
  //   · clear()：写一个空会话（不删文件，保留可回滚）
  //   · 每条消息落盘时不带 streaming 标记 —— 重启后不应又「装成在生成」
  //
  // 【为什么单独包一层 _persist 而不是散在各处 await】
  //   调用方（send/onDone/...）不该被写盘阻塞，也不该关心失败。
  //   这里统一 fire-and-forget，并用 _persisting 串行化，避免两次写
  //   交叉把文件写坏（原子写已经防了一半，串行更稳）。

  Timer? _persistTimer;
  bool _persisting = false;
  bool _persistQueued = false;

  /// 生成快照用于落盘（过滤掉临时 streaming 标记）。
  List<StoredMessage> _snapshotForDisk() {
    return _messages
        .map((m) => StoredMessage(
              id: m.id,
              message: m.message,
              errorText: m.errorText,
            ))
        .toList();
  }

  /// 立即写盘（串行化）。
  Future<void> flush() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (_persisting) {
      _persistQueued = true;
      return;
    }
    _persisting = true;
    try {
      _updatedAt = DateTime.now();
      final msgs = _snapshotForDisk();
      // 1) 消息体
      await SessionStore.saveMessages(sessionId, msgs);
      // 2) 索引
      final last = msgs.isEmpty
          ? ''
          : msgs.last.message.textContent.replaceAll(RegExp(r'\s+'), ' ').trim();
      await SessionStore.upsertMeta(SessionMeta(
        id: sessionId,
        title: sessionTitle,
        updatedAt: _updatedAt,
        messageCount: msgs.length,
        preview: last.length <= 40 ? last : '${last.substring(0, 40)}…',
      ));
    } catch (_) {
      // 持久化失败绝不影响对话本身（存储满 / 权限异常等）
    } finally {
      _persisting = false;
      if (_persistQueued) {
        _persistQueued = false;
        // 递归下一轮，把排队期间的最新状态写下去
        await flush();
      }
    }
  }

  /// 防抖写盘：500ms 内多次调用只写一次。
  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 500), flush);
  }

  /// 发送一条用户消息并开始流式接收。
  Future<void> send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || isBusy) return;

    // 1. 落用户消息
    // 首条用户消息 → 自动生成会话标题（原版侧栏显示的就是对话主题，
    // 不是一排「新对话」）。
    final isFirstUserMsg = !_messages.any((m) => m.isUser);
    if (isFirstUserMsg) sessionTitle = autoTitle(trimmed);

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
    // 用户消息立即落盘：哪怕后续流失败，用户输入也不该丢
    await flush();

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

    // 本轮取号：之后所有回调都要先验证「我还是当前这一轮」。
    // ⚠ 必须声明在 try 外面 —— finally 里要用它判断「该不该清理共享字段」。
    final gen = ++_streamGen;

    try {
      // 3. 组请求消息（历史 + 本轮）
      final history = _messages
          .where((m) => m.id != assistantId)
          .map((m) => m.message)
          .toList();

      // 4. 订阅流
      final stream = _client.stream(history, config);
      // 提到字段层，让 stop() 也能完成它（否则中断后 send 永远不返回）
      final completer = Completer<void>();
      _completer = completer;

      _sub = stream.listen(
        (chunk) {
          // 迟到的旧轮 chunk：这一轮已经被中断/替换，直接丢弃
          if (gen != _streamGen) return;
          acc.apply(chunk);
          // 每次事件都刷新占位消息的内容
          placeholder.message = acc.snapshot();
          if (chunk is Finish) {
            _lastUsage = acc.usage;
          }
          _notifyThrottled();
          _schedulePersist();
        },
        onError: (Object e, StackTrace st) {
          if (gen != _streamGen) return;
          _lastError = _friendlyError(e);
          placeholder.errorText = _lastError;
          placeholder.streaming = false;
          _phase = ChatPhase.error;
          notifyListeners();
          flush();
          if (!completer.isCompleted) completer.complete();
        },
        onDone: () {
          if (gen != _streamGen) return;
          placeholder.message = acc.snapshot();
          placeholder.streaming = false;
          _lastUsage = acc.usage;
          if (_phase != ChatPhase.error) _phase = ChatPhase.idle;
          notifyListeners();
          flush();
          if (!completer.isCompleted) completer.complete();
        },
        cancelOnError: true,
      );

      await completer.future;
    } catch (e) {
      if (_phase == ChatPhase.streaming) {
        _lastError = _friendlyError(e);
        placeholder.errorText = _lastError;
        placeholder.streaming = false;
        _phase = ChatPhase.error;
        notifyListeners();
      }
    } finally {
      // 只有「我还是当前这一轮」才允许清理共享字段。
      // 否则中断后立刻再发一句时，旧 send() 的 finally 会把
      // 新一轮刚设好的 _sub / _completer 一起清成 null。
      if (gen == _streamGen) {
        // 不该 await：Stream.cancel() 在长连 SSE 上可能永不返回，
        // await 会把整个收尾链连同 UI 状态一起冻住。见 stop() 注释。
        unawaited(_sub?.cancel());
        _sub = null;
        _acc = null;
        _streamingMessage = null;
        if (_phase == ChatPhase.streaming) _phase = ChatPhase.idle;
        _completer = null;
        notifyListeners();
        flush();
      }
      acc.dispose();
    }
  }


  /// 中断当前生成（保留已收到的内容）。
  ///
  /// 【为什么必须把 completer 也完成掉，否则「中断」是假的】
  ///   send() 的流程是：
  ///       _sub = stream.listen(...);
  ///       await completer.future;   // ← 只有 onDone / onError 会完成它
  ///
  ///   stop() 如果只做 _sub.cancel()，那么：
  ///     · 订阅被取消，onDone **不会**再触发
  ///     · completer 永远悬着 → send() 里的 await 永远不返回
  ///     · finally 段（取消订阅、释放 accumulator、置 idle、flush）全部不执行
  ///   表现就是：点了停止，界面看似停了，但 controller 内部一直挂在
  ///   streaming 状态，下一句话发不出去（isBusy 恒真）。
  ///
  ///   修法：把 completer 提到字段层，stop() 里显式 complete 它。
  Future<void> stop() async {
    if (!isBusy) return;

    // ① 先让本轮作废：之后所有迟到的 chunk / onDone / onError 都会被
    //    gen != _streamGen 挡掉，不会再往界面上写内容。
    _streamGen++;

    // ② 【顺序关键】先把 UI 状态置成 idle 并通知，再去做取消。
    //    原来第一句是 `await _sub?.cancel()`：SSE 是长连接，
    //    Stream.cancel() 在某些情况下 Future 永不返回，
    //    await 卡住 → 后面的 _phase/_notifyListeners 全都跑不到
    //    → 按钮点了等于没点。所以取消只能是「发起但不等待」。
    final msg = _streamingMessage;
    final acc = _acc;
    if (msg != null && acc != null) {
      msg.message = acc.snapshot();
      msg.streaming = false;
    }
    final sub = _sub;
    _sub = null;
    _acc = null;
    _streamingMessage = null;
    _phase = ChatPhase.idle;
    notifyListeners();

    // ③ 放掉 send() 里的 await，让它的 finally 正常收尾
    final c = _completer;
    _completer = null;
    if (c != null && !c.isCompleted) c.complete();

    // ④ 真正断开网络：不 await，卡住也不影响界面
    if (sub != null) unawaited(sub.cancel());

    await flush();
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
    sessionTitle = '新对话';
    notifyListeners();
    // 清空也要落盘，否则重启会把已清空的对话又「复活」
    flush();
  }

  /// 从磁盘恢复本会话的消息（重启后调用）。
  ///
  /// 【为什么不在构造函数里做】
  ///   构造函数必须同步返回，而读盘是异步的。放这儿让调用方
  ///   （_RootHostState）自己 await，好控制启动时序。
  Future<void> restore() async {
    final stored = await SessionStore.loadMessages(sessionId);
    if (stored.isEmpty) return;
    _messages
      ..clear()
      ..addAll(stored.map((s) => ChatMessage(
            id: s.id,
            isUser: s.message.role == MessageRole.user,
            message: s.message,
            errorText: s.errorText,
          )));
    notifyListeners();
  }

  /// 拿一条已有消息塞进本控制器（换渠道重建 controller 时保留对话用）。
  ///
  /// 【为什么需要它】
  ///   _applyConfig 会 dispose 旧的 controller 再建新的：如果不搬消息，
  ///   用户只是改了个 API Key，整段对话就消失了 —— 这也是「无法持久化」
  ///   的一种表现。搬过去后再统一 flush 落盘。
  void adoptMessage(ChatMessage m) {
    _messages.add(m);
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
    _persistTimer?.cancel();
    _notifyTimer?.cancel();
    _sub?.cancel();
    _acc?.dispose();
    _client.close();
    super.dispose();
  }
}