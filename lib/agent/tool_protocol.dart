// 工具协议适配层 —— 三协议的工具格式互转。
//
// 【一代真源】ChatStore.activeProviderKind → OPENAI_CHAT / CLAUDE / GEMINI。
//   主人明确要求：工具协议「不只兼容 openai」。
//
// 【三协议的工具格式差异】
//   OpenAI:  tools:[{type:function,function:{name,description,parameters}}]
//            响应 message.tool_calls[{id,function:{name,arguments(JSON串)}}]
//            回灌 {role:tool, tool_call_id, content}
//   Claude:  tools:[{name,description,input_schema}]
//            响应 content 块 {type:tool_use, id, name, input(JSON对象)}
//            stop_reason=tool_use
//            回灌 user 消息 {type:tool_result, tool_use_id, content}
//   Gemini:  tools:[{functionDeclarations:[{name,description,parameters}]}]
//            响应 parts:[{functionCall:{name,args(JSON对象)}}]
//            回灌 {functionResponse:{name, response:{result}}}
library;

import 'dart:convert';

import 'tool_types.dart';

/// 协议类型（对应一代 ProviderKind）。
enum ToolWire { openai, claude, gemini }

// ============================================================
// 工具规格 → 各协议
// ============================================================

/// OpenAI：{type:function, function:{...}}
List<Map<String, dynamic>> specsToOpenAi(List<ToolSpec> specs) =>
    specs.map((s) => s.toOpenAiJson()).toList();

/// Claude：{name, description, input_schema}
List<Map<String, dynamic>> specsToClaude(List<ToolSpec> specs) => [
      for (final s in specs)
        {
          'name': s.name,
          'description': s.description,
          'input_schema': jsonDecode(s.parametersSchema),
        },
    ];

/// Gemini：{functionDeclarations:[...]}
List<Map<String, dynamic>> specsToGemini(List<ToolSpec> specs) => [
      {
        'functionDeclarations': [
          for (final s in specs)
            {
              'name': s.name,
              'description': s.description,
              'parameters': jsonDecode(s.parametersSchema),
            },
        ],
      },
    ];

/// 统一入口。
List<Map<String, dynamic>> specsFor(ToolWire wire, List<ToolSpec> specs) {
  switch (wire) {
    case ToolWire.openai:
      return specsToOpenAi(specs);
    case ToolWire.claude:
      return specsToClaude(specs);
    case ToolWire.gemini:
      return specsToGemini(specs);
  }
}

// ============================================================
// 各协议响应 → 统一 ToolCall 列表
// ============================================================

/// OpenAI message.tool_calls → ToolCall。
///   {tool_calls:[{id, function:{name, arguments:"json串"}}]}
List<ToolCall> toolCallsFromOpenAi(Map<String, dynamic> message) {
  final raw = message['tool_calls'];
  if (raw is! List) return const [];
  final out = <ToolCall>[];
  for (final c in raw) {
    if (c is! Map) continue;
    final fn = c['function'];
    if (fn is! Map) continue;
    out.add(ToolCall(
      id: '${c['id'] ?? ''}',
      name: '${fn['name'] ?? ''}',
      argumentsJson: '${fn['arguments'] ?? '{}'}',
    ));
  }
  return out;
}

/// Claude content 块 → ToolCall。
///   {content:[{type:tool_use, id, name, input:{...}}]}
///   input 是 JSON 对象（不是字符串），统一转成串给 ToolCall.args。
List<ToolCall> toolCallsFromClaude(Map<String, dynamic> response) {
  final content = response['content'];
  if (content is! List) return const [];
  final out = <ToolCall>[];
  for (final b in content) {
    if (b is! Map) continue;
    if (b['type'] != 'tool_use') continue;
    final input = b['input'];
    out.add(ToolCall(
      id: '${b['id'] ?? ''}',
      name: '${b['name'] ?? ''}',
      argumentsJson:
          input is Map ? jsonEncode(Map<String, dynamic>.from(input)) : '{}',
    ));
  }
  return out;
}

