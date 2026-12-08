// 代码块渲染 —— 严格对齐 Operit2 preview.49 的 EnhancedCodeBlock。
//
// 【真源】reference/Operit2-2.0.0-preview.49/apps/flutter/app/lib/ui/common/markdown/
//   EnhancedCodeBlock.dart + CanvasMonospaceCodeBlockBody.dart
//
// 【二代的结构（照搬）】
//   · 深色底容器 + 24dp 工具栏（语言名 + wrap + copy 图标按钮）
//   · 代码正文限高 420 + ListView 行号栏 + 语法高亮
//   · autoWrapEnabled 开关：等宽列宽计算，不换行时横向滚动
//
// 【我们的改动（主人要求）】
//   · 颜色全部换成 AColors（codeBg/codeFg/codeMuted + CodePalette.of()），
//     深浅模式自动适配 —— 不硬编码二代的 #1E1E1E。
//   · mermaid/html 的 webview 预览不搬（webview_all 太重，且用不到）。
//   · 二代用 StaticSelectionContainerDelegate 自定义选区；我们用 Flutter
//     原生 SelectionArea（行为略简，但选择复制可用）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../theme/theme_store.dart';
import '../code_highlight.dart';
import 'md_typeface.dart';

/// 解析结果：去掉围栏后的纯代码 + 语言标识。
class ParsedCodeFence {
  const ParsedCodeFence({required this.code, required this.language});
  final String code;
  final String language;
}

