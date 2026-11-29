// OpenAI Chat Completions 流解码器。
// 照抄参考源码 rikkahub-3.2.0/ai/.../providers/openai/ChatCompletionsStreamDecoder.kt
//
// 【协议要点】
//   · 每行 `data: {...}`，最后一行 `data: [DONE]`
//   · 文本在 choices[0].delta.content
//   · 思考在 delta.reasoning_content / delta.reasoning（不同中转商叫法不同）
//   · 工具在 choices[0].delta.tool_calls[]，按 index 合并，
//     function.arguments 是一段段拼的 JSON 字符串
//   · usage 在最后一个 chunk 里（部分中转不发）
//
// 【三种部件互斥切换】
//   收到文本时必须先关掉 reasoning / image / tools；
//   收到 reasoning 时必须先关掉 text / image / tools。
//   不关就会导致 UI 上「思考和正文同时往一个气泡里塞」。
//   这个顺序是照抄 Kotlin 的 append 逻辑，不要改。
import 'dart:convert';

import '../models.dart';
import '../stream_decoder.dart';

class ChatCompletionsStreamDecoder implements StreamChunkDecoder {
  final _state = _ChatCompletionsStreamState();
  final _toolIdsByIndex = <int, String>{};
  final _reasoningDetailsByIndex = <int, Map<String, dynamic>>{};

  String? _responseId;
  String? _responseModel;
  String? _finishReason;
  bool _finished = false;

  /// 思考详情的增量字段（OpenRouter 协议用）。
  static const _reasoningDeltaFields = {'text', 'summary', 'data', 'signature'};

  @override
  DecodeResult accept(SseEvent event) {
    if (_finished) return const DecodeResult(completed: true);
    if (event.data == '[DONE]') {
      return DecodeResult(chunks: _finish(), completed: true);
    }

    final chunks = <StreamChunk>[];

    // 一个 SSE 事件里可能有多行 data（标准允许），逐行解析
    final lines = event.data
        .trim()
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .toList();

    for (final line in lines) {
      Object? decoded;
      try {
        decoded = jsonDecode(line);
      } catch (_) {
        // 部分中转会夹 `data: null` 之类的非对象行，跳过
        continue;
      }
      final payload = asMap(decoded);
      if (payload == null) continue;

      // 错误优先
      if (payload.containsKey('error') && payload['error'] != null) {
        throw parseErrorDetail(payload);
      }

      _responseId = asString(payload['id']) ?? _responseId;
      _responseModel = asString(payload['model']) ?? _responseModel;

      final choices = asList(payload['choices']);
      final choice = choices != null && choices.isNotEmpty
          ? asMap(choices.first)
          : null;

      if (choice != null) {
        final message = asMap(choice['delta']) ?? asMap(choice['message']);
        if (message != null) {
          // 先处理非工具部分（文本 / 思考 / 图片）
          final withoutTools = Map<String, dynamic>.from(message)
            ..remove('tool_calls');
          chunks.addAll(
            _state.append(_parseMessage(withoutTools), _responseId),
          );

          // 再处理工具调用
          final toolCalls = asList(message['tool_calls']);
          if (toolCalls != null) {
            for (var i = 0; i < toolCalls.length; i++) {
              final tc = asMap(toolCalls[i]);
              if (tc == null) continue;
              final index = asInt(tc['index']) ?? i;
              final idFromWire = asString(tc['id']);
              if (idFromWire != null) _toolIdsByIndex[index] = idFromWire;
              final toolId = _toolIdsByIndex.putIfAbsent(
                index,
                () => '${_responseId ?? 'response'}:tool-$index',
              );
              final fn = asMap(tc['function']);
              chunks.addAll(
                _state.append(
                  UIMessage(
                    role: MessageRole.assistant,
                    parts: [
                      ToolPart(
                        toolCallId: toolId,
                        toolName: asString(fn?['name']) ?? '',
                        input: asString(fn?['arguments']) ?? '',
                      ),
                    ],
                  ),
                  _responseId,
                ),
              );
            }
          }
        }

        final fr = asString(choice['finish_reason']);
        if (fr != null) _finishReason = fr;
      }

      final usage = _parseUsage(asMap(payload['usage']));
      if (usage != null) chunks.add(UsageChunk(usage));
    }

    return DecodeResult(chunks: chunks);
  }

  @override
  List<StreamChunk> onClosed() => _finish();

  List<StreamChunk> _finish() {
    if (_finished) return const [];
    _finished = true;
    return _state.finish(_finishReason, _responseId, _responseModel);
  }

