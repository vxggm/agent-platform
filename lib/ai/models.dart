// AI 协议数据模型。平移自 me/rerere/ai/ui/ 与 me/rerere/ai/core/。
//
// 【为什么分成 StreamChunk 和 UIMessagePart 两层】
//   StreamChunk   = 「线上协议」的统一事件，各 provider 都往它转。
//   UIMessagePart = 「已落到会话里的」消息部件，可持久化。
//   解码器把 SSE 原始 JSON → StreamChunk；上层再按 id 累积成 UIMessagePart。
//   这样换 provider 时上层完全不用改。
//
// 【与 Kotlin 的对应】
//   StreamChunk   ↔ StreamChunk.kt          （13 种事件，全搬）
//   UIMessagePart ↔ UIMessagePart.kt        （12 种部件，全搬）
//   MessageRole   ↔ core/MessageRole.kt
//   TokenUsage    ↔ core/Usage.kt
import 'dart:convert';

/// 消息角色。
enum MessageRole {
  user('user'),
  assistant('assistant'),
  system('system'),
  tool('tool');

  const MessageRole(this.value);
  final String value;

  static MessageRole fromValue(String? v) {
    return MessageRole.values.firstWhere(
      (e) => e.value == v,
      orElse: () => MessageRole.assistant,
    );
  }
}

/// Token 用量。对应 Kotlin TokenUsage。
class TokenUsage {
  const TokenUsage({
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.totalTokens = 0,
    this.cachedTokens = 0,
  });

  final int promptTokens;
  final int completionTokens;
  final int totalTokens;
  final int cachedTokens;

  /// 缓存命中率（0~1），无数据时返回 0。
  double get cacheHitRate {
    if (promptTokens <= 0) return 0;
    return (cachedTokens / promptTokens).clamp(0.0, 1.0);
  }

  @override
  String toString() =>
      'in=$promptTokens out=$completionTokens total=$totalTokens cached=$cachedTokens';
}

// ============================================================
// StreamChunk：provider 无关的流式事件
// ============================================================

/// 流式事件基类。对应 Kotlin 的 sealed class StreamChunk。
sealed class StreamChunk {
  const StreamChunk();
}

/// 文本开始。
class TextStart extends StreamChunk {
  const TextStart(this.id, {this.metadata});
  final String id;
  final Map<String, dynamic>? metadata;
}

/// 文本增量（一段一段来）。
class TextDelta extends StreamChunk {
  const TextDelta(this.id, this.text, {this.metadata});
  final String id;
  final String text;
  final Map<String, dynamic>? metadata;
}

/// 文本结束。
class TextEnd extends StreamChunk {
  const TextEnd(this.id);
  final String id;
}

/// 思考开始。
class ReasoningStart extends StreamChunk {
  const ReasoningStart(this.id, {this.metadata, this.reasoningType = 'reasoning_text'});
  final String id;
  final Map<String, dynamic>? metadata;
  final String reasoningType;
}

/// 思考增量。
class ReasoningDelta extends StreamChunk {
  const ReasoningDelta(this.id, this.text, {this.metadata, this.reasoningType = 'reasoning_text'});
  final String id;
  final String text;
  final Map<String, dynamic>? metadata;
  final String reasoningType;
}

/// 思考结束。
class ReasoningEnd extends StreamChunk {
  const ReasoningEnd(this.id, {this.metadata});
  final String id;
  final Map<String, dynamic>? metadata;
}

/// 工具调用开始。
class ToolCallStart extends StreamChunk {
  const ToolCallStart(this.id, {this.toolName = '', this.metadata});
  final String id;
  final String toolName;
  final Map<String, dynamic>? metadata;
}

/// 工具调用增量（参数 JSON 是一段段拼的）。
class ToolCallDelta extends StreamChunk {
  const ToolCallDelta(
    this.id, {
    this.toolNameDelta = '',
    this.inputDelta = '',
    this.metadata,
  });
  final String id;
  final String toolNameDelta;
  final String inputDelta;
  final Map<String, dynamic>? metadata;
}

/// 工具调用结束。
class ToolCallEnd extends StreamChunk {
  const ToolCallEnd(this.id);
  final String id;
}

/// 服务端已执行的工具结果（客户端不得重跑）。
class ToolCallOutput extends StreamChunk {
  const ToolCallOutput(this.id, this.output);
  final String id;
  final String output;
}

/// 图片开始。
class ImageStart extends StreamChunk {
  const ImageStart(this.id, {this.mimeType = 'image/png', this.metadata});
  final String id;
  final String mimeType;
  final Map<String, dynamic>? metadata;
}