/// 从完整的围栏源码里剥出代码和语言（照二代 _parseCodeBlock）。
ParsedCodeFence parseCodeFence(String source) {
  final lines = source.replaceAll('\r\n', '\n').split('\n');
  if (lines.isEmpty) return const ParsedCodeFence(code: '', language: '');

  final opening = RegExp(r'^( {0,3})(`{3,})([^`]*)$').firstMatch(lines.first);
  if (opening == null) {
    return ParsedCodeFence(code: source, language: '');
  }
  final indent = opening.group(1)!.length;
  final fenceLength = opening.group(2)!.length;

  var end = lines.length;
  final lastLineIndex = lines.last.isEmpty ? lines.length - 2 : lines.length - 1;
  if (lastLineIndex >= 1) {
    final closing =
        RegExp(r'^ {0,3}(`{3,})[ \t\r]*$').firstMatch(lines[lastLineIndex]);
    if (closing != null && closing.group(1)!.length >= fenceLength) {
      end = lastLineIndex;
    }
  }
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

/// 二代 EnhancedCodeBlock 结构的代码块，颜色跟随 AColors（深浅模式自适应）。
class MdCodeBlock extends StatefulWidget {
  /// 两种入口都支持：
  ///   · MdView 路径传 `source`（带围栏整段，自己 parseCodeFence）
  ///   · MarkdownBody 路径传 `code` + `language`（已剥好的纯代码）
  const MdCodeBlock({
    super.key,
    this.source,
    this.code,
    this.language,
  });

  /// 含围栏的原始源码（节点 content 原样传入）。
  final String? source;

  /// 已剥好的纯代码（MarkdownBody 路径）。
  final String? code;

  /// 语言标识（MarkdownBody 路径；source 路径从围栏首行读）。
  final String? language;

  @override
  State<MdCodeBlock> createState() => _MdCodeBlockState();
}

class _MdCodeBlockState extends State<MdCodeBlock> {
  bool _autoWrap = true; // 二代默认 autoWrapEnabled = true
  bool _copied = false;
  Timer? _copyTimer;

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy(String code) async {
    try {
      await Clipboard.setData(ClipboardData(text: code));
    } on PlatformException {
      return;
    }
    if (!mounted) return;
    _copyTimer?.cancel();
    setState(() => _copied = true);
    _copyTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    // source 路径（MdView）：剥围栏；code 路径（MarkdownBody）：直接用。
    final parsed = (widget.source != null && widget.source!.isNotEmpty)
        ? parseCodeFence(widget.source!)
        : ParsedCodeFence(
            code: widget.code ?? '',
            language: widget.language ?? '',
          );
    if (parsed.code.trim().isEmpty) {
      // 空代码块（流式刚开始只有 ```）：不占位，避免闪一个空框
      return const SizedBox.shrink();
    }

    final tokenLines = CodeHighlighter.highlight(parsed.code, parsed.language);
    // 代码块底色 codeBg 永远是深色（浅/深模式都是深底），所以高亮色用固定
    // 浅色系（照二代 VSCode 色），不跟 AColors.ink —— 否则浅色模式下黑字落深底看不清。
    final palette = _codePalette();
    final baseStyle = markdownCodeTextStyle(color: AColors.codeFg);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 2),
      decoration: BoxDecoration(
        color: AColors.codeBg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AColors.lineSoft, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // ---- 24dp 工具栏：语言名 + wrap + copy（二代同款）----
          MediaQuery.withNoTextScaling(
            child: Container(
              height: 24,
              width: double.infinity,
              decoration: BoxDecoration(
                color: AColors.surfaceAlt,
                border: Border(
                  bottom: BorderSide(color: AColors.lineSoft, width: 0.5),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  Expanded(
                    child: parsed.language.isEmpty
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: Text(
                              parsed.language,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: markdownCodeTextStyle(
                                color: AColors.codeMuted,
                                fontSize: 11,
                              ),
                            ),
                          ),
                  ),
                  // wrap 开关：二代 wrapText 图标（用 Icons.wrap_text 等价）
                  _toolButton(
                    icon: _autoWrap ? Icons.wrap_text : Icons.straighten,
                    color: _autoWrap ? AColors.codeMuted : AColors.accent,
                    tooltip: _autoWrap ? '关闭自动换行' : '开启自动换行',
                    onTap: () => setState(() => _autoWrap = !_autoWrap),
                  ),
                  const SizedBox(width: 2),
                  // copy：二代 copy/check 图标
                  _toolButton(
                    icon: _copied ? Icons.check : Icons.copy_outlined,
                    color: _copied ? AColors.success : AColors.codeMuted,
                    tooltip: '复制代码',
                    onTap: () => _copy(parsed.code),
                  ),
                ],
              ),
            ),
          ),
          // ---- 代码正文：限高 420 + 行号 + 高亮（二代同款）----
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            // 永远纵向滚（代码行数多时限高滚动）；长行横向滚动交给每行自己处理。
            child: SingleChildScrollView(
              scrollDirection: Axis.vertical,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 行号栏（二代 gutter，独立于选区）
                    SelectionContainer.disabled(
                      child: Container(
                        padding: const EdgeInsets.only(left: 8, right: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < tokenLines.length; i++)
                              Text(
                                '${i + 1}',
                                style: markdownCodeTextStyle(
                                  color: AColors.codeMuted,
                                ).copyWith(
                                  fontFeatures: const <FontFeature>[
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    // 代码行（逐行 RichText，语法高亮）
                    // wrap 开：Expanded 撑满可用宽 + 软换行；
                    // wrap 关：普通列（不软换），由外层横向滚动兜住长行。
                    (_autoWrap
                            ? Expanded(child: _codeColumn(tokenLines, baseStyle, palette))
                            : _codeColumn(tokenLines, baseStyle, palette)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 代码高亮配色：固定浅色系（照二代 EnhancedCodeBlock 的 VSCode 色）。
  /// codeBg 永远深色，所以这些色不随明暗主题变，保证可读性。
  CodePalette _codePalette() => const CodePalette(
        plain: Color(0xFFD4D4D4),
        keyword: Color(0xFF569CD6),
        string: Color(0xFFCE9178),
        number: Color(0xFFB5CEA8),
        comment: Color(0xFF6A9955),
        func: Color(0xFFDCDCAA),
        type: Color(0xFF4EC9B0),
        operator: Color(0xFFD4D4D4),
        punct: Color(0xFFD4D4D4),
        literal: Color(0xFF569CD6),
        annotation: Color(0xFFC586C0),
        variable: Color(0xFF9CDCFE),
      );

  Widget _codeColumn(
    List<List<CodeToken>> tokenLines,
    TextStyle baseStyle,
    CodePalette palette,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final tokens in tokenLines)
          _autoWrap
              ? Text.rich(
                  TextSpan(
                    children: CodeHighlighter.spansOf(tokens, baseStyle, palette),
                  ),
                  style: baseStyle,
                  softWrap: true,
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Text.rich(
                    TextSpan(
                      children:
                          CodeHighlighter.spansOf(tokens, baseStyle, palette),
                    ),
                    style: baseStyle,
                    softWrap: false,
                  ),
                ),
      ],
    );
  }

  Widget _toolButton({
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Icon(icon, size: 14, color: color),
      ),
    );
  }
}