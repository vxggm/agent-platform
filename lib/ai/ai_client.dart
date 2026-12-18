// AI HTTP 客户端：把四家 provider 的请求构造 + 流式响应接起来。
//
// 【统一入口】
//   一个 AiClient，按 ProviderKind 分派到对应解码器。
//   UI 只需要：
//     final stream = client.stream(messages, setting);
//     await for (final chunk in stream) { acc.apply(chunk); }
//
// 【请求构造差异】
//   OpenAI Chat      POST /chat/completions，messages 扁平
//   OpenAI Responses POST /responses，input 数组 + 顶层 instructions
//   Claude           POST /messages，system 单独字段 + max_tokens 必填
//   Google           POST /models/{model}:streamGenerateContent?alt=sse
//   Grok             同 OpenAI Chat（xAI 兼容）
//
// 【为什么用 http 包不用 dio】
//   我们的需求只有「POST + 读流」，http 的 Client.send 就能满足，
//   少一个依赖少一份体积。
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../agent/tool_protocol.dart';
import '../agent/tool_types.dart';
import 'models.dart';
import 'providers/claude_decoder.dart';
import 'providers/google_decoder.dart';
import 'providers/openai_chat_decoder.dart';
import 'sse_transport.dart';
import 'stream_decoder.dart';

/// 协议族。与 Android 侧 ProviderKind 一一对应。
enum ProviderKind {
  openaiChat('OpenAI 兼容（Chat Completions）', 'https://api.openai.com/v1'),
  claude('Claude（Messages）', 'https://api.anthropic.com/v1'),
  gemini('Google Gemini', 'https://generativelanguage.googleapis.com/v1beta'),
  grok('xAI Grok', 'https://api.x.ai/v1');

  const ProviderKind(this.label, this.defaultBaseUrl);
  final String label;
  final String defaultBaseUrl;
}

/// 一次请求的配置。
class ProviderConfig {
  const ProviderConfig({
    required this.kind,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.maxTokens,
    this.temperature,
    this.systemPrompt,
    this.reasoningEffort,
    this.extraHeaders = const {},
  });

  final ProviderKind kind;
  final String baseUrl;
  final String apiKey;
  final String model;
  final int? maxTokens;
  final double? temperature;
  final String? systemPrompt;

  /// OpenAI 的 reasoning_effort / Gemini 的 thinkingBudget。
  final String? reasoningEffort;
  final Map<String, String> extraHeaders;

  /// 复制并覆盖部分字段。
  ///
  /// 【为什么必须有它】
  ///   调思考深度只需要改 reasoningEffort 一个字段，但 ProviderConfig
  ///   是 const 不可变的。没有 copyWith 就只能手写全部 8 个字段，
  ///   一旦将来加字段就漏 —— 已经踩过一次（加 extraHeaders 时）。
  ///   ⚠ reasoningEffort 用哨兵值区分「不改」与「改成 null」：
  ///     不传 = 保持原值；显式传 null = 清空（关闭思考深度时要这样）。
  ProviderConfig copyWith({
    ProviderKind? kind,
    String? baseUrl,
    String? apiKey,
    String? model,
    int? maxTokens,
    double? temperature,
    String? systemPrompt,
    Object? reasoningEffort = _unset,
    Map<String, String>? extraHeaders,
  }) {
    return ProviderConfig(
      kind: kind ?? this.kind,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model ?? this.model,
      maxTokens: maxTokens ?? this.maxTokens,
      temperature: temperature ?? this.temperature,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      reasoningEffort: identical(reasoningEffort, _unset)
          ? this.reasoningEffort
          : reasoningEffort as String?,
      extraHeaders: extraHeaders ?? this.extraHeaders,
    );
  }

  static const Object _unset = Object();

  String get trimmedBase {
    var b = baseUrl.trim();
    while (b.endsWith('/')) {
      b = b.substring(0, b.length - 1);
    }
    return b;
  }
}

/// 请求失败（非 200）。
class AiHttpException implements Exception {
  AiHttpException(this.statusCode, this.body, {this.url});

  final int statusCode;
  final String body;
  final String? url;

  /// 从响应体里尽力提取错误消息。
  String get readableMessage {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is Map) {
          final msg = err['message'] ?? err['msg'];
          if (msg != null) return '[$statusCode] $msg';
        }
        final msg = decoded['message'];
        if (msg != null) return '[$statusCode] $msg';
      }
    } catch (_) {
      // 不是 JSON，落回原文
    }
    final snippet = body.length > 300 ? '${body.substring(0, 300)}…' : body;
    return '[$statusCode] $snippet';
  }

  @override
  String toString() => 'AiHttpException: $readableMessage';
}

