// 终端渲染视图。CustomPainter 按格绘制，支持完整颜色与属性。
//
// 【为什么用 CustomPaint 而不是 RichText】
//   终端是**定宽网格**：每列宽度必须完全相等，否则 80 列就对不齐。
//   RichText 是比例字体排版，逐字累加宽度必然累积误差。
//   CustomPaint 里只有一套 cellWidth/cellHeight，天生对齐。
//
// 【绘制顺序】——顺序错了会出现「字被底色盖住」
//   1. 逐格画背景（含 reverse）
//   2. 逐格画文字（含粗体/斜体/下划线/删除线）
//   3. 画光标（反色块或下划线，按 blink 相位）
//
// 【宽字符】
//   CJK 占两格：第一格画字，第二格 char 为空串，绘制时跳过。
//   这样 80 列在任何语言下都严格对齐。
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'ansi_screen.dart';
import 'term_colors.dart';
import 'term_palette.dart';

/// 等宽字体族（与 markdown 侧同一套 fallback）。
const List<String> kTermMonoFallback = <String>[
  'Menlo',
  'Consolas',
  'Roboto Mono',
  'Courier New',
  'monospace',
];

class TerminalView extends StatefulWidget {
  const TerminalView({
    super.key,
    required this.screen,
    this.fontSize = TermTextSize.defaultSize,
    this.onTap,
    this.onLongPress,
    this.showCursor = true,
  });

  final AnsiScreen screen;
  final int fontSize;
  final VoidCallback? onTap;

  /// 长按复制（一代终端：长按 = 复制当前屏幕）。
  final VoidCallback? onLongPress;
  final bool showCursor;

  @override
  State<TerminalView> createState() => TerminalViewState();
}

