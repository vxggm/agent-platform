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
    // 49 版：默认折叠；流式中由外部 initialExpanded 决定（这里用 streaming）。
    _expanded = widget.isStreaming;
    _bodyFullHeight = false;
    _expandSession = _expanded ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant ThinkPanel old) {
    super.didUpdateWidget(old);
    // 新一轮流式开始 → 自动展开预览
    if (widget.isStreaming && !old.isStreaming) {
      if (_userOverride == null) setState(() => _expanded = true);
      _expandSession++;
      _resetAutoScroll();
    }
    // 流式结束 → 若用户没干预则折叠（49 版：配 group 时完成即收）
    if (!widget.isStreaming && old.isStreaming) {
      if (_userOverride == null) setState(() => _expanded = false);
    }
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

  /// 折叠态标题后的预览文本（照 ThinkingPreviewBuffer 的简化：取首个非空行，
  /// 去掉 markdown 的 ** # - 前缀，限 60 字）。
  String get _preview {
    final text = widget.part.reasoning.trim();
    if (text.isEmpty) return '';
    for (final line in text.split(RegExp(r'\r?\n'))) {
      var l = line.trim();
      if (l.isEmpty) continue;
      l = l.replaceFirst(RegExp(r'^[#*\->\s]+'), '');
      if (l.isEmpty) continue;
      return l.length > 60 ? '${l.substring(0, 60)}…' : l;
    }
    return '';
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
                              child: AnimatedSize(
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
/// 【预览文本平滑滚动（49 版 _ThinkingPreviewTicker 简化移植）】
///
/// 折叠态的预览文字随流式更新平滑滑向尾部（160ms easeOut），
/// 而不是静态截断 —— 让"思考在动"这件事一眼可见。
class _PreviewTicker extends StatefulWidget {
  const _PreviewTicker({required this.text, required this.isStreaming});
  final String text;
  final bool isStreaming;

  @override
  State<_PreviewTicker> createState() => _PreviewTickerState();
}

class _PreviewTickerState extends State<_PreviewTicker> {
  final ScrollController _controller = ScrollController();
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
      if (!mounted || !_controller.hasClients) return;
      final p = _controller.position;
      if (!p.hasContentDimensions) return;
      if (p.pixels == p.maxScrollExtent) return;
      p.animateTo(
        p.maxScrollExtent,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      controller: _controller,
      scrollDirection: Axis.horizontal,
      physics: const NeverScrollableScrollPhysics(),
      child: Text(
        widget.text,
        maxLines: 1,
        style: TextStyle(fontSize: 12, color: AColors.muted.withValues(alpha: 0.7)),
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
