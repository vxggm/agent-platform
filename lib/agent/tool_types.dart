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
///
/// 【为什么同时提供位置参数构造】
///   tool_registry.dart 里的 `_specXxx` 常量全部是照一代 Kotlin
///   `ToolSpec(name, description, schema)` 的位置参数写法平移过来的。
///   Dart 只有命名参数时那些调用一个都编不过
///   （Too many positional arguments: 0 allowed, but 3 found）。
///   与其把 20 多处调用逐条改成命名参数（改错一处就静默走偏），
///   不如在这里提供一个位置参数构造，语义与一代完全一致：
///     位置顺序 = name, description, parametersSchema
///   platform 仍是命名可选，只有 Android 专属工具会传。
class ToolSpec {
  /// 位置参数构造（照一代 ToolSpec(name, description, schema)）。
  const ToolSpec(
    this.name,
    this.description,
    this.parametersSchema, {
    this.platform = ToolPlatform.all,
  });

  /// 命名参数构造（新代码推荐用这个，可读性更好）。
  const ToolSpec.named({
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
    this.imageDataUrl,
  });

  final String id;
  final String name;
  final String content;

  /// 【2026-12-19】可选：工具返回图片（view_image），OpenAI 回灌成多模态 content。
  /// 形如 data:image/png;base64,xxx
  final String? imageDataUrl;

  Map<String, dynamic> toOpenAiJson() => {
        'role': 'tool',
        'tool_call_id': id,
        'content': imageDataUrl == null
            ? content
            : [
                {'type': 'text', 'text': content},
                {
                  'type': 'image_url',
                  'image_url': {'url': imageDataUrl},
                },
              ],
      };
}