/// 图片增量（base64 片段）。
class ImageDelta extends StreamChunk {
  const ImageDelta(this.id, this.data, {this.metadata});
  final String id;
  final String data;
  final Map<String, dynamic>? metadata;
}

/// 图片结束。
class ImageEnd extends StreamChunk {
  const ImageEnd(this.id);
  final String id;
}

/// 引用标注（搜索来源等）。
class AnnotationsChunk extends StreamChunk {
  const AnnotationsChunk(this.annotations);
  final List<UrlCitation> annotations;
}

/// 用量统计。
class UsageChunk extends StreamChunk {
  const UsageChunk(this.usage);
  final TokenUsage usage;
}

/// 流结束。
class Finish extends StreamChunk {
  const Finish({this.finishReason, this.responseId, this.model});
  final String? finishReason;
  final String? responseId;
  final String? model;

  /// OpenAI 的 finish_reason 常见值：
  ///   stop          正常结束
  ///   length        达到 max_tokens 被截断
  ///   tool_calls    模型要调工具
  ///   content_filter 被内容策略拦截
  bool get isTruncated => finishReason == 'length';
  bool get wantsToolCall => finishReason == 'tool_calls';
}

/// 搜索引用。
class UrlCitation {
  const UrlCitation({required this.title, required this.url});
  final String title;
  final String url;
}

// ============================================================
// UIMessagePart：落到会话里的消息部件
// ============================================================

/// 消息编码异常时抛这个，方便上层提示用户。
class AiProtocolException implements Exception {
  AiProtocolException(this.message, {this.raw});
  final String message;
  final String? raw;

  @override
  String toString() => 'AiProtocolException: $message';
}

/// 工具审批状态。
enum ToolApprovalState {
  auto('auto'),
  pending('pending'),
  approved('approved'),
  denied('denied'),
  answered('answered');

  const ToolApprovalState(this.value);
  final String value;

  /// 是否可以在恢复生成时立刻执行该工具。
  bool get canResumeExecution =>
      this == ToolApprovalState.approved ||
      this == ToolApprovalState.denied ||
      this == ToolApprovalState.answered;
}

/// 消息部件种类（对应 Operit2 preview.49 的 MessagePart.kind）。
///
/// 分组器靠 kind 判断「连续的 tool/reasoning 属于同一轮活动」，
/// 不再靠字符串匹配或 output 是否为空来猜。
enum PartKind { text, reasoning, tool, image, document }

/// 工具执行状态（派生态，无需持久化）。
enum ToolStatus { running, completed }

/// 消息部件基类。对应 Kotlin sealed class UIMessagePart。
sealed class UIMessagePart {
  const UIMessagePart();

  /// 部件种类。每个子类静态返回，分组器据此判断分组边界。
  PartKind get kind;
}

/// 纯文本。
class TextPart extends UIMessagePart {
  const TextPart(this.text);
  final String text;
  @override
  PartKind get kind => PartKind.text;
}

/// 思考过程。
class ReasoningPart extends UIMessagePart {
  const ReasoningPart(
    this.reasoning, {
    this.createdAt,
    this.finishedAt,
    this.reasoningType = 'reasoning_text',
  });

  final String reasoning;
  final DateTime? createdAt;
  final DateTime? finishedAt;
  final String reasoningType;

  /// 是否还在流式输出中（没有结束时间）。
  bool get isStreaming => finishedAt == null;

  @override
  PartKind get kind => PartKind.reasoning;

  ReasoningPart finish() => ReasoningPart(
        reasoning,
        createdAt: createdAt,
        finishedAt: DateTime.now(),
        reasoningType: reasoningType,
      );
}

/// 工具调用。
class ToolPart extends UIMessagePart {
  const ToolPart({
    required this.toolCallId,
    required this.toolName,
    this.input = '',
    this.output = const [],
    this.approvalState = ToolApprovalState.auto,
    this.startedAt,
    this.finishedAt,
  });

  final String toolCallId;
  final String toolName;

  /// 参数 JSON 字符串（流式时会一段段拼）。
  final String input;

  /// 执行结果部件列表。
  final List<UIMessagePart> output;
  final ToolApprovalState approvalState;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  @override
  PartKind get kind => PartKind.tool;

  /// 执行状态（派生态：没有结束时间就是运行中）。
  ///
  /// 【对应 49 版】ThinkToolsXmlNodeGrouper 的 isExecutionActive 判定：
  /// 分组靠这个区分「执行中自动展开 + 秒表」和「完成自动折叠」。
  ToolStatus get status =>
      finishedAt == null ? ToolStatus.running : ToolStatus.completed;

