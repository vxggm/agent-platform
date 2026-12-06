// Markdown 块级节点渲染器 —— 移植自 Operit2 CanvasMarkdownNodeRenderer。
//
// 【真源】
//   Operit2-2.0.0-preview.44/.../common/markdown/CanvasMarkdownNodeRenderer.dart（863 行）
//
// 【职责划分（和真源一致）】
//   这个文件只做「块级布局」：
//     · 每个节点根据 type 决定用哪种容器（标题/段落/列表行/引用/代码/表格/公式/分割线/图片）
//     · 块内部的行内样式全部委托 md_inline.dart
//   行内样式的递归、嵌套支持都在 md_inline 里，这里不重复实现。
//
// 【移植改动（逐个说明）】
//   1. 配色全换 AColors：
//        textColor              → AColors.ink
//        Theme.textTheme.*      → 按 markdownHeaderFontSize / markdownBodyFontSize 自算
//        引用块底色/边框        → AColors.surfaceAlt / AColors.line
//        分割线                 → AColors.lineSoft
//   2. 打字机 / 淡入动画（2026-12-07 补齐真机制）：
//        Operit2 用 MarkdownTextReveal（自定义 RenderObject，按字符揭示）。
//        现在 1:1 接入（md_text_reveal.dart）：流式末节点走 animation 逐字揭示，
//        段落先按全文排版，绘制时 clip 出「已揭示字符 + 亚字符插值」，
//        光标精确落在当前 caret（跨行也准），200ms 一批推进。
//        不再用「整块蹦出 + 末尾挂光标」的简化版。
//   3. 公式：flutter_math_fork（不可用）→ katex（math_block.dart）
//   4. 代码块：Operit2 的 EnhancedCodeBlock 依赖 webview_all，
//        我们改用现有 code_highlight.dart（已有语法高亮，无 webview）。
//   5. 表格：Operit2 EnhancedTableBlock 依赖 Rust 的 splitMarkdownContent，
//        我们用自己的表格解析（md_table.dart，本目录内）。
//   6. xmlBlock：不实现（我们工具走 ToolPart）。
import 'package:flutter/material.dart';

import '../../../theme/theme_store.dart';
import '../math_block.dart';
import 'md_inline.dart';
import 'md_metrics.dart';
import 'md_node.dart';
import 'md_text_reveal.dart';
import 'md_code.dart';
import 'md_image.dart';
import 'md_table.dart';

/// 渲染一个 Markdown 块级节点。
class MdNodeView extends StatefulWidget {
  const MdNodeView({
    super.key,
    required this.node,
    required this.textColor,
    required this.isLastNode,
    this.onLinkClick,
  });

  final MarkdownNodeStable node;
  final Color textColor;
  final bool isLastNode;
  final void Function(String url)? onLinkClick;

  @override
  State<MdNodeView> createState() => _MdNodeViewState();
}

