// 折叠态思考预览 —— 1:1 照抄 Operit2 preview.49 的 _ThinkingPreviewTicker。
//   reference/Operit2-2.0.0-preview.49/.../part/CustomXmlRenderer.dart:1018-1159
//
// 真源机制（和之前自造的「两行横竖双滚」彻底不同）：
//   · 纯横向单行：SingleChildScrollView(horizontal) + Text(maxLines:1, softWrap:false)
//   · 右缘渐隐 ShaderMask（0.0 / 0.92 / 1.0）
//   · 流式末尾跟 StreamCursor（▍ 闪烁光标）
//   · didUpdateWidget 用 textOffset 差值 + 独立 TextPainter 量出被环形缓冲
//     驱逐的前缀宽度，post-frame 先补 correction 再 animateTo 尾部，跟尾不抖
//   · ScrollMetricsNotification 重试尚未布局完的 viewport
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import 'stream_cursor.dart' show StreamCursor;

class ThinkingPreviewTicker extends StatefulWidget {
  const ThinkingPreviewTicker({
    super.key,
    required this.text,
    required this.isStreaming,
    this.textOffset = 0,
    this.lines = 1, // 兼容旧调用点；49 真源恒为单行
  });

  final String text;
  final int textOffset;
  final bool isStreaming;

  /// 兼容字段：旧调用点传 lines:2 / lines:1，49 版只用单行，忽略。
  final int lines;

  @override
  State<ThinkingPreviewTicker> createState() => _ThinkingPreviewTickerState();
}

class _ThinkingPreviewTickerState extends State<ThinkingPreviewTicker> {
  late final ScrollController _controller;
  final TextPainter _previewMetrics = TextPainter(maxLines: 1);
  bool _scrollScheduled = false;
  bool _scrollAwaitingDimensions = false;
  double _pendingScrollCorrection = 0;

  @override
  void initState() {
    super.initState();
    _controller = ScrollController();
    if (widget.isStreaming) _scrollToEnd();
  }

  @override
  void didUpdateWidget(covariant ThinkingPreviewTicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isStreaming &&
        (oldWidget.text != widget.text ||
            oldWidget.textOffset != widget.textOffset)) {
      final removed = widget.textOffset - oldWidget.textOffset;
      if (removed > 0 &&
          removed < oldWidget.text.length &&
          widget.text.startsWith(oldWidget.text.substring(removed))) {
        // The retained suffix shifts left when the ring evicts its prefix.
        // Keep its previous text configuration in a separate painter so
        // build-time updates never read live render geometry.
        _previewMetrics.layout();
        final removedWidth = _previewMetrics
                .getOffsetForCaret(TextPosition(offset: removed), Rect.zero)
                .dx -
            _previewMetrics
                .getOffsetForCaret(const TextPosition(offset: 0), Rect.zero)
                .dx;
        if (removedWidth > 0) _pendingScrollCorrection += removedWidth;
      }
      _scrollToEnd();
    }
  }

  void _scrollToEnd() {
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_controller.hasClients) return;
      final position = _controller.position;
      if (!position.hasContentDimensions) {
        _scrollAwaitingDimensions = true;
        return;
      }
      _scrollAwaitingDimensions = false;
      final correction = _pendingScrollCorrection;
      _pendingScrollCorrection = 0;
      final target = position.maxScrollExtent;
      if (correction > 0) {
        position.jumpTo(
          (position.pixels - correction)
              .clamp(position.minScrollExtent, target)
              .toDouble(),
        );
      }
      if (position.pixels == target) return;
      position.animateTo(
        target,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _previewMetrics.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = (Theme.of(context).textTheme.bodySmall ??
            const TextStyle(fontSize: 12))
        .copyWith(
      fontWeight: FontWeight.w400,
      color: AColors.muted.withValues(alpha: 0.7),
    );
    _previewMetrics
      ..text = TextSpan(
        text: widget.text,
        style: DefaultTextStyle.of(context).style.merge(style),
      )
      ..textDirection = Directionality.of(context)
      ..textScaler = MediaQuery.textScalerOf(context)
      ..locale = Localizations.maybeLocaleOf(context);
    return ShaderMask(
      shaderCallback: (Rect bounds) => LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: const <Color>[Colors.white, Colors.white, Colors.transparent],
        stops: const <double>[0.0, 0.92, 1.0],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (_scrollAwaitingDimensions) _scrollToEnd();
          return false;
        },
        child: SingleChildScrollView(
          controller: _controller,
          scrollDirection: Axis.horizontal,
          physics: const ClampingScrollPhysics(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(widget.text, maxLines: 1, softWrap: false, style: style),
              if (widget.isStreaming) ...<Widget>[
                const SizedBox(width: 4),
                const StreamCursor(fontSize: 12),
              ],
            ],
          ),
        ),
      ),
    );
  }
}