  /// 是否在流式执行中（status 的布尔别名，UI 层用得更多）。
  bool get isRunning => status == ToolStatus.running;

  /// 是否已经执行完（有输出）。
  bool get isExecuted => output.isNotEmpty;

  /// 是否在等用户审批。
  bool get isPending =>
      !isExecuted && approvalState == ToolApprovalState.pending;

  /// 参数解析成 Map（失败返回空 Map，绝不抛）。
  Map<String, dynamic> inputAsMap() {
    if (input.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(input);
      if (decoded is Map<String, dynamic>) return decoded;
      return const {};
    } catch (_) {
      return const {};
    }
  }

  /// 合并同一工具的增量（toolName / input 都是字符串拼接）。
  ToolPart merge(ToolPart other) => ToolPart(
        toolCallId: toolCallId,
        toolName: '$toolName${other.toolName}',
        input: '$input${other.input}',
        output: [...output, ...other.output],
        approvalState: approvalState,
        startedAt: startedAt,
        finishedAt: finishedAt,
      );
}

/// 图片。
class ImagePart extends UIMessagePart {
  const ImagePart(this.url);
  final String url;
  @override
  PartKind get kind => PartKind.image;
}

/// 文档附件。
class DocumentPart extends UIMessagePart {
  const DocumentPart({
    required this.url,
    required this.fileName,
    this.mime = 'text/*',
  });
  final String url;
  final String fileName;
  final String mime;
  @override
  PartKind get kind => PartKind.document;
}

/// 一条完整的消息。
class UIMessage {
  UIMessage({
    required this.role,
    required this.parts,
    this.annotations = const [],
    this.usage,
    this.model,
    this.createdAt,
    this.waitDurationMs = 0,
    this.outputDurationMs = 0,
  });

  final MessageRole role;
  final List<UIMessagePart> parts;
  final List<UrlCitation> annotations;
  final TokenUsage? usage;
  final String? model;
  final DateTime? createdAt;

  /// 首 token 等待耗时（消息级，对应 49 版 waitDurationMs）。
  final int waitDurationMs;

  /// 生成输出耗时（消息级，对应 49 版 outputDurationMs）。
  final int outputDurationMs;

  /// 把所有 TextPart 拼成纯文本（UI 气泡正文用）。
  String get textContent => parts
      .whereType<TextPart>()
      .map((p) => p.text)
      .join();

  /// 所有思考内容拼接。
  String get reasoningContent => parts
      .whereType<ReasoningPart>()
      .map((p) => p.reasoning)
      .join();

  /// 是否还有未完成的思考段。
  bool get hasStreamingReasoning =>
      parts.whereType<ReasoningPart>().any((p) => p.isStreaming);

  /// 思考总耗时（毫秒）。
  ///
  /// 【为什么必须从数据层算，不能靠 UI 的 State 计时】
  ///   旧实现里 `_ReasoningBlock` 在 initState/didUpdateWidget 里
  ///   `_startAt = DateTime.now()`：切会话时 Widget 被复用、
  ///   流式已结束（streaming=false），initState 只跑一次且
  ///   不会走「新一轮思考」分支 → _startAt 永远是「现在」
  ///   → _endAt - _startAt ≈ 0 → 界面永远显示「深度思考 0.0 秒」。
  ///
  ///   数据的真实时间一直存在 ReasoningPart.createdAt / finishedAt 里
  ///   （message_accumulator 写入），只是 UI 没读它。这里读它。
  ///
  /// 多段思考（工具调用之间可能有多段）累加，与原版秒数含义一致。
  int get reasoningElapsedMs {
    var total = 0;
    for (final p in parts.whereType<ReasoningPart>()) {
      final start = p.createdAt;
      if (start == null) continue;
      final end = p.finishedAt ?? DateTime.now();
      final ms = end.difference(start).inMilliseconds;
      if (ms > 0) total += ms;
    }
    return total;
  }

  /// 第一段思考的开始时间（流式中用于实时递增）。
  DateTime? get reasoningStartedAt {
    for (final p in parts.whereType<ReasoningPart>()) {
      if (p.createdAt != null) return p.createdAt;
    }
    return null;
  }

  /// 是否为空消息（没有任何实质内容）。
  bool get isEmpty =>
      parts.isEmpty ||
      parts.every((p) =>
          (p is TextPart && p.text.trim().isEmpty) ||
          (p is ReasoningPart && p.reasoning.trim().isEmpty));

  bool get isUser => role == MessageRole.user;
  bool get isAssistant => role == MessageRole.assistant;
}