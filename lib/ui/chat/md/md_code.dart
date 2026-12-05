// 代码块适配层 —— 把 Markdown 源码围栏接到项目已有的 MdCodeBlock。
//
// 【为什么不搬 Operit2 的 EnhancedCodeBlock（772 行）】
//   它依赖 `webview_all`（内嵌 WebView 渲染高亮），代价是：
//     · 多一个原生插件 → APK 变大、CI 多一个编译点
//     · 每个代码块起一个 WebView → 长对话几十个块直接卡死
//     · 深色模式要重新注入 CSS
//   而项目已有的 `MdCodeBlock`（markdown.dart:208）已经具备全部需求：
//     · 语法高亮（code_highlight.dart，纯 Dart）
//     · 行号 + 语言标签 + 一键复制
//     · 横向滚动（softWrap=false，长行不折）
//     · 超过 28 行自动折叠
//   所以这里只做「剥围栏 → 交给 MdCodeBlock」，不重写渲染。
//
// 【真源的对应关系】
//   Operit2 CanvasMarkdownNodeRenderer._parseCodeBlock
//     → 本文件的 parseCodeFence
//   它处理的三个边界情况我们同样要处理：
//     ① 围栏可能带缩进（```前面有 0~3 空格）
//     ② 围栏长度可变（```` 四个反引号也是合法围栏）
//     ③ 代码内容里可能有 ``` 但不够长（```` 围栏内允许 ``` ）
import 'package:flutter/material.dart';

import '../markdown.dart' as md;

/// 解析结果：去掉围栏后的纯代码 + 语言标识。
class ParsedCodeFence {
  const ParsedCodeFence({required this.code, required this.language});

  final String code;
  final String language;
}

/// 从完整的围栏源码里剥出代码和语言。
///
/// 【逐条对应真源 _parseCodeBlock 的处理】
///   1. 第一行必须匹配 `^( {0,3})(`{3,})([^`]*)$`
///      —— 缩进最多 3 空格；围栏至少 3 个反引号；语言串不能含反引号
///   2. 结束围栏必须「反引号数量 >= 开始围栏」，否则视为未闭合
///      （流式时最后一个代码块常常还没闭合，这时要把剩余全部当代码）
///   3. 代码行要按开始围栏的缩进量统一左移，否则缩进会多出一截
ParsedCodeFence parseCodeFence(String source) {
  final lines = source.replaceAll('\r\n', '\n').split('\n');
  if (lines.isEmpty) return const ParsedCodeFence(code: '', language: '');

  final opening = RegExp(r'^( {0,3})(`{3,})([^`]*)$').firstMatch(lines.first);
  if (opening == null) {
    // 没有围栏：整段当代码（可能是不带围栏的缩进代码块）
    return ParsedCodeFence(code: source, language: '');
  }

  final indent = opening.group(1)!.length;
  final fenceLength = opening.group(2)!.length;

  // 找结束围栏：从末尾往前，跳过最后那个空行
  var end = lines.length;
  final lastLineIndex = lines.last.isEmpty ? lines.length - 2 : lines.length - 1;
  if (lastLineIndex >= 1) {
    final closing =
        RegExp(r'^ {0,3}(`{3,})[ \t\r]*$').firstMatch(lines[lastLineIndex]);
    if (closing != null && closing.group(1)!.length >= fenceLength) {
      end = lastLineIndex;
    }
  }

  // 代码行按开始围栏缩进统一左移
  final codeLines = lines.sublist(1, end).map((line) {
    var removed = 0;
    while (removed < indent && removed < line.length && line[removed] == ' ') {
      removed++;
    }
    return line.substring(removed);
  });

  return ParsedCodeFence(
    code: codeLines.join('\n'),
    language: opening.group(3)!.trim(),
  );
}

/// 把围栏源码渲染成代码块。
class MdCodeBlock extends StatelessWidget {
  const MdCodeBlock({super.key, required this.source});

  /// 含围栏的原始源码（节点 content 原样传入）。
  final String source;

  @override
  Widget build(BuildContext context) {
    final parsed = parseCodeFence(source);
    if (parsed.code.trim().isEmpty) {
      // 空代码块（流式刚开始只有 ```）：不占位，避免闪一个空框
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: md.MdCodeBlock(
        code: parsed.code,
        language: parsed.language.isEmpty ? null : parsed.language,
      ),
    );
  }
}