class _MdNodeViewState extends State<MdNodeView>
    with SingleTickerProviderStateMixin {
  /// 链接手势池（跨帧复用，dispose 在下面统一释放）。
  final MarkdownLinkGestureOwner _gestures = MarkdownLinkGestureOwner();

  // ---- 打字机（真源 CanvasMarkdownNodeRenderer._MarkdownTextState）----
  AnimationController? _controller;
  Animation<double>? _revealAnimation;
  int _targetLength = 0;

  static const Duration _streamRenderInterval = Duration(milliseconds: 200);

  /// 只有正在流式、且可打字的末节点才揭示（真源 _canTypewriteNode）。
  bool get _enableTypewriter =>
      widget.node.isStreaming &&
      widget.isLastNode &&
      _canTypewriteNode(widget.node.type) &&
      (widget.node.content.isNotEmpty || widget.node.children.isNotEmpty);

  @override
  void initState() {
    super.initState();
    _syncReveal(null);
  }

  @override
  void didUpdateWidget(covariant MdNodeView old) {
    super.didUpdateWidget(old);
    _syncReveal(old);
  }

  void _syncReveal(MdNodeView? old) {
    if (!_enableTypewriter) {
      _controller?.stop();
      _revealAnimation = null;
      return;
    }
    final target = _visibleLength(widget.node);
    final prev = _revealAnimation;
    final previousValue = prev != null
        ? prev.value
        : (old == null ? 0.0 : _visibleLength(old.node).toDouble());
    if (target < previousValue) {
      _controller?.stop();
      _targetLength = target;
      _revealAnimation = AlwaysStoppedAnimation<double>(target.toDouble());
      return;
    }
    if (prev != null && target == _targetLength) return;
    _targetLength = target;
    final ctrl = _controller ??= AnimationController(
      vsync: this,
      duration: _streamRenderInterval,
    );
    final current = previousValue.clamp(0, target).toDouble();
    _revealAnimation = Tween<double>(
      begin: current,
      end: target.toDouble(),
    ).animate(ctrl);
    ctrl.forward(from: 0);
  }

  @override
  void dispose() {
    _controller?.dispose();
    _gestures.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    final color = widget.textColor;
    final last = widget.isLastNode;

    // 空段落直接不占位（连续空行不该撑出一堆空白）
    if (node.type == MarkdownNodeType.plainText &&
        node.content.trim().isEmpty &&
        node.children.isEmpty) {
      return const SizedBox.shrink();
    }

    switch (node.type) {
      case MarkdownNodeType.codeBlock:
        return MdCodeBlock(source: node.content);

      case MarkdownNodeType.table:
        return MdTableBlock(
          source: node.content,
          textColor: color,
        );

      case MarkdownNodeType.blockLatex:
        return MdMathBlock(tex: node.content);

      case MarkdownNodeType.horizontalRule:
        return const MdHorizontalRule();

      case MarkdownNodeType.image:
        return MdImageBlock(
          markdown: node.content.trim(),
          textColor: color,
        );

      case MarkdownNodeType.blockQuote:
        // 【嵌套的正解】引用块把自己内部再解析成子节点，递归渲染。
        // 子节点由解析器填进 children，这里只负责「外面套一层引用样式」。
        return _QuoteBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < node.children.length; i++)
                MdNodeView(
                  node: node.children[i],
                  textColor: color,
                  isLastNode: i == node.children.length - 1,
                  onLinkClick: widget.onLinkClick,
                ),
            ],
          ),
        );

      case MarkdownNodeType.header:
        return _HeadingBlock(
          node: node,
          color: color,
          isLastNode: last,
          gestures: _gestures,
          reveal: _revealAnimation,
          onLinkClick: widget.onLinkClick,
        );

      case MarkdownNodeType.orderedList:
      case MarkdownNodeType.unorderedList:
      case MarkdownNodeType.footnoteDefinition:
        return _ListLine(
          node: node,
          color: color,
          isLastNode: last,
          gestures: _gestures,
          listType: node.type,
          reveal: _revealAnimation,
          onLinkClick: widget.onLinkClick,
        );

      case MarkdownNodeType.xmlBlock:
        // 不实现：工具调用走 ToolPart，已有独立 UI
        return const SizedBox.shrink();

      case MarkdownNodeType.htmlBreak:
        return const SizedBox(height: markdownParagraphBreakHeight);

      default:
        return _ParagraphBlock(
          node: node,
          color: color,
          isLastNode: last,
          gestures: _gestures,
          reveal: _revealAnimation,
          onLinkClick: widget.onLinkClick,
        );
    }
  }
}

// ============================================================
// 段落
// ============================================================

class _ParagraphBlock extends StatelessWidget {
  const _ParagraphBlock({
    required this.node,
    required this.color,
    required this.isLastNode,
    required this.gestures,
    this.reveal,
    this.onLinkClick,
  });

  final MarkdownNodeStable node;
  final Color color;
  final bool isLastNode;
  final MarkdownLinkGestureOwner gestures;
  final Animation<double>? reveal;
  final void Function(String url)? onLinkClick;