  /// 解析一条增量消息（文本 / 思考 / 图片）。
  UIMessage _parseMessage(Map<String, dynamic> payload) {
    final role = MessageRole.fromValue(asString(payload['role']));
    final parsed = _parseContent(payload['content']);
    final reasoning = asString(payload['reasoning_content']) ??
        asString(payload['reasoning']) ??
        parsed.reasoning;
    final reasoningMeta =
        _accumulateReasoningDetails(asList(payload['reasoning_details']));
    final images = asList(payload['images']) ?? const [];

    final parts = <UIMessagePart>[];
    if ((reasoning != null && reasoning.isNotEmpty) || reasoningMeta != null) {
      parts.add(ReasoningPart(
        reasoning ?? '',
        createdAt: DateTime.now(),
        finishedAt: null,
      ));
    }
    if (parsed.text.isNotEmpty) parts.add(TextPart(parsed.text));
    for (final img in images) {
      final obj = asMap(img);
      if (obj == null) continue;
      if (asString(obj['type']) != 'image_url') continue;
      final url = asString(dig(obj, ['image_url', 'url']));
      if (url == null) continue;
      // 只支持 data uri
      if (!url.startsWith('data:image')) continue;
      parts.add(ImagePart(url.substringAfter('data:image/png;base64,')));
    }

    return UIMessage(
      role: role,
      parts: parts,
      annotations: _parseAnnotations(asList(payload['annotations']) ?? const []),
    );
  }

  /// content 可能是字符串，也可能是 [{type:'text',text:'...'}] 数组。
  ({String text, String? reasoning}) _parseContent(Object? content) {
    if (content == null) return (text: '', reasoning: null);
    if (content is String) return (text: content, reasoning: null);

    final list = asList(content);
    if (list == null) return (text: '', reasoning: null);

    final textBuf = StringBuffer();
    final reasoningBuf = StringBuffer();
    for (final item in list) {
      final obj = asMap(item);
      if (obj == null) continue;
      final type = asString(obj['type']);
      if (type == 'text') {
        textBuf.write(asString(obj['text']) ?? '');
      } else if (type == 'reasoning' || type == 'thinking') {
        reasoningBuf.write(asString(obj['text']) ?? '');
      }
    }
    return (
      text: textBuf.toString(),
      reasoning: reasoningBuf.isEmpty ? null : reasoningBuf.toString(),
    );
  }

  /// 累积 reasoning_details（OpenRouter 格式）。
  Map<String, dynamic>? _accumulateReasoningDetails(List<dynamic>? details) {
    if (details == null) return null;
    for (var i = 0; i < details.length; i++) {
      final incoming = asMap(details[i]);
      if (incoming == null) continue;
      final index = asInt(incoming['index']) ?? i;
      _reasoningDetailsByIndex[index] = _mergeReasoningDetail(
        _reasoningDetailsByIndex[index],
        incoming,
      );
    }
    if (_reasoningDetailsByIndex.isEmpty) return null;
    return {
      'reasoning_details': _reasoningDetailsByIndex.entries
          .toList()
          ..sort((a, b) => a.key.compareTo(b.key)),
    };
  }

  Map<String, dynamic> _mergeReasoningDetail(
    Map<String, dynamic>? existing,
    Map<String, dynamic> incoming,
  ) {
    final merged = <String, dynamic>{...?existing};
    incoming.forEach((key, value) {
      final delta = asString(value);
      if (existing != null &&
          _reasoningDeltaFields.contains(key) &&
          delta != null) {
        final previous = asString(existing[key]) ?? '';
        merged[key] = '$previous$delta';
      } else {
        merged[key] = value;
      }
    });
    return merged;
  }

  List<UrlCitation> _parseAnnotations(List<dynamic> array) {
    final out = <UrlCitation>[];
    for (final item in array) {
      final obj = asMap(item);
      if (obj == null) continue;
      final type = asString(obj['type']);
      if (type == 'url_citation') {
        final c = asMap(obj['url_citation']);
        out.add(UrlCitation(
          title: asString(c?['title']) ?? '',
          url: asString(c?['url']) ?? '',
        ));
      }
    }
    return out;
  }

  TokenUsage? _parseUsage(Map<String, dynamic>? usage) {
    if (usage == null) return null;
    final details = asMap(usage['prompt_tokens_details']);
    return TokenUsage(
      promptTokens: asInt(usage['prompt_tokens']) ?? 0,
      completionTokens: asInt(usage['completion_tokens']) ?? 0,
      totalTokens: asInt(usage['total_tokens']) ?? 0,
      cachedTokens: asInt(details?['cached_tokens']) ??
          asInt(usage['cached_tokens']) ??
          asInt(usage['prompt_cache_hit_tokens']) ??
          0,
    );
  }
}