/// AI 客户端。
class AiClient {
  AiClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  final http.Client _http;

  /// 【一代官方模型】key 占位符 → 后端登录 token 的解析器。
  /// 由 main.dart 启动时注入（读 BackendApi.token），不硬编码。
  static String Function()? officialTokenProvider;

  /// 替换 @@USER_TOKEN@@ 占位符。
  ProviderConfig _resolve(ProviderConfig c) {
    if (c.apiKey == '@@USER_TOKEN@@' && officialTokenProvider != null) {
      return c.copyWith(apiKey: officialTokenProvider!());
    }
    return c;
  }

  void close() => _http.close();

  /// 发起流式请求。返回的事件流可直接喂给 StreamMessageAccumulator。
  ///
  /// [messages] 里 role=system 的消息会被各家转成各自的 system 字段。
  Stream<StreamChunk> stream(
    List<UIMessage> messages,
    ProviderConfig config,
  ) async* {
    config = _resolve(config);
    switch (config.kind) {
      case ProviderKind.openaiChat:
      case ProviderKind.grok:
        yield* _streamOpenAiChat(messages, config);
        break;
      case ProviderKind.claude:
        yield* _streamClaude(messages, config);
        break;
      case ProviderKind.gemini:
        yield* _streamGemini(messages, config);
        break;
    }
  }

  // ============================================================
  // OpenAI Chat Completions（Grok 同协议）
  // ============================================================
  Stream<StreamChunk> _streamOpenAiChat(
    List<UIMessage> messages,
    ProviderConfig config,
  ) async* {
    final url = Uri.parse('${config.trimmedBase}/chat/completions');
    final body = <String, dynamic>{
      'model': config.model,
      'stream': true,
      // 让 OpenAI 在最后一个 chunk 里带 usage
      'stream_options': {'include_usage': true},
      'messages': [
        if (config.systemPrompt != null && config.systemPrompt!.isNotEmpty)
          {'role': 'system', 'content': config.systemPrompt},
        ...messages.map(_toOpenAiMessage),
      ],
      if (config.maxTokens != null) 'max_tokens': config.maxTokens,
      if (config.temperature != null) 'temperature': config.temperature,
      if (config.reasoningEffort != null)
        'reasoning_effort': config.reasoningEffort,
    };

    final response = await _post(url, body, {
      'Authorization': 'Bearer ${config.apiKey}',
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      ...config.extraHeaders,
    });

    yield* runSseStream(
      responseStream: response.stream,
      decoderFactory: ChatCompletionsStreamDecoder.new,
    );
  }

  Map<String, dynamic> _toOpenAiMessage(UIMessage m) {
    // 文本 + 图片走多模态数组，纯文本走字符串（兼容性最好）
    final texts = m.parts.whereType<TextPart>().map((p) => p.text).join();
    final images = m.parts.whereType<ImagePart>().toList();
    final tools = m.parts.whereType<ToolPart>().toList();

    final map = <String, dynamic>{'role': m.role.value};

    if (images.isEmpty) {
      map['content'] = texts;
    } else {
      map['content'] = [
        if (texts.isNotEmpty) {'type': 'text', 'text': texts},
        for (final img in images)
          {
            'type': 'image_url',
            'image_url': {
              // 图片可能是 base64 或 url，统一处理
              'url': img.url.startsWith('data:')
                  ? img.url
                  : 'data:image/png;base64,${img.url}',
            },
          },
      ];
    }

    // 工具调用（assistant 侧）
    if (tools.isNotEmpty) {
      map['tool_calls'] = [
        for (final t in tools)
          {
            'id': t.toolCallId,
            'type': 'function',
            'function': {'name': t.toolName, 'arguments': t.input},
          },
      ];
    }
    return map;
  }

