// 折叠态思考预览：横向滚动 + 竖向滚动（照 rc.2 _ThinkingPreviewTicker）。
// ThinkPanel 与 ThinkToolsGroup._GroupReasoningRow 共用，避免两套漂移。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

class ThinkingPreviewTicker extends StatefulWidget {
  const ThinkingPreviewTicker({
    super.key,
    required this.text,
    required this.isStreaming,
    this.lines = 2,
  });
  final String text;
  final bool isStreaming;
  final int lines;

  @override
  State<ThinkingPreviewTicker> createState() => _ThinkingPreviewTickerState();
}

class _ThinkingPreviewTickerState extends State<ThinkingPreviewTicker> {
  final ScrollController _hCtrl = ScrollController();
  final ScrollController _vCtrl = ScrollController();
  bool _scheduled = false;

  @override
  void didUpdateWidget(covariant ThinkingPreviewTicker old) {
    super.didUpdateWidget(old);
    if (widget.isStreaming && widget.text != old.text) _scrollToEnd();
  }

  void _scrollToEnd() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      for (final c in [_hCtrl, _vCtrl]) {
        if (!c.hasClients) continue;
        final p = c.position;
        if (!p.hasContentDimensions || p.pixels == p.maxScrollExtent) continue;
        p.animateTo(
          p.maxScrollExtent,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    _hCtrl.dispose();
    _vCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
        fontSize: 12, color: AColors.muted.withValues(alpha: 0.7), height: 1.35);
    return ShaderMask(
      shaderCallback: (bounds) => LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: const [Colors.white, Colors.white, Colors.transparent],
        stops: const [0.0, 0.92, 1.0],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
      child: SizedBox(
        height: widget.lines * 16.5,
        child: SingleChildScrollView(
          controller: _vCtrl,
          scrollDirection: Axis.vertical,
          physics: const ClampingScrollPhysics(),
          child: SingleChildScrollView(
            controller: _hCtrl,
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            child: Text(widget.text, softWrap: false, style: style),
          ),
        ),
      ),
    );
  }
}