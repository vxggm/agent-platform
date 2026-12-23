// 思考过程面板 —— 1:1 移植 Operit2 preview.49 的 _ThinkPanel。
//
// 【真源】
//   reference/Operit2-2.0.0-preview.49/.../part/CustomXmlRenderer.dart:549-900
//
// 【49 版机制（和 3.2.0 的差别，主人指出「第一下思考没抄完整」）】
//   · 图标：psychology_outlined（心理学/大脑），不是 3.2.0 的灯泡
//   · 标题：「思考过程」固定文案 + 流式 shimmer，不是「深度思考 X 秒」
//   · 折叠态：标题后跟一行预览文本（ThinkingPreviewBuffer 清理后），不是秒数
//   · 展开态：限高 300 + 左侧 1px 竖线 + AnimatedSize 240ms + 自动滚到底
//   · 点击标题展开/折叠（用户覆盖）；点击正文切换全高/限高
import 'dart:async';

import 'package:flutter/material.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import 'md/md_view.dart';

class ThinkPanel extends StatefulWidget {
  const ThinkPanel({
    super.key,
    required this.part,
    required this.isStreaming,
  });

  final ReasoningPart part;
  final bool isStreaming;

  @override
  State<ThinkPanel> createState() => _ThinkPanelState();
}

class _ThinkPanelState extends State<ThinkPanel>
    with SingleTickerProviderStateMixin {
  late bool _expanded;
  bool? _userOverride;
  late bool _bodyFullHeight;
  final ScrollController _scrollController = ScrollController();
  bool _autoScrollEnabled = true;
  bool _userHasInteracted = false;
  bool _isProgrammaticScroll = false;
  int _expandSession = 0;

  @override
  void initState() {
    super.initState();
    // 【49 版真机制】_targetExpandedFor = initiallyExpanded，默认 false。
    // 思考过程默认折叠成「标题 + 一行横向滚动预览」，点标题才展开三态。
    // 不再因为 isStreaming 就自动展开（那是 3.2.0 的旧行为，主人已明确指出）。
    _expanded = false;
    _bodyFullHeight = false;
    _expandSession = 0;
  }

  @override
  void didUpdateWidget(covariant ThinkPanel old) {
    super.didUpdateWidget(old);
    // 真源 didUpdateWidget：只有 initiallyExpanded 变化才切展开，且不覆盖用户点选。
    // 我们没有 initiallyExpanded 入参，恒为 false → 展开态完全由用户点击决定。
    // 流式期间若用户已展开，则自动跟随滚到底（真源 613-615 行同款）。
    if (_expanded && widget.isStreaming && _autoScrollEnabled) {
      _scrollToBottom();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _resetAutoScroll() {
    _autoScrollEnabled = true;
    _userHasInteracted = false;
  }

  void _onHeaderTap() => setState(() {
        _expanded = !_expanded;
        _userOverride = _expanded;
        if (_expanded) {
          _expandSession++;
          _resetAutoScroll();
        }
      });

  void _onBodyTap() => setState(() => _bodyFullHeight = !_bodyFullHeight);

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients || !_autoScrollEnabled) {
        return;
      }
      // 【2026-12-06 崩溃修复】AnimatedSwitcher 退场时旧 body 还挂着
      // controller，positions 可能有多个 → 直接读 .position 抛
      // "Too many elements"（真机崩溃报告 think_panel.dart:100）。
      // 49 版原码就是用 positions.last 防这个，照抄。
      final position = _scrollController.positions.last;
      _isProgrammaticScroll = true;
      position.jumpTo(position.maxScrollExtent);
      _isProgrammaticScroll = false;
    });
  }

  bool _onScroll(ScrollNotification n) {
    if (!_expanded || _isProgrammaticScroll || !_scrollController.hasClients) {
      return false;
    }
    final isUser = n is UserScrollNotification ||
        (n is ScrollUpdateNotification && n.dragDetails != null);
    if (!isUser) return false;
    _userHasInteracted = true;
    // 【同上崩溃修复】多 position 时用最后一个（49 版同款写法）
    final p = _scrollController.positions.last;
    _autoScrollEnabled = p.pixels >= p.maxScrollExtent - 80;
    return false;
  }

  /// 折叠态标题后的预览文本（照 rc.2 ThinkingPreviewBuffer：保留最近 1000 字符，
  /// 去掉 markdown 前缀，多行供竖向滚动 + 不换行供横向滚动）。
  String get _preview {
    final text = widget.part.reasoning.trim();
    if (text.isEmpty) return '';
    const capacity = 1000;
    final tail = text.length > capacity
        ? '…${text.substring(text.length - capacity)}'
        : text;
    final lines = tail.split(RegExp(r'\r?\n')).map((l) {
      var s = l.trim().replaceFirst(RegExp(r'^[#*\->\s]+'), '');
      return s;
    }).where((s) => s.isNotEmpty).toList();
    if (lines.isEmpty) return '';
    // 保留最近 8 行，竖向可滚
    final recent = lines.length > 8 ? lines.sublist(lines.length - 8) : lines;
    return recent.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.part.reasoning.trim();
    final preview = _expanded ? '' : _preview;
    final constraints =
        (_bodyFullHeight) ? const BoxConstraints() : const BoxConstraints(maxHeight: 300);

    return Semantics(
      label: '思考过程',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ---- 标题行 ----
          SelectionContainer.disabled(
            child: InkWell(
              onTap: _onHeaderTap,
              borderRadius: BorderRadius.circular(4),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
child: Row(
                   crossAxisAlignment: CrossAxisAlignment.center,
                   children: [
                     Icon(
                       Icons.psychology_outlined,
                       size: 16,
                       color: widget.isStreaming
                           ? AColors.accent
                           : AColors.muted.withValues(alpha: 0.8),
                     ),
                     const SizedBox(width: 8),
                     _ThinkingTitle(
                       text: '思考过程',
                       streaming: widget.isStreaming,
                       color: widget.isStreaming ? AColors.accent : AColors.muted,
                       highlightColor: AColors.accent,
                     ),
                     if (!_expanded && preview.isNotEmpty) ...[
                       Padding(
                         padding: const EdgeInsets.symmetric(horizontal: 6),
                         child: Text('·', style: TextStyle(color: AColors.faint)),
                       ),
                       Expanded(
                         child: _PreviewTicker(
                           text: preview,
                           isStreaming: widget.isStreaming,
                           lines: 2,
                         ),
                       ),
                     ],
                   ],
                 ),
              ),
            ),
          ),
          // ---- 展开体 ----
          // ---- 展开体（49 版 ChatActivityDisclosure：AnimatedSwitcher +
          //   SizeTransition + FadeTransition，220ms，插入/移除都有动画）----
          _Disclosure(
            child: (_expanded && content.isNotEmpty)
                ? Padding(
                    key: ValueKey<int>(_expandSession),
                    padding: const EdgeInsets.only(top: 2, bottom: 4),
                    child: Stack(
                      children: [
                        PositionedDirectional(
                          start: 10,
                          top: 0,
                          bottom: 0,
                          child: Container(
                            width: 1,
                            decoration: BoxDecoration(
                              color: AColors.line.withValues(alpha: 0.5),
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                        ),
                        Padding(
                          padding:
                              const EdgeInsetsDirectional.only(start: 22),
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onTap: _onBodyTap,
                            child: SizedBox(
                              width: double.infinity,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // 展开态横向滚动预览条（思考全文单行流向，可手动横滑）
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 6),
                                    child: _PreviewTicker(
                                      text: content.replaceAll(RegExp(r'\s+'), ' '),
                                      isStreaming: widget.isStreaming,
                                      lines: 1,
                                    ),
                                  ),
                                  AnimatedSize(
                                    alignment: Alignment.topCenter,
                                    duration: const Duration(milliseconds: 240),
                                    curve: Curves.easeOutCubic,
                                    child: ConstrainedBox(
                                      constraints: constraints,
                                      child: NotificationListener<
                                          ScrollNotification>(
                                        onNotification: _onScroll,
                                        child: SingleChildScrollView(
                                          controller: _scrollController,
                                          physics: _bodyFullHeight
                                              ? const NeverScrollableScrollPhysics()
                                              : null,
                                          child: MdView(
                                            data: content,
                                            streaming: false,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

/// 标题文字：固定「思考过程」。
///
/// 【49 版 shimmer（原样移植）】不是透明度呼吸，而是**一道高光横扫文字**：
///   ShaderMask + LinearGradient（透明→主色→透明）从 -1.9 扫到 +1.0，
///   1400ms 一轮；非流式时只返回纯文本，不挂动画。
class _ThinkingTitle extends StatefulWidget {
  const _ThinkingTitle({
    required this.text,
    required this.streaming,
    required this.color,
    required this.highlightColor,
  }) : super();

  final String text;
  final bool streaming;
  final Color color;
  final Color highlightColor;

  @override
  State<_ThinkingTitle> createState() => _ThinkingTitleState();
}

class _ThinkingTitleState extends State<_ThinkingTitle>
    with SingleTickerProviderStateMixin {
  static const double _bandWidth = 0.9;
  static const double _pathStart = -1.0 - _bandWidth;
  static const double _pathEnd = 1.0;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void initState() {
    super.initState();
    if (widget.streaming) _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _ThinkingTitle old) {
    super.didUpdateWidget(old);
    if (old.streaming == widget.streaming) return;
    if (widget.streaming) {
      _controller.repeat();
    } else {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: widget.color,
    );
    final text = Text(widget.text, style: style);
    if (!widget.streaming) return text;
    return AnimatedBuilder(
      animation: _controller,
      child: text,
      builder: (context, child) {
        final start =
            _pathStart + (_pathEnd - _pathStart) * _controller.value;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            child!,
            IgnorePointer(
              child: ExcludeSemantics(
                child: ShaderMask(
                  blendMode: BlendMode.srcIn,
                  shaderCallback: (bounds) => LinearGradient(
                    begin: Alignment(start, 0),
                    end: Alignment(start + _bandWidth, 0),
                    colors: [
                      Colors.transparent,
                      widget.highlightColor.withValues(alpha: 0.95),
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.5, 1.0],
                  ).createShader(bounds),
                  child: Text(
                    widget.text,
                    style: style.copyWith(color: Colors.white),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
/// 【折叠态预览：横向滚动 + 竖向滚动（照 rc.2 _ThinkingPreviewTicker）】
///
/// · 横向：不换行、ClampingScrollPhysics 可手动横滑，流式跟随尾部，右缘渐隐
/// · 竖向：多行预览（\n 分行，限高 2 行），可上下滚，流式跟随底部
class _PreviewTicker extends StatefulWidget {
  const _PreviewTicker({required this.text, required this.isStreaming, this.lines = 2});
  final String text;
  final bool isStreaming;
  final int lines;

  @override
  State<_PreviewTicker> createState() => _PreviewTickerState();
}

class _PreviewTickerState extends State<_PreviewTicker> {
  final ScrollController _hCtrl = ScrollController();
  final ScrollController _vCtrl = ScrollController();
  bool _scheduled = false;

  @override
  void didUpdateWidget(covariant _PreviewTicker old) {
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
            child: Text(
              widget.text,
              softWrap: false,
              style: style,
            ),
          ),
        ),
      ),
    );
  }
}

/// 【展开/折叠动画（49 版 ChatActivityDisclosure 原样移植）】
///
/// AnimatedSwitcher + SizeTransition + FadeTransition：插入和移除都有
/// 220ms 动画，避免内容「啪」地出现/消失。anchored 在 header 边缘。
class _Disclosure extends StatelessWidget {
  const _Disclosure({this.child});

  static const duration = Duration(milliseconds: 220);
  static const curve = Curves.easeOutCubic;
  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: duration,
        reverseDuration: duration,
        switchInCurve: curve,
        switchOutCurve: curve,
        transitionBuilder: (widget, animation) => SizeTransition(
          sizeFactor: animation,
          axisAlignment: -1,
          child: FadeTransition(opacity: animation, child: widget),
        ),
        child: child ?? const SizedBox.shrink(key: ValueKey('empty')),
      );
}
