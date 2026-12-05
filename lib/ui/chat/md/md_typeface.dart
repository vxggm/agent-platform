// Markdown 渲染基础样式 —— 移植自 Operit2 的 MarkdownCodeTypeface。
//
// 【真源】
//   Operit2-2.0.0-preview.44/.../common/markdown/MarkdownCodeTypeface.dart
//
// 【移植改动】
//   · 配色从 Theme.colorScheme 换成 AColors（本项目主题）
//   · 字号接到我们的 kBodyFontSize 体系，主题字号缩放会跟着走
//
// 【为什么保留 fontFamilyFallback 这么长的候选列表】
//   安卓各厂商 ROM 自带等宽字体不同：小米有 Roboto Mono、三星有 Cascadia、
//   部分机型只有 monospace 别名。给一串 fallback 让系统按顺序找，
//   代码块才不会在有的机器上退化成比例字体（对齐全乱）。
import 'package:flutter/material.dart';

import '../../../theme/theme_store.dart';
import 'md_metrics.dart';

const String markdownCodeFontFamily = 'monospace';

const List<String> markdownCodeFontFamilyFallback = <String>[
  'JetBrains Mono',
  'Cascadia Mono',
  'Consolas',
  'SF Mono',
  'Menlo',
  'Roboto Mono',
  'monospace',
];

/// 代码块 / 行内代码的统一字体样式。
TextStyle markdownCodeTextStyle({Color? color, double? fontSize}) {
  return TextStyle(
    color: color ?? AColors.codeFg,
    fontFamily: markdownCodeFontFamily,
    fontFamilyFallback: markdownCodeFontFamilyFallback,
    fontSize: fontSize ?? markdownCodeFontSize,
    height: 1.4,
  );
}