  // ============================================================
  // Claude Messages
  // ============================================================
  Stream<StreamChunk> _streamClaude(
    List<UIMessage> messages,
    ProviderConfig config,
  ) async* {
    final url = Uri.parse('${config.trimmedBase}/messages');
    // Claude 的 system 是顶层字段，不能放进 messages
    final systemFromMessages = messages
        .where((m) => m.role == MessageRole.system)
        .map((m) => m.textContent)
        .join('\n');
    final system = [
      if (config.systemPrompt != null && config.systemPrompt!.isNotEmpty)
        config.systemPrompt!,
      if (systemFromMessages.isNotEmpty) systemFromMessages,
    ].join('\n');

    final body = <String, dynamic>{
      'model': config.model,
      // ⚠ Claude 的 max_tokens 是必填项
      'max_tokens': config.maxTokens ?? 4096,
      'stream': true,
      'messages': [
        for (final m in messages)
          if (m.role != MessageRole.system) _toClaudeMessage(m),
      ],
      if (system.isNotEmpty) 'system': system,
      if (config.temperature != null) 'temperature': config.temperature,
      // 开启思考（Claude 3.7+ 需要显式指定 budget）
      if (config.reasoningEffort != null)
        'thinking': {
          'type': 'enabled',
          'budget_tokens': _claudeThinkingBudget(config.reasoningEffort!),
        },
    };

    final response = await _post(url, body, {
      'x-api-key': config.apiKey,
      'anthropic-version': '2023-06-01',
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      ...config.extraHeaders,
    });

    yield* runSseStream(
      responseStream: response.stream,
      decoderFactory: ClaudeStreamDecoder.new,
    );
  }

