// Anthropic Claude Messages 流解码器。
// 照抄参考源码 rikkahub-3.2.0/ai/.../providers/claude/ClaudeStreamDecoder.kt
//
// 【与 OpenAI 的核心差异】
//   OpenAI：扁平的 delta，一个 content 字段混着文本和思考
//   Claude：**按 content_block 分块**，每块有独立 index 和类型
//
//   SSE 事件序列：
//     message_start            → 拿 id / model / usage
//     content_block_start      → 新块开始，kind = text | thinking | tool_use
//     content_block_delta      → 该块的增量
//     content_block_stop       → 该块结束
//     message_delta            → stop_reason + usage
//     message_stop             → 整条消息结束
//
// 【signature 累加】
//   Claude 的 thinking 签名会分成多个 signature_delta 到达，
//   必须拼接到该块**已收到的签名**后面，不能覆盖。
//   这是参考源码里专门处理的一个坑（Kotlin 第 125-133 行）。
//
// 【tool_use 参数】
//   参数 JSON 走 input_json_delta 的 partial_json，一段段拼。
import 'dart:convert';

import '../models.dart';
import '../stream_decoder.dart';

class ClaudeStreamDecoder implements StreamChunkDecoder {
  final _blocks = <int, _ClaudeStreamBlock>{};
  String? _responseId;
  String? _responseModel;
  String? _finishReason;
  bool _finished = false;

  @override
  DecodeResult accept(SseEvent event) {
    if (_finished) return const DecodeResult(completed: true);
    if (event.data == '[DONE]') {
      return DecodeResult(chunks: _finish(), completed: true);
    }

    Object? decoded;
    try {
      decoded = jsonDecode(event.data);
    } catch (e) {
      throw AiProtocolException('Claude 事件 JSON 解析失败：$e', raw: event.data);
    }
    final data = asMap(decoded);
    if (data == null) {
      throw AiProtocolException('Claude 事件不是对象', raw: event.data);
    }

    // 错误事件
    if (event.event == 'error') {
      throw parseErrorDetail(data.containsKey('error') ? data : data);
    }

    // 抓 id / model
    final message = asMap(data['message']);
    if (message != null) {
      _responseId = asString(message['id']) ?? _responseId;
      _responseModel = asString(message['model']) ?? _responseModel;
    }
    final stopReason = asString(dig(data, ['delta', 'stop_reason']));
    if (stopReason != null) _finishReason = stopReason;

    final chunks = <StreamChunk>[];

    // usage 可能在顶层或 message 里
    final usage = _parseUsage(data);
    if (usage != null) chunks.add(UsageChunk(usage));

    final index = asInt(data['index']);
    final contentBlock = asMap(data['content_block']);

    // ---- content_block_start ----
    if (event.event == 'content_block_start' &&
        index != null &&
        contentBlock != null) {
      final kind = asString(contentBlock['type']) ?? '';
      final blockId = asString(contentBlock['id']) ??
          asString(contentBlock['tool_use_id']) ??
          '${_responseId ?? event.id ?? 'response'}:block-$index';

      _blocks[index] = _ClaudeStreamBlock(kind: kind, id: blockId);

      switch (kind) {
        case 'text':
          chunks.add(TextStart(blockId));
          break;
        case 'thinking':
        case 'redacted_thinking':
          chunks.add(ReasoningStart(blockId));
          break;
        case 'tool_use':
          chunks.add(ToolCallStart(
            blockId,
            toolName: asString(contentBlock['name']) ?? '',
          ));
          // 有些实现会在 start 里直接给完整 input
          final input = asMap(contentBlock['input']);
          if (input != null && input.isNotEmpty) {
            chunks.add(ToolCallDelta(
              blockId,
              inputDelta: jsonEncode(input),
            ));
          }
          break;
        default:
          break;
      }
    }

    // ---- content_block_delta ----
    if (event.event == 'content_block_delta' && index != null) {
      final block = _blocks[index];
      if (block == null) {
        // 参考源码这里直接 error()。我们抛异常，让上层显示明确错误。
        throw AiProtocolException('未知的 Claude content block index: $index');
      }
      final delta = asMap(data['delta']) ?? const <String, dynamic>{};
      final deltaType = asString(delta['type']);

      switch (deltaType) {
        case 'text_delta':
          chunks.add(TextDelta(
            block.id,
            asString(delta['text']) ?? '',
          ));
          break;
        case 'thinking_delta':
          chunks.add(ReasoningDelta(
            block.id,
            asString(delta['thinking']) ?? '',
          ));
          break;
        case 'signature_delta':
          // ⚠ 签名要拼接到已收到的后面，不能覆盖
          final incoming = asString(delta['signature']) ?? '';
          block.signature = '${block.signature}$incoming';
          // 只发一个空 ReasoningDelta 表示「签名更新了」
          chunks.add(ReasoningDelta(block.id, ''));
          break;
        case 'input_json_delta':
          chunks.add(ToolCallDelta(
            block.id,
            inputDelta: asString(delta['partial_json']) ?? '',
          ));
          break;
        default:
          break;
      }
    }

    // ---- content_block_stop ----
    if (event.event == 'content_block_stop' && index != null) {
      final block = _blocks.remove(index);
      if (block != null) {
        final end = _endBlock(block);
        if (end != null) chunks.add(end);
      }
    }

    // ---- message_stop ----
    if (event.event == 'message_stop') {
      return DecodeResult(chunks: [...chunks, ..._finish()], completed: true);
    }

    return DecodeResult(chunks: chunks);
  }