  @override
  Widget build(BuildContext context) {
    gestures.beginFrame();
    final InlineSpan span;
    try {
      span = node.children.isEmpty
          ? TextSpan(
              text: node.content,
              style: TextStyle(
                color: color,
                fontSize: markdownBodyFontSize(context),
                height: markdownLineHeight,
                letterSpacing: markdownLetterSpacing,
              ),
            )
          : buildMarkdownInlineSpan(
              context: context,
              children: node.children,
              textColor: color,
              gestures: gestures,
              baseStyle: TextStyle(
                fontSize: markdownBodyFontSize(context),
              ),
              onLinkClick: onLinkClick,
            );
    } finally {
      gestures.endFrame();
    }

    return Padding(
      padding: EdgeInsets.only(
        bottom: isLastNode ? 0 : markdownParagraphBottomPadding,
      ),
      child: wrapReveal(
        Text.rich(span, textHeightBehavior: const TextHeightBehavior()),
        reveal,
        node,
      ),
    );
  }
}

// ============================================================
// 标题
// ============================================================

class _HeadingBlock extends StatelessWidget {
  const _HeadingBlock({
    required this.node,
    required this.color,
    required this.isLastNode,
    required this.gestures,
    this.reveal,
    this.onLinkClick,
  });

  final MarkdownNodeStable node;
  final Color color;
  final bool isLastNode;
  final MarkdownLinkGestureOwner gestures;
  final Animation<double>? reveal;
  final void Function(String url)? onLinkClick;

  @override
  Widget build(BuildContext context) {
    final level = node.headerLevel ?? 1;
    final base = markdownBodyFontSize(context);
    final style = TextStyle(
      color: color,
      fontSize: markdownHeaderFontSize(level, base),
      fontWeight: FontWeight.w700,
      height: markdownLineHeight,
      letterSpacing: markdownLetterSpacing,
    );

    gestures.beginFrame();
    final InlineSpan span;
    try {
      span = node.children.isEmpty
          ? TextSpan(text: node.content, style: style)
          : buildMarkdownInlineSpan(
              context: context,
              children: node.children,
              textColor: color,
              gestures: gestures,
              baseStyle: style,
              onLinkClick: onLinkClick,
            );
    } finally {
      gestures.endFrame();
    }

    return Padding(
      padding: EdgeInsets.only(
        top: markdownHeaderTopPadding(level),
        bottom: isLastNode ? 0 : markdownHeaderBottomPadding(level),
      ),
      child: wrapReveal(
        Text.rich(span, textHeightBehavior: const TextHeightBehavior()),
        reveal,
        node,
      ),
    );
  }
}

// ============================================================
// 列表行
// ============================================================

class _ListLine extends StatelessWidget {
  const _ListLine({
    required this.node,
    required this.color,
    required this.isLastNode,
    required this.gestures,
    required this.listType,
    this.reveal,
    this.onLinkClick,
  });

  final MarkdownNodeStable node;
  final Color color;
  final bool isLastNode;
  final MarkdownLinkGestureOwner gestures;
  final MarkdownNodeType listType;
  final Animation<double>? reveal;
  final void Function(String url)? onLinkClick;

