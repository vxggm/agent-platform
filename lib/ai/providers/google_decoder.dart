// Google Gemini generateContent 流解码器。
// 照抄参考源码 rikkahub-3.2.0/ai/.../providers/google/GoogleStreamDecoder.kt
//
// 【与另外两家的核心差异】
//   Google 的每个 SSE 事件都是**一整块 candidates**，不是增量 delta：
//     candidates[0].content.parts[] 里可能同时有 text / functionCall / inlineData
//   所以要「整体解析 → 逐 part 派发事件」。
//
// 【thought 标记】
//   part.thought == true 的 text 是**思考内容**，不是正文。
//   Gemini 2.5 起才有这个字段，所以必须判空。
//
// 【grounding 引用】
//   candidates[0].groundingMetadata.groundingChunks[].web.{uri,title}
//   转成 UrlCitation 给 UI 显示搜索来源。
//
// 【finishReason】
//   STOP / MAX_TOKENS / SAFETY / RECITATION / OTHER
import 'dart:convert';

import '../models.dart';
import '../stream_decoder.dart';

class GoogleStreamDecoder implements StreamChunkDecoder {
  GoogleStreamDecoder({required this.responseId, required this.model});

  final String responseId;
  final String model;

  final _state = _GoogleStreamState();
  String? _finishReason;
  bool _finished = false;
  int _toolSequence = 0;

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
      throw AiProtocolException('Google 事件 JSON 解析失败：$e', raw: event.data);
    }
    final data = asMap(decoded);
    if (data == null) {
      throw AiProtocolException('Google 事件不是对象', raw: event.data);
    }

    // 被安全策略拦截
    final blockedReason =
        asString(dig(data, ['promptFeedback', 'blockReason']));
    if (blockedReason != null) {
      throw AiProtocolException('提示被拦截：$blockedReason', raw: event.data);
    }

    final chunks = <StreamChunk>[];

    final usage = _parseUsage(asMap(data['usageMetadata']));
    if (usage != null) chunks.add(UsageChunk(usage));

    final candidates = asList(data['candidates']);
    if (candidates == null || candidates.isEmpty) {
      return DecodeResult(chunks: chunks);
    }
    final candidate = asMap(candidates.first);
    if (candidate == null) return DecodeResult(chunks: chunks);

    final fr = asString(candidate['finishReason']);
    if (fr != null) _finishReason = fr;

    final content = asMap(candidate['content']);
    if (content == null) return DecodeResult(chunks: chunks);

    final message = _parseMessage(
      content,
      asMap(candidate['groundingMetadata']),
    );
    chunks.addAll(_state.append(message, responseId));

    return DecodeResult(chunks: chunks);
  }

  @override
  List<StreamChunk> onClosed() => _finish();

  List<StreamChunk> _finish() {
    if (_finished) return const [];
    _finished = true;
    return _state.finish(_finishReason, responseId, model);
  }

  UIMessage _parseMessage(
    Map<String, dynamic> content,
    Map<String, dynamic>? groundingMetadata,
  ) {
    final partsRaw = asList(content['parts']) ?? const [];
    final parts = <UIMessagePart>[];
    for (var i = 0; i < partsRaw.length; i++) {
      final obj = asMap(partsRaw[i]);
      if (obj == null) continue;
      final part = _parsePart(obj, i);
      if (part != null) parts.add(part);
    }
    return UIMessage(
      role: MessageRole.assistant,
      parts: parts,
      annotations: _parseAnnotations(groundingMetadata),
    );
  }

  UIMessagePart? _parsePart(Map<String, dynamic> part, int index) {
    // 1. text（可能是思考）
    if (part.containsKey('text')) {
      final text = asString(part['text']) ?? '';
      if (text.isEmpty) return null;
      if (asBool(part['thought']) == true) {
        return ReasoningPart(text, createdAt: DateTime.now(), finishedAt: null);
      }
      return TextPart(text);
    }

    // 2. functionCall（客户端要执行）
    if (part.containsKey('functionCall')) {
      final fc = asMap(part['functionCall']);
      if (fc == null) return null;
      _toolSequence++;
      final toolCallId =
          asString(fc['id']) ?? '$responseId:tool-$_toolSequence';
      final args = fc['args'];
      return ToolPart(
        toolCallId: toolCallId,
        toolName: asString(fc['name']) ?? '',
        input: args == null ? '' : jsonEncode(args),
      );
    }

    // 3. inlineData（生成的图片）
    if (part.containsKey('inlineData')) {
      final inline = asMap(part['inlineData']);
      if (inline == null) return null;
      final mime = asString(inline['mimeType']) ?? 'image/png';
      if (!mime.startsWith('image/')) return null;
      // thought 的图片是草稿，不显示
      if (asBool(part['thought']) == true) {
        return ReasoningPart('[Draft Image]\n',
            createdAt: DateTime.now(), finishedAt: null);
      }
      final data = asString(inline['data']) ?? '';
      if (data.isEmpty) return null;
      return ImagePart('data:$mime;base64,$data');
    }

    // 4. toolCall / toolResponse（服务端工具，我们不执行，忽略）
    //    参考源码会把它们转成 ServerTool 部件；我们的 UI 暂不展示，
    //    所以直接跳过，避免产生无主的空卡片。
    return null;
  }

  List<UrlCitation> _parseAnnotations(Map<String, dynamic>? metadata) {
    if (metadata == null) return const [];
    final chunks = asList(metadata['groundingChunks']);
    if (chunks == null) return const [];

    final out = <UrlCitation>[];
    for (final chunk in chunks) {
      final web = asMap(asMap(chunk)?['web']);
      if (web == null) continue;
      final url = asString(web['uri']);
      final title = asString(web['title']);
      if (url == null || title == null) continue;
      out.add(UrlCitation(title: title, url: url));
    }
    return out;
  }

  /// Gemini 的 usage：
  ///   promptTokenCount          输入
  ///   candidatesTokenCount      输出（不含思考）
  ///   thoughtsTokenCount        思考（要加到输出里）
  ///   cachedContentTokenCount   缓存命中
  TokenUsage? _parseUsage(Map<String, dynamic>? usage) {
    if (usage == null) return null;
    final prompt = asInt(usage['promptTokenCount']) ?? 0;
    final thoughts = asInt(usage['thoughtsTokenCount']) ?? 0;
    final cached = asInt(usage['cachedContentTokenCount']) ?? 0;
    final candidates = asInt(usage['candidatesTokenCount']) ?? 0;
    final total = asInt(usage['totalTokenCount']) ?? 0;
    return TokenUsage(
      promptTokens: prompt,
      // 参考源码明确把 thought 算进 completion
      completionTokens: candidates + thoughts,
      totalTokens: total,
      cachedTokens: cached,
    );
  }
}

