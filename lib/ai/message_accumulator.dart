// 流事件累加器：把一串 StreamChunk 实时拼成可渲染的 UIMessage。
//
// 【为什么需要它】
//   解码器吐的是「事件」（id + 增量片段），UI 要的是「消息」（完整文本 + 思考 + 工具）。
//   中间必须有一层按 id 累加的状态机。这就是 Kotlin 侧 StreamChunkHandler 的职责。
//
// 【按 id 分组的原因】
//   同一条消息里可能有多个并行的 tool call（id 不同），
//   也可能出现「思考 A → 正文 B → 思考 C」这种交替。
//   按 id 分组才能正确区分「这是新的一段」还是「同一段在续」。
//
// 【textDelta 拼接是 String 相加】
//   不要改成 List 后 join，因为 UI 每帧都要读当前全文，
//   拼成一次 String 比每帧 join 快。
import 'dart:async';

import 'models.dart';

/// 累加器：喂 StreamChunk，读 UIMessage。
///
/// 用法：
///   final acc = StreamMessageAccumulator();
///   await for (final chunk in stream) {
///     acc.apply(chunk);
///     setState(() {});   // 或者监听 acc 的 changeStream
///   }
class StreamMessageAccumulator {
  StreamMessageAccumulator({this.model});

  /// 模型名（顶栏副标题显示）。
  final String? model;

  /// 正文（按 id 累积）。
  final Map<String, StringBuffer> _texts = <String, StringBuffer>{};

  /// 思考（按 id 累积）。
  final Map<String, StringBuffer> _reasonings = <String, StringBuffer>{};

  /// 每段思考的**首次出现**时刻（createdAt）。
  ///
  /// 【为什么必须记录而不是 snapshot 时 DateTime.now()】
  ///   旧实现 snapshot() 每次都写 createdAt: DateTime.now()：
  ///     · UI 每 16ms 刷新一次 → createdAt 一直在变，永远是「现在」
  ///     · 时长 = finishedAt - createdAt ≈ 0 → 界面恒显示 0.0 秒
  ///     · 正文开始后 finishedAt 被重刷 → 时间还在走
  ///   真实的时间是「第一个思考 delta 到达」那一刻。
  final Map<String, DateTime> _reasoningStarts = <String, DateTime>{};

  /// 每段思考的结束时刻（ReasoningEnd / Finish 时写一次，之后不再动）。
  final Map<String, DateTime> _reasoningEnds = <String, DateTime>{};

  /// 工具（按 id 累积）。
  final Map<String, ToolPart> _tools = <String, ToolPart>{};

  /// 图片（id → base64 数据）。
  final Map<String, StringBuffer> _images = <String, StringBuffer>{};

  /// 部件的出现顺序。决定 UI 渲染次序。
  final List<String> _order = <String>[];

  /// 流中各个 id 的类型（text / reasoning / tool / image）。
  final Map<String, _PartKind> _kinds = <String, _PartKind>{};

  final List<UrlCitation> _annotations = <UrlCitation>[];

  TokenUsage? _usage;
  String? _finishReason;
  bool _done = false;

  /// 每次状态变化时触发（节流由 UI 自己做）。
  final _changeCtrl = StreamController<void>.broadcast();

  Stream<void> get changes => _changeCtrl.stream;

  bool get isDone => _done;
  String? get finishReason => _finishReason;
  TokenUsage? get usage => _usage;

  /// 是否被截断（达到 max_tokens）。
  bool get isTruncated => _finishReason == 'length';

  /// 是否有工具在等执行。
  bool get hasPendingTool => _tools.values.any((t) => !t.isExecuted);

  void _notify() {
    if (!_changeCtrl.isClosed) _changeCtrl.add(null);
  }

