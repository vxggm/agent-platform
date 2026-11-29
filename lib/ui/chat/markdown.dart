// Markdown 渲染，平移自 Android 侧 ui/AgentMarkdown.kt。
//
// 【这是对话页的「字体样式」核心，一个都不能漏】
//   标题 H1–H6、正文、粗体、斜体、删除线、链接、行内代码、
//   无序列表、有序列表、任务列表、引用、分割线、代码块（含语言标签 + 行号 + 横向滚动）、
//   表格（含对齐 + 斑马纹 + 横向滚动）、图片。
//
// 【逐项对齐的原值】——全部来自 AgentMarkdown.kt 实测：
//   标题缩放   HeadingScales = [1.5, 1.375, 1.25, 1.125, 1.0, 0.875]
//   标题行高   fontSize × scale × 1.25
//   标题字重   Bold（700）
//   块间距     12dp
//   行内代码   主色 + 等宽 + 0.9em
//   链接       主色 + 下划线
//   引用竖线   outlineVariant（= palette.lineSoft）
//   分割线     outlineVariant
//   代码块底   surfaceContainerHigh（= palette.surfaceAlt）
//   代码块内边距 12dp，元素间距 8dp
//   语言标签   12sp / 行高 12sp / 等宽 / 50% 透明
//   代码行号   等宽 / 40% 透明 / 按最大行号右补齐
//   代码字体特性 关闭 calt / liga / clig（否则 -> 会被连字成箭头）
//   表格       1dp 描边 + shapes.small 圆角，表头 SemiBold（600）
//   图片       圆角 8dp
//
// 【为什么不用 flutter_markdown 的默认样式】
//   默认样式和我们的色板完全不搭（它用 Material 的 onSurface 系），
//   而且表格 / 行号 / 语言标签这些细节它给不了。所以这里用 flutter_markdown
//   的 builder 把每种节点全部接管，样式表自己写。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/theme_store.dart';

/// 等宽字体族。Android 侧用 AgentMono（Roboto Mono 类），
/// Flutter 侧按平台给最接近的系统等宽：
///   iOS/macOS → Menlo；Android → monospace；桌面 → Consolas/Courier。
const List<String> kMonoFallback = <String>[
  'Menlo',
  'Consolas',
  'Roboto Mono',
  'Courier New',
  'monospace',
];

const TextStyle kMonoBase = TextStyle(
  fontFamilyFallback: kMonoFallback,
  // 关掉连字：Compose 侧写的是 "'calt' 0, 'liga' 0, 'clig' 0"，
  // 目的是让 -&gt; 和 =&gt; 保持原样，不被连字成一个箭头。
  fontFeatures: <FontFeature>[
    FontFeature.disable('calt'),
    FontFeature.disable('liga'),
    FontFeature.disable('clig'),
  ],
);

/// 标题缩放表，与 Kotlin HeadingScales 一字不差。
const List<double> kHeadingScales = <double>[
  1.5, // H1
  1.375, // H2
  1.25, // H3
  1.125, // H4
  1.0, // H5
  0.875, // H6
];

/// 块间距 12dp。
const double kBlockSpacing = 12;

/// 正文字号 / 行高（对话气泡内正文 15sp，行高 1.45 倍）。
const double kBodyFontSize = 15;
const double kBodyHeightFactor = 1.45;

/// 生成某一级标题的 TextStyle。
/// 对应 AgentMarkdown.kt:201-215：
///   fontSize = base * scale
///   lineHeight = base * scale * 1.25
///   fontWeight = Bold
TextStyle headingStyle(int level) {
  final scale = kHeadingScales[(level - 1).clamp(0, 5)];
  final size = kBodyFontSize * scale;
  return TextStyle(
    fontSize: size,
    height: (size * 1.25) / size, // 等价于 lineHeight = size * 1.25
    fontWeight: FontWeight.bold,
    color: AColors.ink,
  );
}

/// 正文样式。
TextStyle get bodyStyle => TextStyle(
      fontSize: kBodyFontSize,
      height: kBodyHeightFactor,
      color: AColors.ink,
    );

/// 行内代码样式：主色 + 等宽 + 0.9em + 淡底 + 小圆角。
TextStyle get inlineCodeStyle {
  final size = kBodyFontSize * 0.9;
  return kMonoBase.copyWith(
    fontSize: size,
    color: AColors.accent,
    backgroundColor: AColors.inlineCodeBg,
  );
}

