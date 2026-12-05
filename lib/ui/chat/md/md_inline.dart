// Markdown 行内样式 → TextSpan 树 —— 移植自 Operit2 MarkdownInlineSpannable。
//
// 【真源】
//   Operit2-2.0.0-preview.44/.../common/markdown/MarkdownInlineSpannable.dart
//
// 【这一层是「嵌套」真正落地的地方】
//   块级节点（段落/标题/列表项）只负责布局；文字本身的粗细、斜体、
//   删除线、链接、行内代码、行内公式全靠这里递归拼成 TextSpan 树。
//   因为 children 是递归的，所以「粗体里套链接」「斜体里套行内代码」
//   天然支持 —— 这正是我们原来平铺解析做不到的。
//
// 【移植改动（逐个说明）】
//   1. 配色：
//        Theme.colorScheme.primary      → AColors.accent
//        继承色 textColor               → AColors.ink
//        行内代码底色                   → 按 AColors.ink 亮度算 alpha
//   2. MarkdownFileScope（Rust 文件作用域）→ 删除。
//      链接一律走 url_launcher（项目已有依赖），不做本地文件相对路径解析。
//   3. MarkdownLink.openMarkdownFileLink → 换成 openMarkdownUrl（本文件内）
//   4. 行内公式：Operit2 用 flutter_math_fork，
//      **我们项目不能用**（它依赖的 RenderObjectWithLayoutCallbackMixin
//      在 Flutter 3.35+ 已被官方删除，任何版本都编不过）。
//      改用我们已验证可用的 katex（见 math_block.dart）。
//   5. 脚注引用：Operit2 用 MarkdownFootnoteReference，
//      我们暂不实现脚注 UI，降级为小号上标文字。
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../theme/theme_store.dart';
import '../math_block.dart';
import 'md_metrics.dart';
import 'md_node.dart';
import 'md_typeface.dart';

/// 把一组行内语义节点拼成可直接放进 Text.rich 的 TextSpan 树。
TextSpan buildMarkdownInlineSpan({
  required BuildContext context,
  required List<MarkdownNodeStable> children,
  required Color textColor,
  required MarkdownLinkGestureOwner gestures,
  TextStyle? baseStyle,
  void Function(String url)? onLinkClick,
}) {
  final style = TextStyle(
    color: textColor,
    height: markdownLineHeight,
    letterSpacing: markdownLetterSpacing,
  ).merge(baseStyle);

  return TextSpan(
    style: style,
    children: [
      for (final node in children)
        _inlineSpan(
          context,
          node,
          style,
          gestures,
          onLinkClick,
        ),
    ],
  );
}