/// 流状态机：负责在 text / reasoning / image / tool 之间切换并分配 id。
class _ChatCompletionsStreamState {
  int _sequence = 0;
  String? _textId;
  String? _reasoningId;
  String? _imageId;
  final _openToolIds = <String>{};
  String? _lastToolId;

  List<StreamChunk> append(UIMessage message, String? sourceId) {
    final out = <StreamChunk>[];

    for (final part in message.parts) {
      if (part is TextPart) {
        if (part.text.isEmpty) continue;
        // 文本出现：先关掉其它三类
        out.addAll(_closeReasoning());
        out.addAll(_closeImage());
        out.addAll(_closeTools());
        var id = _textId;
        if (id == null) {
          id = _nextId(sourceId, 'text');
          _textId = id;
          out.add(TextStart(id));
        }
        out.add(TextDelta(id, part.text));
      } else if (part is ReasoningPart) {
        if (part.reasoning.isEmpty) continue;
        out.addAll(_closeText());
        out.addAll(_closeImage());
        out.addAll(_closeTools());
        var id = _reasoningId;
        if (id == null) {
          id = _nextId(sourceId, 'reasoning');
          _reasoningId = id;
          out.add(ReasoningStart(id));
        }
        out.add(ReasoningDelta(id, part.reasoning));
      } else if (part is ToolPart) {
        out.addAll(_closeText());
        out.addAll(_closeReasoning());
        out.addAll(_closeImage());
        final id = part.toolCallId.isNotEmpty
            ? part.toolCallId
            : (_lastToolId ?? _nextId(sourceId, 'tool'));
        var nameDelta = part.toolName;
        if (_openToolIds.add(id)) {
          // 首次见到这个工具：整名一次给，后面增量只走 delta
          nameDelta = '';
          out.add(ToolCallStart(id, toolName: part.toolName));
        }
        _lastToolId = id;
        if (nameDelta.isNotEmpty || part.input.isNotEmpty) {
          out.add(ToolCallDelta(
            id,
            toolNameDelta: nameDelta,
            inputDelta: part.input,
          ));
        }
      } else if (part is ImagePart) {
        out.addAll(_closeText());
        out.addAll(_closeReasoning());
        out.addAll(_closeTools());
        var id = _imageId;
        if (id == null) {
          id = _nextId(sourceId, 'image');
          _imageId = id;
          out.add(ImageStart(id));
        }
        out.add(ImageDelta(id, _stripDataUri(part.url)));
      }
    }

    if (message.annotations.isNotEmpty) {
      out.add(AnnotationsChunk(message.annotations));
    }
    return out;
  }

  List<StreamChunk> finish(String? reason, String? responseId, String? model) {
    return [
      ..._closeText(),
      ..._closeReasoning(),
      ..._closeImage(),
      ..._closeTools(),
      Finish(finishReason: reason, responseId: responseId, model: model),
    ];
  }

  List<StreamChunk> _closeText() {
    final id = _textId;
    if (id == null) return const [];
    _textId = null;
    return [TextEnd(id)];
  }

  List<StreamChunk> _closeReasoning() {
    final id = _reasoningId;
    if (id == null) return const [];
    _reasoningId = null;
    return [ReasoningEnd(id)];
  }

  List<StreamChunk> _closeImage() {
    final id = _imageId;
    if (id == null) return const [];
    _imageId = null;
    return [ImageEnd(id)];
  }

  List<StreamChunk> _closeTools() {
    if (_openToolIds.isEmpty) return const [];
    final out = _openToolIds.map<ToolCallEnd>((id) => ToolCallEnd(id)).toList();
    _openToolIds.clear();
    _lastToolId = null;
    return out;
  }

  String _nextId(String? sourceId, String kind) {
    final prefix =
        (sourceId != null && sourceId.isNotEmpty) ? '$sourceId:' : '';
    _sequence++;
    return '$prefix$kind-$_sequence';
  }

  static String _stripDataUri(String url) {
    final idx = url.indexOf(';base64,');
    return idx < 0 ? url : url.substring(idx + 8);
  }
}

extension _StringExt on String {
  /// Kotlin 的 substringAfter：找不到返回原串（或 fallback）。
  String substringAfter(String delimiter, [String fallback = '']) {
    final idx = indexOf(delimiter);
    if (idx < 0) return fallback;
    return substring(idx + delimiter.length);
  }
}