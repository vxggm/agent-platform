// Agent 工具层 —— 类型定义（照一代 ToolTypes.kt 一比一平移）。
//
// 【一代真源】app/src/main/java/com/agentpad/workspace/ai/ToolTypes.kt
//   data class ToolCall(val id, val name, val argumentsJson: String)
//   data class ToolResult(val id, val name, val content: String)
//   data class ToolSpec(val name, val description, val parametersSchema: String)
//
// 【与一代的差异（有意为之）】
//   ToolSpec 增加 `platform` 位：标注该工具在哪些端可用。
//   install_apk / dexkit_* 只在 Android 有意义；proot 终端只在
//   Android/桌面有。iOS 暂不做（主人 2026-12-02 决定）。
library;

import 'dart:convert';

/// 工具在哪些平台可用。
enum ToolPlatform {
  all, // 六端全部（文件类工具走 dart:io，天然跨平台）
  androidOnly, // install_apk / dexkit / proot 终端
  desktopOnly, // 桌面原生终端
  notImplemented, // 已声明未落地（iOS 预留位）
}

/// 工具规格（发给模型的 function 定义）。
class ToolSpec {
  const ToolSpec({
    required this.name,
    required this.description,
    required this.parametersSchema,
    this.platform = ToolPlatform.all,
  });

  final String name;
  final String description;

  /// JSON Schema 字符串（与一代一致：手写 JSON，不引 schema 库）。
  final String parametersSchema;
  final ToolPlatform platform;

  Map<String, dynamic> toOpenAiJson() => {
        'type': 'function',
        'function': {
          'name': name,
          'description': description,
          'parameters': jsonDecode(parametersSchema),
        },
      };
}

/// 模型发起的一次工具调用。
class ToolCall {
  const ToolCall({
    required this.id,
    required this.name,
    required this.argumentsJson,
  });

  final String id;
  final String name;
  final String argumentsJson;

  /// 解析参数。坏 JSON 返回空 map（模型偶尔会输出尾逗号）。
  Map<String, dynamic> get args {
    try {
      final d = jsonDecode(argumentsJson);
      return d is Map ? Map<String, dynamic>.from(d) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }
}

/// 工具执行结果（回灌给模型）。
class ToolResult {
  const ToolResult({
    required this.id,
    required this.name,
    required this.content,
  });

  final String id;
  final String name;
  final String content;

  Map<String, dynamic> toOpenAiJson() => {
        'role': 'tool',
        'tool_call_id': id,
        'content': content,
      };
}