/// Gemini parts → ToolCall。
///   {parts:[{functionCall:{name, args:{...}}}]}
///   ⚠ Gemini 无 call id —— 用 name+序号合成（回灌靠 name 匹配）。
List<ToolCall> toolCallsFromGemini(Map<String, dynamic> response) {
  final parts = response['parts'];
  if (parts is! List) return const [];
  final out = <ToolCall>[];
  var i = 0;
  for (final p in parts) {
    if (p is! Map) continue;
    final fc = p['functionCall'];
    if (fc is! Map) continue;
    final args = fc['args'];
    out.add(ToolCall(
      id: 'gemini_${fc['name']}_$i',
      name: '${fc['name'] ?? ''}',
      argumentsJson:
          args is Map ? jsonEncode(Map<String, dynamic>.from(args)) : '{}',
    ));
    i++;
  }
  return out;
}

/// 统一入口：从一次响应里抽工具调用。
List<ToolCall> toolCallsFrom(ToolWire wire, Map<String, dynamic> response) {
  switch (wire) {
    case ToolWire.openai:
      return toolCallsFromOpenAi(response);
    case ToolWire.claude:
      return toolCallsFromClaude(response);
    case ToolWire.gemini:
      return toolCallsFromGemini(response);
  }
}

// ============================================================
// 工具结果 → 各协议回灌消息
// ============================================================

/// OpenAI：{role:tool, tool_call_id, content}
Map<String, dynamic> resultToOpenAi(ToolResult r) => r.toOpenAiJson();

/// Claude：user 消息里塞 tool_result 块。
///   {role:user, content:[{type:tool_result, tool_use_id, content}]}
Map<String, dynamic> resultToClaude(ToolResult r) => {
      'role': 'user',
      'content': [
        {
          'type': 'tool_result',
          'tool_use_id': r.id,
          'content': r.content,
        },
      ],
    };

/// Gemini：functionResponse part。
///   {role:user, parts:[{functionResponse:{name, response:{result}}}]}
///   ⚠ Gemini 靠 name 匹配，不认 id。
Map<String, dynamic> resultToGemini(ToolResult r) => {
      'role': 'user',
      'parts': [
        {
          'functionResponse': {
            'name': r.name,
            'response': {'result': r.content},
          },
        },
      ],
    };

/// 统一入口：结果回灌。
Map<String, dynamic> resultFor(ToolWire wire, ToolResult r) {
  switch (wire) {
    case ToolWire.openai:
      return resultToOpenAi(r);
    case ToolWire.claude:
      return resultToClaude(r);
    case ToolWire.gemini:
      return resultToGemini(r);
  }
}

// ============================================================
// assistant 消息（含工具调用）→ 各协议存档
// ============================================================

/// AgentLoop 把 assistant+tool_calls 写进历史时用统一结构，
/// 发请求前按协议转形。
Map<String, dynamic> assistantFor(
  ToolWire wire, {
  required String? content,
  required List<ToolCall> calls,
}) {
  switch (wire) {
    case ToolWire.openai:
      return {
        'role': 'assistant',
        if (content != null && content.isNotEmpty) 'content': content,
        'tool_calls': [
          for (final c in calls)
            {
              'id': c.id,
              'type': 'function',
              'function': {'name': c.name, 'arguments': c.argumentsJson},
            },
        ],
      };

    case ToolWire.claude:
      return {
        'role': 'assistant',
        'content': [
          if (content != null && content.isNotEmpty)
            {'type': 'text', 'text': content},
          for (final c in calls)
            {
              'type': 'tool_use',
              'id': c.id,
              'name': c.name,
              'input': c.args,
            },
        ],
      };

    case ToolWire.gemini:
      return {
        'role': 'model',
        'parts': [
          if (content != null && content.isNotEmpty)
            {'text': content},
          for (final c in calls)
            {
              'functionCall': {'name': c.name, 'args': c.args},
            },
        ],
      };
  }
}