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
import 'code_highlight.dart';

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
  bool _collapsed = false;

  /// 超过这个行数默认折叠（避免长代码把一整屏对话顶走）。
  static const _collapseThreshold = 28;

  @override
  void initState() {
    super.initState();
    final n = widget.code.split('\n').length;
    _collapsed = n > _collapseThreshold;
  }

  @override
  Widget build(BuildContext context) {
    // 末尾多余空行去掉，避免代码块底部撑出空白
    final raw = widget.code.replaceAll(RegExp(r'\n+$'), '');
    final tokenLines = CodeHighlighter.highlight(raw, widget.language);
    final palette = CodePalette.of();
    final lineCount = tokenLines.length;
    final lineNoWidth = lineCount.toString().length;

    // 折叠时只画前 N 行
    final visible = _collapsed
        ? tokenLines.take(_collapseThreshold).toList()
        : tokenLines;

    final hasLang =
        widget.language != null && widget.language!.trim().isNotEmpty;
    final known = CodeLangs.forName(widget.language) != null;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AColors.lineSoft, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // ---------------- 顶栏：语言徽标 + 折叠开关 + 复制 ----------------
          Container(
            padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: AColors.lineSoft, width: 1),
              ),
            ),
            child: Row(
              children: [
                if (hasLang)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      // 认识的语言给一点主色暗示，不认识的保持中性
                      color: known
                          ? AColors.accent.withValues(alpha: 0.12)
                          : AColors.surface,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      widget.language!.trim().toUpperCase(),
                      style: kMonoBase.copyWith(
                        fontSize: 10,
                        height: 1.25,
                        fontWeight: FontWeight.w600,
                        color: known ? AColors.accent : AColors.muted,
                      ),
                    ),
                  ),
                if (!hasLang) const Spacer(),
                if (hasLang) const Spacer(),
                // 行数提示
                Text(
                  '$lineCount 行',
                  style: kMonoBase.copyWith(
                    fontSize: 10,
                    color: AColors.muted.withValues(alpha: 0.55),
                  ),
                ),
                if (lineCount > _collapseThreshold) ...[
                  const SizedBox(width: 6),
                  InkResponse(
                    onTap: () => setState(() => _collapsed = !_collapsed),
                    radius: 14,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        _collapsed
                            ? Icons.unfold_more
                            : Icons.unfold_less,
                        size: 14,
                        color: AColors.muted.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                ],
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
                      color: _copied
                          ? AColors.success
                          : AColors.muted.withValues(alpha: 0.75),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // ---------------- 代码本体（折叠/展开带尺寸动画） ----------------
          // 【为什么用 AnimatedSize】
          //   行数变化只是 Column 内容变多/变少，容器尺寸瞬时跳变，
          //   看上去「啪一下出现」。AnimatedSize 对尺寸做插值，
          //   与思考区 _ReasoningBlock 的 260ms 同一套手感，
          //   全 App 展开/收起统一。
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 8, 12, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 行号栏：右侧 1dp 竖线，弱化成背景的一部分
                    if (widget.showLineNumbers && lineCount > 1) ...[
                      Container(
                        padding: const EdgeInsets.only(left: 10, right: 10),
                        decoration: BoxDecoration(
                          border: Border(
                            right: BorderSide(
                              color: AColors.lineSoft,
                              width: 1,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < visible.length; i++)
                              Text(
                                '${i + 1}',
                                style: codeLineNoStyle,
                                softWrap: false,
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    // 代码行：逐行 RichText，带语法高亮
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final tokens in visible)
                          Text.rich(
                            TextSpan(
                              children: CodeHighlighter.spansOf(
                                tokens,
                                codeBlockStyle,
                                palette,
                              ),
                            ),
                            // 空行也要占一行高度，否则行号会错位
                            style: codeBlockStyle,
                            softWrap: false,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          // ---------------- 折叠时的展开按钮 ----------------
          if (_collapsed)
            InkWell(
              onTap: () => setState(() => _collapsed = false),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: AColors.lineSoft, width: 1),
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  '展开全部 ${lineCount - _collapseThreshold} 行',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: AColors.accent,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 表格。
///
/// 【为什么重写：上一版「一渲染就卡死黑屏」】
///   旧实现是 Column + Row 手搓网格，每个 cell 用
///   `BoxConstraints(minWidth: 72, maxWidth: 260)` 硬夹。
///   问题在于：整表套在横向 SingleChildScrollView 里 → 横向约束是无穷大，
///   而 cell 内部又是「自带最大宽 260 的 Text」，列宽要靠每行自己算，
///   行与行之间算出来的宽不一致，Flutter 在 intrinsic 阶段反复回溯，
///   列数一多（AI 写的表格通常 4~6 列）就直接把 UI 线程拖死。
///
///   现方案（Operit 2.0 验证过的做法）：
///     · 用 Flutter 官方 `Table` 组件，列宽由 `IntrinsicColumnWidth` 统一分发，
///       所有行共享同一套列宽，不存在行间不一致；
///     · 自写 `_MdColumnWidth` 把「min(内容宽, 320)」作为列宽，
///       既不让长句把列撑爆，也不让短内容塌成一条；
///     · 横向滚动交给外层，Table 只负责布局 —— 约束链单向，不可能死循环。
///
/// 视觉：圆角 10dp、外框 1dp、表头浅底加粗、行间 0.5dp 细线、偶数行斑马纹、
///       右上角一键复制（转 Tabs 分隔，粘到 Excel 里能直接分列）。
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

  /// 列数取表头和数据行的最大值，避免 AI 少写一格导致某行错位。
  int get _cols {
    var n = headers.length;
    for (final r in rows) {
      if (r.length > n) n = r.length;
    }
    return n;
  }

  String _cellAt(int r, int c) {
    if (r < 0) return c < headers.length ? headers[c] : '';
    final row = rows[r];
    return c < row.length ? row[c] : '';
  }

  /// 转成 TSV，方便粘贴进表格软件。
  String _toTsv() {
    final sb = StringBuffer();
    sb.writeln(headers.join('\t'));
    for (final r in rows) {
      sb.writeln(r.join('\t'));
    }
    return sb.toString().trimRight();
  }

  @override
  Widget build(BuildContext context) {
    final cols = _cols;
    if (cols == 0) return const SizedBox.shrink();

    // 行 0 是表头，之后是数据行
    final totalRows = rows.length + 1;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AColors.lineSoft, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 顶栏：列数 + 复制
          Container(
            padding: const EdgeInsets.fromLTRB(10, 5, 6, 5),
            decoration: BoxDecoration(
              color: AColors.surfaceAlt,
              border: Border(
                bottom: BorderSide(color: AColors.lineSoft, width: 1),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.grid_on,
                    size: 12, color: AColors.muted.withValues(alpha: 0.7)),
                const SizedBox(width: 5),
                Text(
                  '$cols 列 · ${rows.length} 行',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: AColors.muted.withValues(alpha: 0.8),
                  ),
                ),
                const Spacer(),
                _TableCopyButton(text: _toTsv()),
              ],
            ),
          ),

          // 表体：横向可滚，Table 负责统一列宽
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Table(
              // 列数变了就换 key，强制重算列宽
              key: ValueKey('mdt-$cols'),
              defaultColumnWidth: const _MdColumnWidth(),
              border: TableBorder(
                horizontalInside:
                    BorderSide(color: AColors.lineSoft, width: 0.5),
                verticalInside:
                    BorderSide(color: AColors.lineSoft, width: 0.5),
              ),
              children: [
                for (var r = 0; r < totalRows; r++)
                  TableRow(
                    decoration: BoxDecoration(
                      color: r == 0
                          // 表头：浅底
                          ? AColors.surfaceAlt
                          // 偶数数据行：极淡斑马纹
                          : (r.isEven
                              ? AColors.surfaceAlt.withValues(alpha: 0.45)
                              : Colors.transparent),
                    ),
                    children: [
                      for (var c = 0; c < cols; c++)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          child: Text.rich(
                            TextSpan(
                              children: _cellSpans(_cellAt(r - 1, c)),
                            ),
                            style: r == 0 ? tableHeaderStyle : tableCellStyle,
                            textAlign: _align(c),
                            softWrap: true,
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 单元格内的行内样式：`code`、**bold**、~~del~~。
  ///
  /// 表格里不放链接和图片（列宽会失控），只保留轻量三件。
  static List<InlineSpan> _cellSpans(String src) {
    final spans = <InlineSpan>[];
    final buf = StringBuffer();

    void flush([TextStyle? extra]) {
      if (buf.isEmpty) return;
      spans.add(TextSpan(text: buf.toString(), style: extra));
      buf.clear();
    }

    var i = 0;
    while (i < src.length) {
      final ch = src[i];

      // 行内代码
      if (ch == '`') {
        final end = src.indexOf('`', i + 1);
        if (end > i) {
          flush();
          spans.add(TextSpan(
            text: src.substring(i + 1, end),
            style: inlineCodeStyle,
          ));
          i = end + 1;
          continue;
        }
      }

      // 粗体
      if (ch == '*' && i + 1 < src.length && src[i + 1] == '*') {
        final end = src.indexOf('**', i + 2);
        if (end > i + 1) {
          flush();
          spans.add(TextSpan(
            text: src.substring(i + 2, end),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ));
          i = end + 2;
          continue;
        }
      }

      // 删除线
      if (ch == '~' && i + 1 < src.length && src[i + 1] == '~') {
        final end = src.indexOf('~~', i + 2);
        if (end > i + 1) {
          flush();
          spans.add(TextSpan(
            text: src.substring(i + 2, end),
            style: const TextStyle(decoration: TextDecoration.lineThrough),
          ));
          i = end + 2;
          continue;
        }
      }

      buf.write(ch);
      i++;
    }
    flush();
    if (spans.isEmpty) spans.add(const TextSpan(text: ''));
    return spans;
  }
}

/// 表格列宽策略。
///
/// 【为什么继承 IntrinsicColumnWidth】
///   Table 默认列宽是 FlexColumnWidth（所有列等分），窄列内容会被压成
///   一个字一行，非常难看。用 intrinsic 能按内容自适应，
///   但原生 intrinsic 遇到超长单行会让整表无限宽 —— 所以这里加个上限 320。
class _MdColumnWidth extends IntrinsicColumnWidth {
  const _MdColumnWidth();

  static const double _min = 72;
  static const double _max = 320;

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    final superMin = super.minIntrinsicWidth(cells, containerWidth);
    final superMax = super.maxIntrinsicWidth(cells, containerWidth);
    var w = superMax < _max ? superMax : _max;
    if (w < superMin) w = superMin;
    if (w < _min) w = _min;
    return w.ceilToDouble();
  }
}

/// 表格复制按钮：点一下把整表以 TSV 塞进剪贴板。
class _TableCopyButton extends StatefulWidget {
  const _TableCopyButton({required this.text});
  final String text;

  @override
  State<_TableCopyButton> createState() => _TableCopyButtonState();
}

class _TableCopyButtonState extends State<_TableCopyButton> {
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: () async {
        await Clipboard.setData(ClipboardData(text: widget.text));
        if (!mounted) return;
        setState(() => _done = true);
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        if (mounted) setState(() => _done = false);
      },
      radius: 14,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(
          _done ? Icons.check : Icons.copy_outlined,
          size: 13,
          color: _done
              ? AColors.success
              : AColors.muted.withValues(alpha: 0.75),
        ),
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

/// 图片。
///
/// 【为什么改成吃 url 而不是 ImageProvider】
///   解析器拿到的是 markdown 里的 `![alt](https://...)`，它手里只有字符串。
///   之前签名要求调用方自己 `NetworkImage(...)`，但调用点传的是 url，
///   两边对不上 → 直接编译不过。现在组件自己负责建 provider，
///   顺便把「加载中 / 失败 / 点击全屏」一起做进来。
///
/// 视觉：圆角 10dp、1dp 描边、加载中显示骨架 + 转圈、
///       失败显示可点重试的占位块、点击进全屏预览（可双指缩放）。
class MdImage extends StatefulWidget {
  const MdImage({
    super.key,
    this.url,
    this.provider,
    this.alt,
    this.maxHeight = 360,
  });

  /// 网络图片地址（来自 markdown）。与 provider 二选一。
  final String? url;

  /// 本地/自定义图片源。给了就优先用它。
  final ImageProvider? provider;

  final String? alt;

  /// 单图最大高度，避免竖图把整屏吃掉。
  final double maxHeight;

  @override
  State<MdImage> createState() => _MdImageState();
}

class _MdImageState extends State<MdImage> {
  /// 失败重试用：换 key 强制重建 Image，触发重新请求。
  int _attempt = 0;

  ImageProvider? _provider() {
    if (widget.provider != null) return widget.provider;
    final u = widget.url?.trim();
    if (u == null || u.isEmpty) return null;
    return NetworkImage(u);
  }

  @override
  Widget build(BuildContext context) {
    final p = _provider();
    if (p == null) {
      return _broken('图片地址为空');
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: GestureDetector(
        onTap: () => _openViewer(p),
        child: Container(
          decoration: BoxDecoration(
            color: AColors.surfaceAlt,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AColors.lineSoft, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: 120,
              maxHeight: widget.maxHeight,
            ),
            child: Image(
              key: ValueKey('img-$_attempt-${widget.url ?? p.hashCode}'),
              image: p,
              semanticLabel: widget.alt,
              fit: BoxFit.contain,
              // 加载中：骨架 + 转圈
              frameBuilder: (ctx, child, frame, wasSync) {
                if (wasSync || frame != null) {
                  return AnimatedOpacity(
                    opacity: 1,
                    duration: const Duration(milliseconds: 220),
                    child: child,
                  );
                }
                return SizedBox(
                  height: 140,
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(
                          AColors.accent.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ),
                );
              },
              // 失败：占位 + 点击重试
              errorBuilder: (ctx, err, st) => _failedBox(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _failedBox() {
    return InkWell(
      onTap: () => setState(() => _attempt++),
      child: Container(
        height: 110,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_outlined,
                size: 26, color: AColors.muted.withValues(alpha: 0.6)),
            const SizedBox(height: 6),
            Text(
              '图片加载失败，点一下重试',
              style: TextStyle(
                fontSize: 12,
                color: AColors.muted.withValues(alpha: 0.8),
              ),
            ),
            if (widget.url != null) ...[
              const SizedBox(height: 4),
              Text(
                widget.url!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontFamilyFallback: kMonoFallback,
                  color: AColors.muted.withValues(alpha: 0.5),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _broken(String msg) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AColors.lineSoft, width: 1),
      ),
      child: Text(msg,
          style: TextStyle(fontSize: 12, color: AColors.muted)),
    );
  }

  /// 全屏预览：黑底 + InteractiveViewer 双指缩放 + 点击空白关闭。
  void _openViewer(ImageProvider p) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.92),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(8),
        child: Stack(
          alignment: Alignment.topRight,
          children: [
            InteractiveViewer(
              minScale: 0.8,
              maxScale: 5,
              child: Center(
                child: Image(
                  image: p,
                  fit: BoxFit.contain,
                  errorBuilder: (c, e, s) => const Icon(
                    Icons.broken_image_outlined,
                    color: Colors.white54,
                    size: 48,
                  ),
                ),
              ),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: IconButton(
                icon: const Icon(Icons.close, color: Colors.white70),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}