  /// 消化一个事件。
  void apply(StreamChunk chunk) {
    switch (chunk) {
      // ---------------- 正文 ----------------
      case TextStart(:final id):
        _kinds[id] = _PartKind.text;
        _texts.putIfAbsent(id, StringBuffer.new);
        _touchOrder(id);
        _notify();

      case TextDelta(:final id, :final text):
        _kinds[id] = _PartKind.text;
        (_texts[id] ??= StringBuffer()).write(text);
        _touchOrder(id);
        _notify();

      case TextEnd():
        // 结束只是标记，内容已在 buffer 里
        _notify();

      // ---------------- 思考 ----------------
      case ReasoningStart(:final id):
        _kinds[id] = _PartKind.reasoning;
        _reasonings.putIfAbsent(id, StringBuffer.new);
        // 思考开始时刻：只记第一次，之后不再覆盖
        _reasoningStarts.putIfAbsent(id, DateTime.now);
        _touchOrder(id);
        _notify();

      case ReasoningDelta(:final id, :final text):
        _kinds[id] = _PartKind.reasoning;
        (_reasonings[id] ??= StringBuffer()).write(text);
        // 有些 provider 不发 ReasoningStart，只在第一个 delta 出现。
        // 这里兜底记一次开始时间（putIfAbsent 保证不覆盖）。
        _reasoningStarts.putIfAbsent(id, DateTime.now);
        _touchOrder(id);
        _notify();

      case ReasoningEnd(:final id):
        // 思考结束时刻：写一次后固定。旧实现什么都不做，
        // snapshot 里 finishedAt 跟着 _done 走，导致正文期间
        // 思考时长一直在涨 —— 主人反馈的「正文开始了还在计时」。
        _reasoningEnds.putIfAbsent(id, DateTime.now);
        _notify();

      // ---------------- 工具 ----------------
      case ToolCallStart(:final id, :final toolName):
        _kinds[id] = _PartKind.tool;
        _tools[id] = ToolPart(
          toolCallId: id,
          toolName: toolName,
          startedAt: DateTime.now(),
        );
        _touchOrder(id);
        _notify();

      case ToolCallDelta(:final id, :final toolNameDelta, :final inputDelta):
        _kinds[id] = _PartKind.tool;
        final existing = _tools[id] ??
            ToolPart(toolCallId: id, toolName: '', startedAt: DateTime.now());
        _tools[id] = ToolPart(
          toolCallId: id,
          toolName: '${existing.toolName}$toolNameDelta',
          input: '${existing.input}$inputDelta',
          output: existing.output,
          approvalState: existing.approvalState,
          startedAt: existing.startedAt,
          finishedAt: existing.finishedAt,
        );
        _touchOrder(id);
        _notify();

      case ToolCallEnd(:final id):
        // 【2026-12-10 修「假打勾」】ToolCallEnd 只是模型把调用参数吐完，
        // 不代表工具真的执行完了（本地命令常常还在跑）。这里**不置 finishedAt**，
        // 保留 running 态；真正的完成由 ToolCallOutput / completeTool /
        // AgentToolEndEvent 回填 finishedAt 时才打勾。
        // 只在这里补一次 startedAt 兜底（有些 provider 不发 ToolCallStart）。
        final t = _tools[id];
        if (t != null && t.finishedAt == null && t.startedAt == null) {
          _tools[id] = ToolPart(
            toolCallId: t.toolCallId,
            toolName: t.toolName,
            input: t.input,
            output: t.output,
            approvalState: t.approvalState,
            startedAt: DateTime.now(),
            finishedAt: null, // 等真实结果
          );
        }
        _notify();

      case ToolCallOutput(:final id, :final output):
        final t = _tools[id];
        if (t != null) {
          _tools[id] = ToolPart(
            toolCallId: t.toolCallId,
            toolName: t.toolName,
            input: t.input,
            output: [...t.output, TextPart(output)],
            approvalState: t.approvalState,
            startedAt: t.startedAt,
            finishedAt: DateTime.now(),
          );
        }
        _notify();

      // ---------------- 图片 ----------------
      case ImageStart(:final id):
        _kinds[id] = _PartKind.image;
        _images.putIfAbsent(id, StringBuffer.new);
        _touchOrder(id);
        _notify();

      case ImageDelta(:final id, :final data):
        _kinds[id] = _PartKind.image;
        (_images[id] ??= StringBuffer()).write(data);
        _touchOrder(id);
        _notify();

      case ImageEnd():
        _notify();

      // ---------------- 其它 ----------------
      case AnnotationsChunk(:final annotations):
        _annotations.addAll(annotations);
        _notify();

      case UsageChunk(:final usage):
        _usage = usage;
        _notify();

      case Finish(:final finishReason):
        _finishReason = finishReason;
        _done = true;
        // 把所有未结束的思考标记为完成（只补漏，已记的不覆盖）
        for (final id in _reasonings.keys) {
          _reasoningEnds[id] ??= DateTime.now();
        }
        _notify();
    }
  }

