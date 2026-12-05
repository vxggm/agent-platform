// Markdown 排版度量常量 —— 从 Operit2 的渲染器里抽出来的共用数值。
//
// 【真源（分散在多个文件，这里集中）】
//   StreamMarkdownRenderer.dart:
//     _markdownParagraphBreakHeight      = 4
//     _markdownParagraphBottomPadding    = 6
//     _markdownListItemBottomPadding     = 2
//     markdownLineHeight                 = 1.5（见下方说明）
//     markdownLetterSpacing              = 0
//   CanvasMarkdownNodeRenderer.dart:
//     列表无序圆点 4x4，右侧间距 8
//     列表有序前缀右侧间距 4
//     标题上边距 12/10/8/6，下边距 4/4/2/2/2
//     引用块圆角 4，边框宽 2，内边距 4
//   MarkdownTextReveal.dart:
//     打字机每 200ms 一批（_streamRenderInterval）
//     节点淡入 800ms（_nodeFadeInDuration）
//
// 【为什么集中成一份常量】
//   Operit2 里这些数值散落在各文件顶部。我们移植时如果各处照抄，
//   将来调一次行距要改七八个地方，必然改漏。集中后只有一个真源。
import 'package:flutter/material.dart';

/// 正文行高倍数（Operit2 markdownLineHeight 的取值）。
const double markdownLineHeight = 1.5;

/// 正文字间距（Operit2 markdownLetterSpacing 的取值）。
const double markdownLetterSpacing = 0;

/// 段落之间的额外空隙。
const double markdownParagraphBreakHeight = 4;

/// 段落底部内边距（非末尾节点）。
const double markdownParagraphBottomPadding = 6;

/// 列表项底部内边距（非末尾节点）。
const double markdownListItemBottomPadding = 2;

/// 无序列表圆点直径。
const double markdownBulletSize = 4;

/// 无序列表圆点与文字的间距。
const double markdownBulletGap = 8;

/// 有序列表序号与文字的间距。
const double markdownOrderedGap = 4;

/// 流式渲染节流间隔（Operit2 `_streamRenderInterval`）。
///
/// 【为什么是 200ms】
///   chunk 到达频率可达每 16ms 一次。每次都 setState 会让整棵节点树
///   重建，长回答直接掉帧。200ms 一批 = 每秒 5 次，肉眼连续，
///   重建次数下降一个数量级。
const Duration markdownStreamRenderInterval = Duration(milliseconds: 200);

/// 新节点淡入时长（Operit2 `_nodeFadeInDuration`）。
const Duration markdownNodeFadeInDuration = Duration(milliseconds: 800);

/// 正文字号（跟随主题）。
double markdownBodyFontSize(BuildContext context) {
  final base = Theme.of(context).textTheme.bodyMedium?.fontSize;
  return base ?? 15;
}

/// 代码块字号。
const double markdownCodeFontSize = 12.5;

/// 标题上边距（按级别）。
double markdownHeaderTopPadding(int level) {
  return switch (level) {
    1 => 12,
    2 => 10,
    3 => 8,
    _ => 6,
  };
}

/// 标题下边距（按级别）。
double markdownHeaderBottomPadding(int level) {
  return switch (level) {
    1 || 2 => 4,
    _ => 2,
  };
}

/// 标题字号（按级别，乘在正文基准上）。
///
/// Operit2 用 Material 的 headlineMedium/headlineSmall/titleLarge...，
/// 我们项目没有那套 typography，按 Material3 默认比例换算：
///   headlineMedium 28 / headlineSmall 24 / titleLarge 22
///   titleMedium 16 / titleSmall 14 / bodyMedium 14
/// 再统一乘 0.85 贴近我们偏紧的正文密度。
double markdownHeaderFontSize(int level, double base) {
  final ratio = switch (level) {
    1 => 1.86,
    2 => 1.60,
    3 => 1.47,
    4 => 1.20,
    5 => 1.07,
    _ => 1.0,
  };
  return base * ratio;
}