  Map<String, dynamic> _toClaudeMessage(UIMessage m) {
    final contents = <Map<String, dynamic>>[];
    for (final part in m.parts) {
      if (part is TextPart && part.text.isNotEmpty) {
        contents.add({'type': 'text', 'text': part.text});
      } else if (part is ImagePart) {
        final url = part.url;
        if (url.startsWith('data:')) {
          // data:image/png;base64,xxx → 拆成 media_type + data
          final semi = url.indexOf(';base64,');
          if (semi > 5) {
            contents.add({
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': url.substring(5, semi),
                'data': url.substring(semi + 8),
              },
            });
          }
        }
      } else if (part is ToolPart && m.isAssistant) {
        contents.add({
          'type': 'tool_use',
          'id': part.toolCallId,
          'name': part.toolName,
          'input': part.inputAsMap(),
        });
      }
    }
    return {
      'role': m.isAssistant ? 'assistant' : 'user',
      'content': contents.isEmpty ? '' : contents,
    };
  }

  int _claudeThinkingBudget(String effort) {
    switch (effort) {
      case 'none':
        return 0;
      case 'low':
        return 1024;
      case 'high':
        return 8192;
      default:
        return 4096;
    }
  }

  // ============================================================
  // Google Gemini
  // ============================================================
  Stream<StreamChunk> _streamGemini(
    List<UIMessage> messages,
    ProviderConfig config,
  ) async* {
    // alt=sse 才会返回 SSE，否则是一次性 JSON
    final url = Uri.parse(
      '${config.trimmedBase}/models/${config.model}:streamGenerateContent?alt=sse',
    );

    final systemText = [
      if (config.systemPrompt != null && config.systemPrompt!.isNotEmpty)
        config.systemPrompt!,
      ...messages
          .where((m) => m.role == MessageRole.system)
          .map((m) => m.textContent),
    ].join('\n');

    final body = <String, dynamic>{
      'contents': [
        for (final m in messages)
          if (m.role != MessageRole.system) _toGeminiContent(m),
      ],
      if (systemText.isNotEmpty)
        'systemInstruction': {
          'parts': [
            {'text': systemText}
          ]
        },
      'generationConfig': {
        if (config.maxTokens != null) 'maxOutputTokens': config.maxTokens,
        if (config.temperature != null) 'temperature': config.temperature,
        // 2.5 起用 thinkingConfig 控制思考长度
        if (config.reasoningEffort != null)
          'thinkingConfig': {
            'thinkingBudget': _geminiThinkingBudget(config.reasoningEffort!),
          },
      },
    };

    final response = await _post(url, body, {
      // Gemini 用 header 传 key
      'x-goog-api-key': config.apiKey,
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      ...config.extraHeaders,
    });

    final responseId = 'gemini-${DateTime.now().millisecondsSinceEpoch}';
    yield* runSseStream(
      responseStream: response.stream,
      decoderFactory: () => GoogleStreamDecoder(
        responseId: responseId,
        model: config.model,
      ),
    );
  }

  Map<String, dynamic> _toGeminiContent(UIMessage m) {
    final parts = <Map<String, dynamic>>[];
    for (final part in m.parts) {
      if (part is TextPart && part.text.isNotEmpty) {
        parts.add({'text': part.text});
      } else if (part is ImagePart) {
        final url = part.url;
        if (url.startsWith('data:')) {
          final semi = url.indexOf(';base64,');
          if (semi > 5) {
            parts.add({
              'inlineData': {
                'mimeType': url.substring(5, semi),
                'data': url.substring(semi + 8),
              },
            });
          }
        }
      }
    }
    return {
      // Gemini 的 assistant 角色叫 model
      'role': m.isAssistant ? 'model' : 'user',
      'parts': parts,
    };
  }

  int _geminiThinkingBudget(String effort) {
    switch (effort) {
      case 'none':
        return 0;
      case 'low':
        return 1024;
      case 'high':
        return 16384;
      default:
        return 8192;
    }
  }

  // ============================================================
  // 非流式：带工具的单次请求（AgentLoop 的 requestFn）
  // ============================================================
  //
  // 【为什么不用流式接口跑 Agent 循环】
  //   工具轮的中间响应不需要逐字渲染（模型回 tool_calls 时根本没有
  //   正文增量），非流式一次拿全响应解析简单且稳。UI 侧的「思考/
  //   工具步骤」卡片由 AgentLoop 的 AgentToolStart/EndEvent 驱动。
  //
  // 【三协议工具格式】见 agent/tool_protocol.dart 的规格转换与解析。
  //   本方法收协议无关的 messages + wireTools（已是目标协议格式），
  //   返回 {content, toolCalls:[ToolCall]} 统一结构。

  /// 单次请求（带工具）。[onChunk] 流式回调：每收到一个 StreamChunk
  /// 就吐给调用方（UI 实时渲染），与 rikkahub streamText 语义一致。
  Future<Map<String, dynamic>> completeWithTools(
    List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> wireTools,
    ProviderConfig config, {
    void Function(dynamic chunk)? onChunk,
  }) async {
    config = _resolve(config);
    switch (config.kind) {
      case ProviderKind.openaiChat:
      case ProviderKind.grok:
        return _completeOpenAi(messages, wireTools, config, onChunk: onChunk);
      case ProviderKind.claude:
        return _completeClaude(messages, wireTools, config);
      case ProviderKind.gemini:
        return _completeGemini(messages, wireTools, config);
    }
  }

  Future<Map<String, dynamic>> _completeOpenAi(
    List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> wireTools,
    ProviderConfig config, {
    void Function(dynamic chunk)? onChunk,
  }) async {
    final url = Uri.parse('${config.trimmedBase}/chat/completions');
    final body = <String, dynamic>{
      'model': config.model,
      'messages': [
        if (config.systemPrompt != null && config.systemPrompt!.isNotEmpty)
          {'role': 'system', 'content': config.systemPrompt},
        ...messages,
      ],
      if (wireTools.isNotEmpty) 'tools': wireTools,
      if (config.maxTokens != null) 'max_tokens': config.maxTokens,
      if (config.temperature != null) 'temperature': config.temperature,
      if (config.reasoningEffort != null)
        'reasoning_effort': config.reasoningEffort,
    };

    // 【照抄 rikkahub-3.2.0 ChatCompletionsAPI.streamText】
    //   一代 Agent 循环从不走非流式接口：部分中转无视 stream:false
    //   恒回 SSE（含 `: heartbeat` 注释行），jsonDecode 整包必炸。
    //   这里发 stream:true，用解码器收 chunk 再拼回完整消息。
    final streamBody = <String, dynamic>{...body, 'stream': true};
    if (wireTools.isNotEmpty) {
      streamBody['stream_options'] = {'include_usage': true};
    }
    final sResp = await _post(url, streamBody, {
      'Authorization': 'Bearer ${config.apiKey}',
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      ...config.extraHeaders,
    });

    var content = '';
    final toolAcc = <String, _ToolAcc>{};
    final toolOrder = <String>[];

    await for (final chunk in runSseStream(
      responseStream: sResp.stream,
      decoderFactory: ChatCompletionsStreamDecoder.new,
    )) {
      onChunk?.call(chunk); // 【流式】边收边吐，UI 实时渲染
      if (chunk is TextDelta) {
        content += chunk.text;
      } else if (chunk is ToolCallStart) {
        toolAcc[chunk.id] = _ToolAcc(chunk.toolName);
        toolOrder.add(chunk.id);
      } else if (chunk is ToolCallDelta) {
        final acc = toolAcc[chunk.id];
        if (acc != null) {
          acc.args.write(chunk.inputDelta);
        }
      }
    }

    return {
      'content': content.isEmpty ? null : content,
      'tool_calls': [
        for (final id in toolOrder)
          ToolCall(
            id: id,
            name: toolAcc[id]!.name,
            argumentsJson: toolAcc[id]!.args.toString(),
          ),
      ],
    };
  }

  Future<Map<String, dynamic>> _completeClaude(
    List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> wireTools,
    ProviderConfig config,
  ) async {
    final url = Uri.parse('${config.trimmedBase}/messages');
    // Claude: system 抽出，tool 消息（user 侧 tool_result）原样透传
    final sys = [
      if (config.systemPrompt != null && config.systemPrompt!.isNotEmpty)
        config.systemPrompt!,
      ...messages
          .where((m) => m['role'] == 'system')
          .map((m) => '${m['content']}'),
    ].join('\n');

    final body = <String, dynamic>{
      'model': config.model,
      'max_tokens': config.maxTokens ?? 4096,
      'messages': [
        for (final m in messages)
          if (m['role'] != 'system') m,
      ],
      if (wireTools.isNotEmpty) 'tools': wireTools,
      if (sys.isNotEmpty) 'system': sys,
      if (config.temperature != null) 'temperature': config.temperature,
    };
    final r = await _post(url, body, {
      'x-api-key': config.apiKey,
      'anthropic-version': '2023-06-01',
      'Content-Type': 'application/json',
      ...config.extraHeaders,
    });
    final decoded = jsonDecode(await r.stream.bytesToString());
    if (decoded is! Map) {
      return {'content': null, 'tool_calls': const <ToolCall>[]};
    }
    final textBlocks = (decoded['content'] as List? ?? const [])
        .whereType<Map>()
        .where((b) => b['type'] == 'text')
        .map((b) => '${b['text']}')
        .join();
    return {
      'content': textBlocks.isEmpty ? null : textBlocks,
      'tool_calls': toolCallsFromClaude(Map<String, dynamic>.from(decoded)),
    };
  }

  Future<Map<String, dynamic>> _completeGemini(
    List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>> wireTools,
    ProviderConfig config,
  ) async {
    final url = Uri.parse('${config.trimmedBase}/models/${config.model}:generateContent');
    // Gemini: contents + tools.functionDeclarations + functionResponse parts
    final contents = <Map<String, dynamic>>[];
    var systemText = '';
    for (final m in messages) {
      if (m['role'] == 'system') {
        systemText += '${m['content']}\n';
        continue;
      }
      // 已是 Gemini 形态的消息（role: user/model, parts:[...]）直接透传
      contents.add(m);
    }

    final body = <String, dynamic>{
      'contents': contents,
      if (wireTools.isNotEmpty) 'tools': wireTools,
      if (systemText.trim().isNotEmpty)
        'systemInstruction': {
          'parts': [
            {'text': systemText.trim()}
          ]
        },
      'generationConfig': {
        if (config.maxTokens != null) 'maxOutputTokens': config.maxTokens,
        if (config.temperature != null) 'temperature': config.temperature,
      },
    };
    final r = await _post(url, body, {
      'x-goog-api-key': config.apiKey,
      'Content-Type': 'application/json',
      ...config.extraHeaders,
    });
    final decoded = jsonDecode(await r.stream.bytesToString());
    if (decoded is! Map) {
      return {'content': null, 'tool_calls': const <ToolCall>[]};
    }
    final candidates = decoded['candidates'];
    final parts = (candidates is List && candidates.isNotEmpty)
        ? candidates[0]['content']['parts'] as List? ?? const []
        : const [];
    final text = parts
        .whereType<Map>()
        .where((p) => p.containsKey('text'))
        .map((p) => '${p['text']}')
        .join();
    return {
      'content': text.isEmpty ? null : text,
      'tool_calls': toolCallsFromGemini(
          {'parts': parts}),
    };
  }

  // ============================================================
  // 公共：POST + 检查状态码
  // ============================================================
  Future<http.StreamedResponse> _post(
    Uri url,
    Map<String, dynamic> body,
    Map<String, String> headers,
  ) async {
    final request = http.Request('POST', url)
      ..headers.addAll(headers)
      ..body = jsonEncode(body);

    final response = await _http.send(request);

    if (response.statusCode != 200) {
      // 把错误体读完，方便显示具体原因
      final text = await response.stream.bytesToString();
      throw AiHttpException(
        response.statusCode,
        text,
        url: url.toString(),
      );
    }
    return response;
  }
}

/// 流式收工具调用的累积器（rikkahub streamText 收集语义的 Dart 版）。
///   只被 _completeOpenAi 用：ToolCallStart 给整名，ToolCallDelta 增量拼参数。
class _ToolAcc {
  _ToolAcc(this.name);
  final String name;
  final StringBuffer args = StringBuffer();
}