class TerminalViewState extends State<TerminalView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1060),
  )..repeat();

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  /// 外部数据到达后调用，触发重绘。
  void markDirty() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: Container(
        color: TermColors.bg,
        child: AnimatedBuilder(
          animation: _blink,
          builder: (_, __) => LayoutBuilder(
            builder: (context, constraints) {
              final metrics = _computeMetrics(constraints, widget.fontSize);
              // 尺寸变化时同步给屏幕缓冲区（PTY 也要收到 SIGWINCH）
              _syncSize(metrics.cols, metrics.rows);
              return CustomPaint(
                size: Size(
                  metrics.cols * metrics.cellWidth,
                  metrics.rows * metrics.cellHeight,
                ),
                painter: _TermPainter(
                  screen: widget.screen,
                  metrics: metrics,
                  fontSize: widget.fontSize.toDouble(),
                  cursorVisible: widget.showCursor && _blink.value < 0.5,
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  /// 根据可用像素反推行列数。
  /// 用「一个 M 字的实际宽度」当下限，避免每格过窄导致中文字被裁。
  _Metrics _computeMetrics(BoxConstraints c, int fontSize) {
    final tp = TextPainter(
      text: TextSpan(
        text: 'M',
        style: TextStyle(
          fontFamilyFallback: kTermMonoFallback,
          fontSize: fontSize.toDouble(),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final cw = math.max(tp.width.ceilToDouble(), fontSize * 0.75);
    final ch = math.max(tp.height.ceilToDouble(), fontSize * 1.35);
    final cols = math.max(1, (c.maxWidth / cw).floor());
    final rows = math.max(1, (c.maxHeight / ch).floor());
    return _Metrics(
      cols: cols,
      rows: rows,
      cellWidth: cw,
      cellHeight: ch,
    );
  }

  void _syncSize(int cols, int rows) {
    if (widget.screen.cols != cols || widget.screen.rows != rows) {
      widget.screen.resize(cols, rows);
      onResize?.call(cols, rows);
    }
  }

  /// 行列变化回调（上层据此给 PTY 发 SIGWINCH）。
  void Function(int cols, int rows)? onResize;
}

class _Metrics {
  const _Metrics({
    required this.cols,
    required this.rows,
    required this.cellWidth,
    required this.cellHeight,
  });

  final int cols;
  final int rows;
  final double cellWidth;
  final double cellHeight;
}

class _TermPainter extends CustomPainter {
  _TermPainter({
    required this.screen,
    required this.metrics,
    required this.fontSize,
    required this.cursorVisible,
  });

  final AnsiScreen screen;
  final _Metrics metrics;
  final double fontSize;
  final bool cursorVisible;

  @override
  void paint(Canvas canvas, Size size) {
    final cw = metrics.cellWidth;
    final chh = metrics.cellHeight;
    final bgPaint = Paint()..style = PaintingStyle.fill;

    // ---------- 1. 背景 ----------
    for (var r = 0; r < metrics.rows && r < screen.rows; r++) {
      final row = screen.grid[r];
      for (var c = 0; c < metrics.cols && c < row.length; c++) {
        final cell = row[c];
        final bg = cell.effectiveBg();
        if (bg == null) continue; // 透明 = 露出终端底色
        bgPaint.color = bg;
        canvas.drawRect(
          Rect.fromLTWH(c * cw, r * chh, cw, chh),
          bgPaint,
        );
      }
    }

    // ---------- 2. 文字 ----------
    for (var r = 0; r < metrics.rows && r < screen.rows; r++) {
      final row = screen.grid[r];
      for (var c = 0; c < metrics.cols && c < row.length; c++) {
        final cell = row[c];
        if (cell.char.isEmpty) continue; // 宽字符尾格
        if (cell.char == ' ') continue; // 空格不用画

        final fg = cell.effectiveFg(TermColors.bg);
        final tp = TextPainter(
          text: TextSpan(
            text: cell.char,
            style: TextStyle(
              fontFamilyFallback: kTermMonoFallback,
              fontSize: fontSize,
              height: 1.0,
              color: fg,
              fontWeight: cell.isBold ? FontWeight.w700 : FontWeight.w400,
              fontStyle: cell.isItalic ? FontStyle.italic : FontStyle.normal,
              decoration: _decorationOf(cell),
              decorationColor: fg,
              // 关闭连字，保证 -> 之类保持原样（和 markdown 侧一致）
              fontFeatures: const <FontFeature>[
                FontFeature.disable('calt'),
                FontFeature.disable('liga'),
                FontFeature.disable('clig'),
              ],
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();

        // 垂直居中：格子高比字高大，按差值一半下移
        final dy = (chh - tp.height) / 2;
        tp.paint(canvas, Offset(c * cw, r * chh + dy));
      }
    }

    // ---------- 3. 光标 ----------
    if (cursorVisible) {
      final r = screen.cursorRow;
      final c = screen.cursorCol;
      if (r >= 0 && r < metrics.rows && c >= 0 && c < metrics.cols) {
        final rect = Rect.fromLTWH(c * cw, r * chh, cw, chh);
        // 半透明蓝块，避免完全盖住字
        canvas.drawRect(
          rect,
          Paint()..color = TermPalette.cursorDim,
        );
        // 左侧 2px 实线，光标在哪一眼可见
        canvas.drawRect(
          Rect.fromLTWH(c * cw, r * chh, 2, chh),
          Paint()..color = TermPalette.cursor,
        );
      }
    }
  }

  TextDecoration _decorationOf(TermCell cell) {
    // 下划线与删除线可叠加
    var d = TextDecoration.none;
    if (cell.isUnderline) d = TextDecoration.underline;
    if (cell.isStrike) {
      d = d == TextDecoration.none
          ? TextDecoration.lineThrough
          : TextDecoration.combine(
              <TextDecoration>[d, TextDecoration.lineThrough],
            );
    }
    return d;
  }

  @override
  bool shouldRepaint(covariant _TermPainter old) {
    // 任何一项变化都要重绘（格子内容可能在任何时刻变）
    return old.screen != screen ||
        old.metrics.cols != metrics.cols ||
        old.metrics.rows != metrics.rows ||
        old.fontSize != fontSize ||
        old.cursorVisible != cursorVisible;
  }
}