InlineSpan _inlineSpan(
  BuildContext context,
  MarkdownNodeStable node,
  TextStyle inherited,
  MarkdownLinkGestureOwner gestures,
  void Function(String url)? onLinkClick, [
  String? linkUrl,
]) {
  // ---- 脚注引用：降级为小号上标文字 ----
  if (node.type == MarkdownNodeType.footnoteReference) {
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: Text(
          '[${node.content}]',
          style: inherited.copyWith(
            fontSize: (inherited.fontSize ?? markdownCodeFontSize) * 0.75,
            color: AColors.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  // ---- 行内公式：走 katex（不是 flutter_math_fork）----
  if (node.type == MarkdownNodeType.inlineLatex) {
    return MdInlineMath.spanOf(
      node.content,
      fontSize: inherited.fontSize,
    );
  }

  var style = inherited;
  switch (node.type) {
    case MarkdownNodeType.bold:
      style = style.copyWith(fontWeight: FontWeight.w700);
      break;
    case MarkdownNodeType.italic:
      style = style.copyWith(fontStyle: FontStyle.italic);
      break;
    case MarkdownNodeType.strikethrough:
      style = _decorate(style, TextDecoration.lineThrough);
      break;
    case MarkdownNodeType.underline:
      style = _decorate(style, TextDecoration.underline);
      break;
    case MarkdownNodeType.link:
      linkUrl = node.linkUrl;
      // 链接色统一走项目强调色（原来是 colorScheme.primary）
      style = _decorate(style, TextDecoration.underline).copyWith(
        color: AColors.accent,
        decorationColor: AColors.accent.withValues(alpha: 0.6),
      );
      break;
    case MarkdownNodeType.inlineCode:
      const fontSizeFactor = .9;
      final base = style.color ?? AColors.ink;
      style = style.apply(fontSizeFactor: fontSizeFactor).copyWith(
            // 缩小字号后要反向补偿行高，否则含行内代码的那一行会塌陷
            height: (style.height ?? markdownLineHeight) / fontSizeFactor,
            fontFamily: markdownCodeFontFamily,
            fontFamilyFallback: markdownCodeFontFamilyFallback,
            // 浅底深字配大一点 alpha，深底浅字配小一点
            backgroundColor: base.withValues(
              alpha: base.computeLuminance() > .5 ? .18 : .12,
            ),
          );
      break;
    default:
      break;
  }

  // ---- 有子节点 → 递归（这就是嵌套支持）----
  if (node.children.isNotEmpty) {
    return TextSpan(
      style: style,
      children: [
        for (final child in node.children)
          _inlineSpan(
            context,
            child,
            style,
            gestures,
            onLinkClick,
            linkUrl,
          ),
      ],
    );
  }

  return TextSpan(
    text: node.type == MarkdownNodeType.htmlBreak ? '\n' : node.content,
    style: style,
    recognizer: linkUrl == null
        ? null
        : gestures.recognizerFor(
            linkUrl,
            onLinkClick ?? openMarkdownUrl,
          ),
  );
}

TextStyle _decorate(TextStyle style, TextDecoration decoration) =>
    style.copyWith(
      decoration: TextDecoration.combine([
        if (style.decoration != null) style.decoration!,
        decoration,
      ]),
    );

/// 打开一个链接（http/https/mailto 走浏览器，其他协议静默忽略）。
///
/// 【为什么不用 Operit2 的 openMarkdownFileLink】
///   它要经 Rust 侧解析「消息所属目录 + 相对路径」，
///   我们消息里没有那套 file_base_path 元数据，硬接会全部失败。
///   统一交给系统，行为可预期。
Future<void> openMarkdownUrl(String url) async {
  final raw = url.trim();
  if (raw.isEmpty) return;
  final uri = Uri.tryParse(raw);
  if (uri == null) return;
  try {
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  } catch (_) {
    // 打不开就算了，不能让一条链接点崩整个气泡
  }
}

/// 一次 Text 构建所拥有的手势识别器池。
///
/// 【为什么要有池】
///   TextSpan 的 recognizer 必须由调用方持有并 dispose，
///   否则每帧新建 = 内存泄漏 + 点击失效。
///   Operit2 的做法是按「构建顺序」复用上一帧的实例，
///   多出来的（这帧没用到的）在 endFrame 里释放。
class MarkdownLinkGestureOwner {
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];
  var _count = 0;

  /// 开始新一帧构建。
  void beginFrame() {
    _count = 0;
  }

  /// 取本次构建的第 N 个链接的识别器（复用旧实例）。
  TapGestureRecognizer? recognizerFor(
    String url,
    void Function(String url)? onLinkClick,
  ) {
    final destination = url.trim();
    if (destination.isEmpty) return null;

    void openLink() {
      if (onLinkClick != null) {
        onLinkClick(destination);
      } else {
        openMarkdownUrl(destination);
      }
    }

    if (_count < _recognizers.length) {
      final recognizer = _recognizers[_count];
      recognizer.onTap = openLink;
      _count++;
      return recognizer;
    }
    final recognizer = TapGestureRecognizer()..onTap = openLink;
    _recognizers.add(recognizer);
    _count++;
    return recognizer;
  }

  /// 释放这一帧没被用到的识别器。
  void endFrame() {
    while (_recognizers.length > _count) {
      _recognizers.removeLast().dispose();
    }
  }

  /// 释放全部。
  void dispose() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
    _count = 0;
  }
}