  void _touchOrder(String id) {
    if (!_order.contains(id)) _order.add(id);
  }

  /// 工具执行结果回填（本地跑完工具后调）。
  void completeTool(String toolCallId, List<UIMessagePart> output) {
    final t = _tools[toolCallId];
    if (t == null) return;
    _tools[toolCallId] = ToolPart(
      toolCallId: t.toolCallId,
      toolName: t.toolName,
      input: t.input,
      output: output,
      approvalState: t.approvalState,
      startedAt: t.startedAt,
      finishedAt: DateTime.now(),
    );
    _notify();
  }

  /// 当前快照。UI 每次 build 调它拿最新内容。
  UIMessage snapshot() {
    final parts = <UIMessagePart>[];
    for (final id in _order) {
      final kind = _kinds[id];
      // kind 为 null 说明这个 id 只在 _order 里出现过但没有类型记录，
      // 直接跳过（理论上不会发生，防御性判断）。
      if (kind == null) continue;
      switch (kind) {
        case _PartKind.text:
          final buf = _texts[id];
          if (buf != null && buf.isNotEmpty) parts.add(TextPart(buf.toString()));
          break;
        case _PartKind.reasoning:
          final buf = _reasonings[id];
          if (buf != null && buf.isNotEmpty) {
            parts.add(ReasoningPart(
              buf.toString(),
              // 【真实时间】第一次 delta 到达的时刻，不再每次 snapshot 刷新
              createdAt: _reasoningStarts[id],
              // 结束时刻来自 ReasoningEnd / Finish，写一次后固定。
              // 没有结束事件且流未完成 → null（UI 显示呼吸点）。
              finishedAt: _reasoningEnds[id],
            ));
          }
          break;
        case _PartKind.tool:
          final t = _tools[id];
          if (t != null) parts.add(t);
          break;
        case _PartKind.image:
          final buf = _images[id];
          if (buf != null && buf.isNotEmpty) {
            parts.add(ImagePart('data:image/png;base64,${buf.toString()}'));
          }
          break;
      }
    }
    return UIMessage(
      role: MessageRole.assistant,
      parts: parts,
      annotations: _annotations,
      usage: _usage,
      model: model,
    );
  }

  /// 清空累积状态（Agent 多轮循环的轮次边界用）。
  ///
  /// 【为什么 Controller 不能直接 new 一个 acc】
  ///   _acc 字段被 stop()/finally 引用，换实例会丢正在进行的
  ///   引用一致性。clear() 保留实例、只重置内容。
  void clear() {
    _texts.clear();
    _reasonings.clear();
    _reasoningStarts.clear();
    _reasoningEnds.clear();
    _tools.clear();
    _images.clear();
    _order.clear();
    _kinds.clear();
    _annotations.clear();
    _usage = null;
    _finishReason = null;
    _done = false;
    _notify();
  }

  void dispose() {
    _changeCtrl.close();
  }
}

enum _PartKind { text, reasoning, tool, image }

// ============================================================
// Dart 3 模式匹配的辅助：sealed class 的 switch
// ============================================================
// 上面用的 `case TextStart(:final id):` 是 Dart 3 的 object pattern，
// 依赖 sealed class 的穷尽性检查。因为 StreamChunk 是 sealed，
// 编译器会要求覆盖所有子类型；新增类型时必须回来补 case。

/// 把一批 chunk 一次性喂进去（用于非交互场景 / 测试）。
UIMessage accumulateAll(Iterable<StreamChunk> chunks, {String? model}) {
  final acc = StreamMessageAccumulator(model: model);
  for (final c in chunks) {
    acc.apply(c);
  }
  final out = acc.snapshot();
  acc.dispose();
  return out;
}