  @override
  Widget build(BuildContext context) {
    final base = markdownBodyFontSize(context);
    final style = TextStyle(
      color: color,
      fontSize: base,
      height: markdownLineHeight,
      letterSpacing: markdownLetterSpacing,
    );

    // 前缀里的空格数决定缩进：一个空格 8px，一个 tab 32px
    // （与 Operit2 完全一致，保证嵌套列表缩进对得上）
    var indent = 0.0;
    for (final code in node.sourcePrefix.codeUnits) {
      if (code == 0x20) {
        indent += 8;
      } else if (code == 0x09) {
        indent += 32;
      } else {
        break;
      }
    }

    gestures.beginFrame();
    final InlineSpan span;
    try {
      span = node.children.isEmpty
          ? TextSpan(text: node.content, style: style)
          : buildMarkdownInlineSpan(
              context: context,
              children: node.children,
              textColor: color,
              gestures: gestures,
              baseStyle: style,
              onLinkClick: onLinkClick,
            );
    } finally {
      gestures.endFrame();
    }

    final isUnordered = listType == MarkdownNodeType.unorderedList;

    return Padding(
      padding: EdgeInsets.only(
        left: indent,
        bottom: isLastNode ? 0 : markdownListItemBottomPadding,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isUnordered)
            Padding(
              padding: const EdgeInsets.only(top: 8, right: markdownBulletGap),
              child: Container(
                width: markdownBulletSize,
                height: markdownBulletSize,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .7),
                  shape: BoxShape.circle,
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: markdownOrderedGap),
              child: Text(
                // 脚注定义用 [n]，有序列表用 "1."
                listType == MarkdownNodeType.footnoteDefinition
                    ? '[${node.sourcePrefix}]'
                    : node.sourcePrefix.trim(),
                style: style,
                textHeightBehavior: const TextHeightBehavior(),
              ),
            ),
          Expanded(
            child: wrapReveal(
              Text.rich(span, textHeightBehavior: const TextHeightBehavior()),
              reveal,
              node,
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// 引用块外壳
// ============================================================

class _QuoteBox extends StatelessWidget {
  const _QuoteBox({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 真源：surfaceContainerHighest alpha .2 底 + primary alpha .15 边 2px
    // 我们：surfaceAlt 半透明底 + accent 半透明左边条（更贴近本项目视觉）
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt.withValues(alpha: .6),
        borderRadius: BorderRadius.circular(6),
        border: Border(
          left: BorderSide(
            width: 3,
            color: AColors.accent.withValues(alpha: .45),
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: child,
    );
  }
}

// ============================================================
// 分割线
// ============================================================

class MdHorizontalRule extends StatelessWidget {
  const MdHorizontalRule({super.key});

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 13,
      thickness: 1,
      color: AColors.lineSoft,
    );
  }
}

// ============================================================
// 打字机辅助（真源 StreamMarkdownRenderer.dart:685-694 + Canvas 163-174）
// ============================================================

/// 真源 _canTypewriteNode：只有文本类节点打字，代码块/表格/公式不打字。
bool _canTypewriteNode(MarkdownNodeType t) =>
    t == MarkdownNodeType.plainText ||
    t == MarkdownNodeType.header ||
    t == MarkdownNodeType.orderedList ||
    t == MarkdownNodeType.unorderedList ||
    t == MarkdownNodeType.footnoteDefinition;

/// 真源 _markdownVisibleLength：行内公式/脚注引用算 1 个字符，其余递归。
int _visibleLength(MarkdownNodeStable node) {
  if (node.children.isEmpty) return node.content.characters.length;
  var len = 0;
  for (final c in node.children) {
    len += (c.type == MarkdownNodeType.inlineLatex ||
            c.type == MarkdownNodeType.footnoteReference)
        ? 1
        : _visibleLength(c);
  }
  return len;
}

/// 段落的可见纯文本（供 RenderObject 算字符偏移/caret 定位）。
String _visibleText(MarkdownNodeStable node) {
  if (node.children.isEmpty) return node.content;
  final buf = StringBuffer();
  for (final c in node.children) {
    if (c.type == MarkdownNodeType.inlineLatex ||
        c.type == MarkdownNodeType.footnoteReference) {
      buf.write('\uFFFD'); // 公式/引用占一个可视字符
    } else {
      buf.write(_visibleText(c));
    }
  }
  return buf.toString();
}

/// 用打字机动画包住段落：animation 为 null（非流式/已完成）时返回原样。
Widget wrapReveal(Widget paragraph, Animation<double>? reveal,
    MarkdownNodeStable node) {
  final anim = reveal;
  if (anim == null) return paragraph;
  return MarkdownTextReveal(
    animation: anim,
    text: _visibleText(node),
    revealOffset: 0,
    nextRevealOffset: null,
    showCursor: true,
    paragraph: paragraph,
    cursor: const RevealCursor(),
  );
}