/// Google 的流状态机。与 OpenAI 的差异：
///   · responseId 是构造时传进来的，不是从流里抓
///   · 多图时要「关上一张再开下一张」
class _GoogleStreamState {
  int _sequence = 0;
  String? _textId;
  String? _reasoningId;
  String? _imageId;
  final _openToolIds = <String>{};

  List<StreamChunk> append(UIMessage message, String responseId) {
    final out = <StreamChunk>[];
    final imageCount = message.parts.whereType<ImagePart>().length;
    var emittedImages = 0;

    for (final part in message.parts) {
      if (part is TextPart) {
        if (part.text.isEmpty) continue;
        out.addAll(_closeReasoning());
        out.addAll(_closeImage());
        out.addAll(_closeTools());
        var id = _textId;
        if (id == null) {
          id = _nextId(responseId, 'text');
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
          id = _nextId(responseId, 'reasoning');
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
            : _nextId(responseId, 'tool');
        if (_openToolIds.add(id)) {
          out.add(ToolCallStart(id, toolName: part.toolName));
        }
        if (part.input.isNotEmpty) {
          out.add(ToolCallDelta(id, inputDelta: part.input));
        }
      } else if (part is ImagePart) {
        out.addAll(_closeText());
        out.addAll(_closeReasoning());
        out.addAll(_closeTools());
        // 多图：上一张还没关就关掉
        if (imageCount > 1 && emittedImages > 0) {
          out.addAll(_closeImage());
        }
        var id = _imageId;
        if (id == null) {
          id = _nextId(responseId, 'image');
          _imageId = id;
          out.add(ImageStart(id, mimeType: _mimeOf(part.url)));
        }
        out.add(ImageDelta(id, _stripDataUri(part.url)));
        emittedImages++;
      }
    }

    if (message.annotations.isNotEmpty) {
      out.add(AnnotationsChunk(message.annotations));
    }
    return out;
  }

  List<StreamChunk> finish(String? reason, String responseId, String model) {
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
    return out;
  }

  String _nextId(String responseId, String kind) {
    _sequence++;
    return '$responseId:$kind-$_sequence';
  }

  static String _stripDataUri(String url) {
    final idx = url.indexOf(';base64,');
    return idx < 0 ? url : url.substring(idx + 8);
  }

  static String _mimeOf(String url) {
    // data:image/png;base64,xxx → image/png
    if (!url.startsWith('data:')) return 'image/png';
    final rest = url.substring(5);
    final end = rest.indexOf(';');
    return end < 0 ? 'image/png' : rest.substring(0, end);
  }
}