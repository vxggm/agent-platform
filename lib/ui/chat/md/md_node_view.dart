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
//   2. 打字机 / 淡入动画：
//        Operit2 用 MarkdownTextReveal（256 行自定义 RenderObject，按字符揭示）
//        我们先用「整块出现」+ 流式光标（stream_cursor.dart 已有），
//        后续要真打字机再单独立项 —— 那是独立复杂度，不混在这次移植里。
//   3. 公式：flutter_math_fork（不可用）→ katex（math_block.dart）
//   4. 代码块：Operit2 的 EnhancedCodeBlock 依赖 webview_all，
//        我们改用现有 code_highlight.dart（已有语法高亮，无 webview）。
//   5. 表格：Operit2 EnhancedTableBlock 依赖 Rust 的 splitMarkdownContent，
//        我们用自己的表格解析（md_table.dart，本目录内）。
//   6. xmlBlock：不实现（我们工具走 ToolPart）。
import 'package:flutter/material.dart';

import '../../../theme/theme_store.dart';
import '../math_block.dart';
import '../stream_cursor.dart';
import 'md_inline.dart';
import 'md_metrics.dart';
import 'md_node.dart';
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

class _MdNodeViewState extends State<MdNodeView> {
  /// 链接手势池（跨帧复用，dispose 在下面统一释放）。
  final MarkdownLinkGestureOwner _gestures = MarkdownLinkGestureOwner();

  @override
  void dispose() {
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
          onLinkClick: widget.onLinkClick,
          listType: node.type,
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
    this.onLinkClick,
  });

  final MarkdownNodeStable node;
  final Color color;
  final bool isLastNode;
  final MarkdownLinkGestureOwner gestures;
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
      child: _RevealCursor(
        streaming: node.isStreaming,
        child: Text.rich(
          span,
          textHeightBehavior: const TextHeightBehavior(),
        ),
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
    this.onLinkClick,
  });

  final MarkdownNodeStable node;
  final Color color;
  final bool isLastNode;
  final MarkdownLinkGestureOwner gestures;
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
      child: _RevealCursor(
        streaming: node.isStreaming,
        child: Text.rich(span, textHeightBehavior: const TextHeightBehavior()),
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
    this.onLinkClick,
  });

  final MarkdownNodeStable node;
  final Color color;
  final bool isLastNode;
  final MarkdownLinkGestureOwner gestures;
  final MarkdownNodeType listType;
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
            child: _RevealCursor(
              streaming: node.isStreaming,
              child: Text.rich(
                span,
                textHeightBehavior: const TextHeightBehavior(),
              ),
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
// 流式光标
// ============================================================

/// 流式时在块尾追加一个光标。
///
/// 【为什么不照抄 Operit2 的 MarkdownTextReveal】
///   那是个自绘 RenderObject，按「可见字符数」逐字揭示，256 行。
///   它解决的是「一次给全文也要有打字感」的问题。
///   我们的数据源本来就是逐 chunk 到的，本身就有打字感，
///   只需要在末尾给个光标即可（stream_cursor.dart 已有实现）。
class _RevealCursor extends StatelessWidget {
  const _RevealCursor({required this.streaming, required this.child});

  final bool streaming;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!streaming) return child;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: child),
        const StreamCursor(),
      ],
    );
  }
}