  @override
  List<StreamChunk> onClosed() => _finish();

  List<StreamChunk> _finish() {
    if (_finished) return const [];
    _finished = true;
    final out = <StreamChunk>[];
    // 把没收到 stop 的块强制收尾
    for (final block in _blocks.values) {
      final end = _endBlock(block);
      if (end != null) out.add(end);
    }
    _blocks.clear();
    out.add(Finish(
      finishReason: _finishReason,
      responseId: _responseId,
      model: _responseModel,
    ));
    return out;
  }

  StreamChunk? _endBlock(_ClaudeStreamBlock block) {
    switch (block.kind) {
      case 'text':
        return TextEnd(block.id);
      case 'thinking':
      case 'redacted_thinking':
        return ReasoningEnd(block.id);
      case 'tool_use':
        return ToolCallEnd(block.id);
      default:
        return null;
    }
  }

  /// Claude 的 usage 有三个口径：
  ///   input_tokens               基础输入
  ///   cache_read_input_tokens    命中缓存
  ///   cache_creation_input_tokens 写入缓存
  /// prompt_tokens = 三者之和（参考源码就是加起来的）。
  TokenUsage? _parseUsage(Map<String, dynamic> body) {
    final usageJson = asMap(body['usage']) ?? asMap(dig(body, ['message', 'usage']));
    if (usageJson == null) return null;

    final inputTokens = asInt(usageJson['input_tokens']) ?? 0;
    final cacheRead = asInt(usageJson['cache_read_input_tokens']) ?? 0;
    final cacheCreate = asInt(usageJson['cache_creation_input_tokens']) ?? 0;
    final outputTokens = asInt(usageJson['output_tokens']) ?? 0;
    final promptTokens = inputTokens + cacheRead + cacheCreate;

    return TokenUsage(
      promptTokens: promptTokens,
      completionTokens: outputTokens,
      totalTokens: promptTokens + outputTokens,
      cachedTokens: cacheRead,
    );
  }
}

/// Claude 的一个内容块状态。
class _ClaudeStreamBlock {
  _ClaudeStreamBlock({required this.kind, required this.id});

  final String kind;
  final String id;

  /// thinking 块的签名（会分段累加）。
  String signature = '';
}