/// 链接样式：主色 + 下划线。
TextStyle get linkStyle => TextStyle(
      fontSize: kBodyFontSize,
      height: kBodyHeightFactor,
      color: AColors.accent,
      decoration: TextDecoration.underline,
      decorationColor: AColors.accent,
    );

/// 引用块样式：灰字 + 左侧竖线（竖线由组件画，不靠样式）。
TextStyle get quoteStyle => TextStyle(
      fontSize: kBodyFontSize,
      height: kBodyHeightFactor,
      color: AColors.muted,
    );

/// 表格单元格文字。
TextStyle get tableCellStyle => TextStyle(
      fontSize: kBodyFontSize - 1,
      height: 1.35,
      color: AColors.ink,
    );

/// 表格表头文字（SemiBold 600）。
TextStyle get tableHeaderStyle => tableCellStyle.copyWith(
      fontWeight: FontWeight.w600,
      color: AColors.ink,
    );

/// 代码块文字。
/// 颜色取 ink（= Compose 的 onSurface 默认色），
/// **不是** codeFg —— Android 侧代码块用的是
/// `MaterialTheme.typography.bodySmall.copy(fontFamily = AgentMono)`，
/// 正文色，底色是 surfaceContainerHigh（浅底深字）。
TextStyle get codeBlockStyle => kMonoBase.copyWith(
      fontSize: kBodyFontSize - 2,
      height: 1.5,
      color: AColors.ink,
    );

/// 代码块语言标签。
TextStyle get codeLangStyle => kMonoBase.copyWith(
      fontSize: 12,
      height: 1,
      color: AColors.muted.withValues(alpha: 0.5),
    );

/// 代码行号。
TextStyle get codeLineNoStyle => kMonoBase.copyWith(
      fontSize: kBodyFontSize - 2,
      height: 1.5,
      color: AColors.muted.withValues(alpha: 0.4),
    );

// ============================================================
// 组件
// ============================================================

/// 引用块：左侧 3dp 竖线 + 内容缩进 10dp。
/// 对应 AgentMarkdown.kt 的 quoteColor = outlineVariant。
class MdQuote extends StatelessWidget {
  const MdQuote({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: AColors.lineSoft, width: 3),
        ),
      ),
      padding: const EdgeInsets.only(left: 10),
      child: DefaultTextStyle.merge(style: quoteStyle, child: child),
    );
  }
}

/// 分割线。
class MdDivider extends StatelessWidget {
  const MdDivider({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: kBlockSpacing / 2),
      child: Container(height: 1, color: AColors.lineSoft),
    );
  }
}

/// 代码块：圆角容器 + 左上语言标签 + 右侧复制按钮 + 可选行号 + 横向滚动。
///
/// 对齐 AgentMarkdown.kt 的 CodeBlock：
///   · 底色 surfaceContainerHigh（= surfaceAlt）
///   · 内边距 12dp，元素间距 8dp
///   · 语言标签 12sp / 等宽 / 50% 透明
///   · 行号等宽 / 40% 透明 / 按最宽行号右补齐
///   · softWrap = false（绝不软换行，靠横向滚动）
class MdCodeBlock extends StatefulWidget {
  const MdCodeBlock({
    super.key,
    required this.code,
    this.language,
    this.showLineNumbers = true,
  });

  final String code;
  final String? language;
  final bool showLineNumbers;

  @override
  State<MdCodeBlock> createState() => _MdCodeBlockState();
}

