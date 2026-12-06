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

  /// 标题 shimmer 动画（流式中缓慢呼吸）。
  late final AnimationController _shimmer = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat(reverse: true);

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
    _shimmer.dispose();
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
      _isProgrammaticScroll = true;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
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
    final p = _scrollController.position;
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
                      streaming: widget.isStreaming,
                      shimmer: _shimmer,
                      color: widget.isStreaming ? AColors.accent : AColors.muted,
                    ),
                    if (!_expanded && preview.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text('·', style: TextStyle(color: AColors.faint)),
                      ),
                      Expanded(
                        child: Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: AColors.muted.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          // ---- 展开体 ----
          if (_expanded && content.isNotEmpty)
            Padding(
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
                    padding: const EdgeInsetsDirectional.only(start: 22),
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
                            child: NotificationListener<ScrollNotification>(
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
            ),
        ],
      ),
    );
  }
}

/// 标题文字：固定「思考过程」，流式中带轻微透明度呼吸（shimmer）。
class _ThinkingTitle extends AnimatedWidget {
  const _ThinkingTitle({
    required this.streaming,
    required Animation<double> shimmer,
    required this.color,
  }) : super(listenable: shimmer);

  final bool streaming;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final v = (listenable as Animation<double>).value;
    return Text(
      '思考过程',
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: streaming ? color.withValues(alpha: 0.55 + 0.45 * v) : color,
      ),
    );
  }
}