class _MdCodeBlockState extends State<MdCodeBlock> {
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    // 末尾多余空行去掉，避免代码块底部撑出空白
    final raw = widget.code.replaceAll(RegExp(r'\n+$'), '');
    final lines = raw.split('\n');
    final lineNoWidth = lines.length.toString().length;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        // 底色取 surfaceAlt（= Compose 的 surfaceContainerHigh），浅底深字。
        // 不是 codeBg —— codeBg/codeFg 是我们自己的深色代码主题，
        // Android 侧对话里的代码块没用它。
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 顶栏：语言标签 + 复制按钮
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
            child: Row(
              children: [
                if (widget.language != null && widget.language!.trim().isNotEmpty)
                  Text(widget.language!.trim().toUpperCase(),
                      style: codeLangStyle),
                const Spacer(),
                InkResponse(
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: raw));
                    if (!mounted) return;
                    setState(() => _copied = true);
                    await Future<void>.delayed(
                        const Duration(milliseconds: 1200));
                    if (mounted) setState(() => _copied = false);
                  },
                  radius: 14,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      _copied ? Icons.check : Icons.copy_outlined,
                      size: 14,
                      color: AColors.muted.withValues(alpha: 0.7),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 代码本体：横向滚动，禁软换行
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.showLineNumbers && lines.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < lines.length; i++)
                            Text(
                              (i + 1).toString().padLeft(lineNoWidth, ' '),
                              style: codeLineNoStyle,
                              softWrap: false,
                            ),
                        ],
                      ),
                    ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final line in lines)
                        Text(
                          line.isEmpty ? ' ' : line,
                          // 语言标签已知时不做高亮（避免引第二个高亮库），
                          // 与 Android 侧「高亮失败回退纯等宽」的行为一致。
                          style: codeBlockStyle,
                          softWrap: false,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 表格。对齐 AgentMarkdown.kt 的 Table：
///   · 外框 1dp outlineVariant（lineSoft）
///   · 圆角 shapes.small（这里取 8dp）
///   · 表头 SemiBold
///   · 单元格间 1dp 细分隔线
///   · 整表横向滚动（列多时不挤成一团）
///   · 支持列对齐（left / center / right）
class MdTable extends StatelessWidget {
  const MdTable({
    super.key,
    required this.headers,
    required this.rows,
    this.alignments = const [],
  });

  final List<String> headers;
  final List<List<String>> rows;

  /// 每列对齐方式，缺省 left。
  final List<TextAlign> alignments;

  TextAlign _align(int col) =>
      col < alignments.length ? alignments[col] : TextAlign.left;

  @override
  Widget build(BuildContext context) {
    final cols = headers.length;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: AColors.lineSoft, width: 1),
            borderRadius: BorderRadius.circular(8),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 表头
              Container(
                color: AColors.surfaceAlt,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var c = 0; c < cols; c++)
                      _cell(
                        headers[c],
                        tableHeaderStyle,
                        c == cols - 1,
                        _align(c),
                      ),
                  ],
                ),
              ),
              // 数据行（斑马纹）
              for (var r = 0; r < rows.length; r++)
                Container(
                  decoration: BoxDecoration(
                    color: r.isOdd
                        ? AColors.surfaceAlt.withValues(alpha: 0.5)
                        : Colors.transparent,
                    border: Border(
                      top: BorderSide(color: AColors.lineSoft, width: 1),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var c = 0; c < cols; c++)
                        _cell(
                          c < rows[r].length ? rows[r][c] : '',
                          tableCellStyle,
                          c == cols - 1,
                          _align(c),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cell(String text, TextStyle style, bool isLast, TextAlign align) {
    return Container(
      constraints: const BoxConstraints(minWidth: 72, maxWidth: 260),
      decoration: isLast
          ? null
          : BoxDecoration(
              border: Border(
                right: BorderSide(color: AColors.lineSoft, width: 1),
              ),
            ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Text(
        text,
        style: style,
        textAlign: align,
        softWrap: true,
      ),
    );
  }
}

/// 列表项前面的小圆点（无序列表）。
class MdBullet extends StatelessWidget {
  const MdBullet({super.key, this.ordered = false, this.index, this.marker});

  final bool ordered;
  final int? index;
  final String? marker;

  @override
  Widget build(BuildContext context) {
    // 有序列表用「N.」，无序列表用圆点；markerColor = 主色。
    final text = marker ??
        (ordered ? '${index ?? 1}.' : '•');
    return SizedBox(
      width: 20,
      child: Text(
        text,
        style: TextStyle(
          fontSize: kBodyFontSize,
          height: kBodyHeightFactor,
          color: AColors.accent,
        ),
      ),
    );
  }
}

/// 任务列表的复选框。
class MdTaskBox extends StatelessWidget {
  const MdTaskBox({super.key, required this.checked});

  final bool checked;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Icon(
        checked ? Icons.check_box : Icons.check_box_outline_blank,
        size: 16,
        color: checked ? AColors.accent : AColors.muted,
      ),
    );
  }
}

/// 图片：圆角 8dp，最小宽 120dp（对齐 AgentMarkdown.kt 的
/// clip(RoundedCornerShape(8.dp)) + widthIn(min = 120.dp)）。
class MdImage extends StatelessWidget {
  const MdImage({super.key, required this.provider, this.alt});

  final ImageProvider provider;
  final String? alt;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 120),
          child: Image(image: provider, semanticLabel: alt, fit: BoxFit.contain),
        ),
      ),
    );
  }
}