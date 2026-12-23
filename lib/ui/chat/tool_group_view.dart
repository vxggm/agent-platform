// 工具组渲染 —— 1:1 移植 Operit2 preview.49 的 _ThinkToolsXmlGroup 状态机。
//
// 【真源】
//   reference/Operit2-2.0.0-preview.49/apps/flutter/app/lib/ui/features/chat/
//     components/part/ThinkToolsXmlNodeGrouper.dart:155-789
//       常量       :15-18   （800/200/300ms）
//       _ThinkToolsXmlGroupState.build :302-534
//       动态标题   :372-400
//       展开体     :478-529  （竖线 + 12dp 内缩 + maxHeight 420 + ListView）
//       formatExecutionDuration :766-789
//
// 【2026-12-07 补齐的深度机制（文档 §3 未还原项）】
//   · _followLatest + _scrollScheduled + isScrollingNotifier 判断
//   · _handleBodyPointerStart/End（触摸期间暂停自动跟随）
//   · _handleBodyScrollNotification（UserScroll/ScrollUpdate/ScrollEnd 三态）
//   · ChainedScrollController（内层滚到边界把余量转交外层）
//   · _KeepAliveGroupItem（AutomaticKeepAliveClientMixin，长列表不丢展开态）
//
// 【我们与 49 版的判定差异】
//   49 版：isExecutionActive = hasLiveXmlStream && isLastContentGroup && ...
//   我们：组内有 ToolPart.isRunning（finishedAt==null）即视为执行中。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import 'md/md_view.dart';
import 'scroll/chained_scroll.dart';
import 'tool_call_step.dart';
import 'tool_activity_row.dart' show ToolDisclosure;
import 'thinking_preview_ticker.dart';

// 动画时长（49 版常量，一个不改）
const Duration _kGroupFade = Duration(milliseconds: 800);
const Duration _kContentFade = Duration(milliseconds: 200);
const Duration _kArrowRotate = Duration(milliseconds: 300);
const Duration _kInstant = Duration.zero;

/// 把耗时格式化成紧凑文本（49 版 formatExecutionDuration 原样移植）。
String formatGroupDuration(Duration d) {
  final s = d.inSeconds;
  if (s <= 0) return '0s';
  if (s < 60) return '${s}s';
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  if (h > 0) {
    final parts = <String>['${h}h'];
    if (m > 0) parts.add('${m}min');
    if (sec > 0) parts.add('${sec}s');
    return parts.join(' ');
  }
  if (sec > 0) return '${m}min ${sec}s';
  return '${m}min';
}

/// 一组连续活动（reasoning + tool）的渲染。
class ThinkToolsGroup extends StatefulWidget {
  const ThinkToolsGroup({
    super.key,
    required this.parts,
    required this.stableKey,
    required this.isLast,
    required this.isVisible,
    this.forceExpandGroups = false,
    this.messageStreaming = false,
  });

  final List<UIMessagePart> parts;
  final String stableKey;
  final bool isLast;
  final bool isVisible;
  final bool forceExpandGroups;

  /// 【49 版 hasLiveXmlStream 等价】整条助手消息还在流式。
  ///   工具结果已返回（isRunning=false）但正文还没输出完时，组要保持展开。
  final bool messageStreaming;

  @override
  State<ThinkToolsGroup> createState() => _ThinkToolsGroupState();
}

class _ThinkToolsGroupState extends State<ThinkToolsGroup>
    with SingleTickerProviderStateMixin {
  static const double _maxBodyHeight = 420;
  static final Map<String, Duration> _measuredDurations = <String, Duration>{};

  bool _expanded = false;
  bool? _userOverride;
  bool _wasExecutionActive = false;
  String? _stateKey;

  // ---- 49 版 :194-198 自动跟随相关 ----
  bool _followLatest = true;
  bool _scrollScheduled = false;
  ScrollDirection _bodyScrollDirection = ScrollDirection.idle;
  final Set<int> _activeBodyScrollPointers = <int>{};
  final ChainedScrollController _bodyScrollController =
      ChainedScrollController();

  final Stopwatch _stopwatch = Stopwatch();
  final ValueNotifier<int> _elapsedSeconds = ValueNotifier<int>(0);
  Timer? _ticker;
  Duration? _completedDuration;
  bool _wasStreaming = false;

  late final AnimationController _arrowCtrl;

  @override
  void initState() {
    super.initState();
    _arrowCtrl = AnimationController(
      vsync: this,
      duration: _kArrowRotate,
      value: 0,
    );
  }

  @override
  void dispose() {
    _recordCompleted();
    _ticker?.cancel();
    _elapsedSeconds.dispose();
    _bodyScrollController.dispose();
    _arrowCtrl.dispose();
    super.dispose();
  }

  void _recordCompleted() {
    if (_stopwatch.isRunning) _stopwatch.stop();
    if (_wasStreaming && _stopwatch.elapsed.inSeconds > 0) {
      _completedDuration = _stopwatch.elapsed;
      _measuredDurations[widget.stableKey] = _stopwatch.elapsed;
      if (_measuredDurations.length > 500) {
        _measuredDurations.remove(_measuredDurations.keys.first);
      }
    }
    _ticker?.cancel();
    _ticker = null;
  }

  /// 【对应 49 版 isExecutionActive = hasLiveXmlStream && isLastContentGroup】
  ///   只要满足其一就算"执行中"（保持展开 + 秒表）：
  ///     ① 组内还有工具在跑（ToolPart.isRunning）
  ///     ② 整条助手消息还在流式且这是最后一个活动组
  ///        —— 工具结果已返回、但 AI 正基于结果继续输出正文，
  ///           此时 hasLiveXmlStream 在 49 版仍为 true（流未关闭），
  ///           等价到我们这里就是 messageStreaming && isLast。
  ///   修掉"工具一结束就强制收起、流式展开一下又没了"的 bug。
  bool get _isExecutionActive {
    if (!widget.isLast) return false;
    final hasRunningTool = widget.parts.any((p) => p is ToolPart && p.isRunning);
    return hasRunningTool || widget.messageStreaming;
  }

  // ---------------- 49 版 :229-300 自动跟随 ----------------

  /// 执行中自动把展开体滚到底部（真源 _scheduleFollowLatest）。
  /// 条件：已展开 + 正在执行 + _followLatest + 没有活动触摸指针 +
  /// 当前没有滚动惯性 → postFrame 跳到 maxScrollExtent。
  void _scheduleFollowLatest() {
    if (_scrollScheduled ||
        !_expanded ||
        !_wasExecutionActive ||
        !_followLatest ||
        _activeBodyScrollPointers.isNotEmpty) {
      return;
    }
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted ||
          !_expanded ||
          !_wasExecutionActive ||
          !_followLatest ||
          _activeBodyScrollPointers.isNotEmpty ||
          !_bodyScrollController.hasClients ||
          _bodyScrollController.position.isScrollingNotifier.value) {
        return;
      }
      final position = _bodyScrollController.position;
      if (position.pixels != position.maxScrollExtent) {
        _bodyScrollController.jumpTo(position.maxScrollExtent);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _handleBodyPointerStart(PointerEvent event) {
    _activeBodyScrollPointers.add(event.pointer);
  }

  void _handleBodyPointerEnd(PointerEvent event) {
    _activeBodyScrollPointers.remove(event.pointer);
    _scheduleFollowLatest();
  }

  /// 用户上滑 → 暂停跟随；滑回底部 → 恢复跟随（真源 :267-300）。
  bool _handleBodyScrollNotification(ScrollNotification notification) {
    final source = notification.context;
    if (notification.depth != 0 ||
        source == null ||
        !_bodyScrollController.hasClients ||
        Scrollable.maybeOf(source)?.position !=
            _bodyScrollController.position) {
      return false;
    }
    if (notification is UserScrollNotification) {
      _bodyScrollDirection = notification.direction;
      if (_bodyScrollDirection == ScrollDirection.forward) {
        _followLatest = false;
      } else if (_bodyScrollDirection == ScrollDirection.reverse) {
        _followLatest = notification.metrics.extentAfter <= 1;
      }
    } else if (notification is ScrollUpdateNotification &&
        (_bodyScrollDirection != ScrollDirection.idle ||
            notification.dragDetails != null)) {
      final delta = notification.scrollDelta ?? 0;
      if (delta < 0) {
        _followLatest = false;
      } else if (delta > 0 && notification.metrics.extentAfter <= 1) {
        _followLatest = true;
      }
    } else if (notification is ScrollEndNotification) {
      _scheduleFollowLatest();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final active = _isExecutionActive;

    final toolCount = widget.parts.whereType<ToolPart>().length;
    final thinkCount = widget.parts.whereType<ReasoningPart>().length;

    if (active) {
      if (!_wasExecutionActive && _userOverride == null) {
        _expanded = true;
        _followLatest = true;
      }
      if (!_stopwatch.isRunning) {
        _stopwatch.start();
        _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
          _elapsedSeconds.value = _stopwatch.elapsed.inSeconds;
        });
      }
      _wasStreaming = true;
    } else {
      if (_wasExecutionActive &&
          !widget.forceExpandGroups &&
          _userOverride == null) {
        _expanded = false;
      }
      if (_wasStreaming && _stopwatch.isRunning) _recordCompleted();
    }

    final nextKey = '${widget.stableKey}-${widget.forceExpandGroups}';
    if (_stateKey != nextKey) {
      _stateKey = nextKey;
      _userOverride = null;
      _expanded = widget.forceExpandGroups || active;
      _followLatest = true;
    }
    if (widget.forceExpandGroups) _expanded = true;
    _wasExecutionActive = active;
    _scheduleFollowLatest();

    if (_expanded) {
      _arrowCtrl.forward();
    } else {
      _arrowCtrl.reverse();
    }

    String title() {
      final counts = <String>[
        if (thinkCount > 0) '思考 $thinkCount',
        if (toolCount > 0) '调用 $toolCount 次',
      ];
      final summary = counts.isEmpty ? '调用 0 次' : counts.join(' · ');
      if (active) {
        final e = _stopwatch.elapsed.inSeconds;
        final suffix = e > 0 ? ' (${formatGroupDuration(_stopwatch.elapsed)})' : '';
        return '执行中$suffix · $summary';
      }
      final measured = _completedDuration ??
          _measuredDurations[widget.stableKey];
      final suffix =
          (measured != null && measured.inSeconds > 0)
              ? ' (${formatGroupDuration(measured)})'
              : '';
      return '工具执行完成$suffix · $summary';
    }

    final pieces = <Widget>[];
    for (final part in widget.parts) {
      if (part is ReasoningPart) {
        if (part.reasoning.trim().isEmpty) continue;
        pieces.add(_GroupReasoningRow(part: part));
      } else if (part is ToolPart) {
        final step = buildToolStep(part: part, running: part.isRunning);
        if (step.content != null) pieces.add(step.content!);
      }
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: _GroupAlpha(
        visible: widget.isVisible || widget.forceExpandGroups,
        duration: widget.forceExpandGroups ? _kInstant : _kGroupFade,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectionContainer.disabled(
              child: InkWell(
                onTap: () => setState(() {
                  _expanded = !_expanded;
                  _userOverride = _expanded;
                }),
                borderRadius: BorderRadius.circular(6),
                child: Row(
                  children: [
                    RotationTransition(
                      turns: Tween<double>(begin: 0, end: 0.25)
                          .animate(_arrowCtrl),
                      child: Icon(
                        Icons.keyboard_arrow_right,
                        size: 20,
                        color: AColors.muted,
                      ),
                    ),
                    const SizedBox(width: 4),
                    ValueListenableBuilder<int>(
                      valueListenable: _elapsedSeconds,
                      builder: (context, _, __) => Text(
                        title(),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: active ? AColors.accent : AColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _ContentVisibility(
              visible: _expanded,
              duration: widget.forceExpandGroups ? _kInstant : _kContentFade,
              builder: (context) => Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 4, left: 10),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: AColors.line,
                        width: 1.5,
                      ),
                    ),
                  ),
                  padding: const EdgeInsets.only(left: 12),
                  child: ConstrainedBox(
                    constraints:
                        const BoxConstraints(maxHeight: _maxBodyHeight),
                    // 真源 :502-520 NotificationListener + Listener + Scrollbar
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _handleBodyScrollNotification,
                      child: Listener(
                        onPointerDown: _handleBodyPointerStart,
                        onPointerUp: _handleBodyPointerEnd,
                        onPointerCancel: _handleBodyPointerEnd,
                        onPointerPanZoomStart: _handleBodyPointerStart,
                        onPointerPanZoomEnd: _handleBodyPointerEnd,
                        child: Scrollbar(
                          controller: _bodyScrollController,
                          child: ListView(
                            controller: _bodyScrollController,
                            primary: false,
                            shrinkWrap: true,
                            padding: const EdgeInsets.only(right: 14),
                            children: [
                              for (final piece in pieces)
                                _KeepAliveGroupItem(child: piece),
                            ],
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
    );
  }
}

/// 49 版 _KeepAliveGroupItem（AutomaticKeepAliveClientMixin）：
/// 长列表滚动时展开的子树 State 不重建，展开态/滚动位置不丢。
class _KeepAliveGroupItem extends StatefulWidget {
  const _KeepAliveGroupItem({required this.child});
  final Widget child;

  @override
  State<_KeepAliveGroupItem> createState() => _KeepAliveGroupItemState();
}

class _KeepAliveGroupItemState extends State<_KeepAliveGroupItem>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// 组内单条思考 —— 49 版真机制：默认折叠成「标题 + 横向滚动预览」，
/// 点标题展开限高正文，再点正文切全高（三态）。
class _GroupReasoningRow extends StatefulWidget {
  const _GroupReasoningRow({required this.part});
  final ReasoningPart part;

  @override
  State<_GroupReasoningRow> createState() => _GroupReasoningRowState();
}

class _GroupReasoningRowState extends State<_GroupReasoningRow> {
  bool _expanded = false;
  bool _fullHeight = false;
  final ScrollController _scroll = ScrollController();

  /// 每次展开自增，作为正文的 ValueKey —— 让 AnimatedSwitcher 把它当
  /// 新子树插入，从而触发入场动画（真源 `_expandSession` 同款用法）。
  int _expandSession = 0;

  /// 用户是否手动干预过展开态（真源 `_userOverride`）。
  bool? _userOverride;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 切换展开态（真源 _handleHeaderTap:634-644）。
  void _handleHeaderTap() {
    setState(() {
      final next = !_expanded;
      _userOverride = next;
      if (next) _expandSession += 1;
      _expanded = next;
    });
  }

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
    final recent = lines.length > 8 ? lines.sublist(lines.length - 8) : lines;
    return recent.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.part.reasoning.trim();
    if (content.isEmpty) return const SizedBox.shrink();

    // 【照真源 CustomXmlRenderer.dart:716-722】
    //   正文只在展开且非空时挂载；限高 200（真源 300，我们组内更紧凑）。
    final shouldRenderBody = _expanded && content.isNotEmpty;
    final bodyConstraints = _fullHeight
        ? const BoxConstraints()
        : const BoxConstraints(maxHeight: 200);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ---------------- 标题行 ----------------
          _TactileHeader(
            onTap: _handleHeaderTap,
            child: Row(
              children: [
                Icon(Icons.psychology_outlined,
                    size: 15, color: AColors.violet),
                const SizedBox(width: 6),
                Text(
                  '思考',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: AColors.muted,
                  ),
                ),
                if (!_expanded && _preview.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Expanded(
                    child: ThinkingPreviewTicker(
                      text: '· $_preview',
                      isStreaming: false,
                      lines: 2,
                    ),
                  ),
                ],
                // 展开态显示收起箭头（原版一直是向上的箭头 + 旋转）
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    child: Icon(Icons.keyboard_arrow_down,
                        size: 14, color: AColors.faint),
                  ),
                ),
              ],
            ),
          ),

          // ---------------- 正文（真源 ChatActivityDisclosure）----------------
          //
          // 【原 bug】这里以前是 `if (_expanded) ...` 硬切子树 ——
          //   展开是瞬间出现、收起是瞬间消失，一帧都不占。
          //   真源用的是 AnimatedSwitcher(220ms) + SizeTransition(axisAlignment:-1)
          //   + FadeTransition：高度从上边沿长出来 + 透明度同步渐入。
          //   三样必须一起，少一个就是「滑但没淡」或「淡但高度突变」。
          ChatActivityDisclosure(
            child: shouldRenderBody
                ? Padding(
                    // 每次展开换 key → 重新插入 → 重播入场动画
                    key: ValueKey<int>(_expandSession),
                    padding: const EdgeInsets.only(top: 2, bottom: 4),
                    child: Stack(
                      children: [
                        // 左侧 1dp 引导竖线（真源 :797-808）
                        PositionedDirectional(
                          start: 6,
                          top: 0,
                          bottom: 0,
                          child: Container(
                            width: 1,
                            decoration: BoxDecoration(
                              color: AColors.violet.withValues(alpha: 0.20),
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 14),
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onTap: () =>
                                setState(() => _fullHeight = !_fullHeight),
                            child: SizedBox(
                              width: double.infinity,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: ThinkingPreviewTicker(
                                      text: content.replaceAll(RegExp(r'\s+'), ' '),
                                      isStreaming: false,
                                      lines: 1,
                                    ),
                                  ),
                                  AnimatedSize(
                                alignment: Alignment.topCenter,
                                duration: const Duration(milliseconds: 240),
                                curve: Curves.easeOutCubic,
                                child: ConstrainedBox(
                                  constraints: bodyConstraints,
                                  child: SingleChildScrollView(
                                    controller: _scroll,
                                    physics: _fullHeight
                                        ? const NeverScrollableScrollPhysics()
                                        : null,
child:
                                        MdView(data: content, streaming: false),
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

/// 标题行按压反馈（真源 InkWell + 圆角 4）。
/// 抽出来只为一件事：展开/收起时手指有反馈，不是无声切换。
class _TactileHeader extends StatefulWidget {
  const _TactileHeader({required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  State<_TactileHeader> createState() => _TactileHeaderState();
}

class _TactileHeaderState extends State<_TactileHeader> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        decoration: BoxDecoration(
          color: _pressed
              ? AColors.ink.withValues(alpha: 0.05)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
        ),
        child: widget.child,
      ),
    );
  }
}

/// 思考/工具共用的展开收起动效。
///
/// 【不要在这里再定义一遍】
///   项目里 `tool_activity_row.dart` 已经有 `ToolDisclosure`
///   （AnimatedSwitcher 220ms + SizeTransition(axisAlignment:-1) +
///   FadeTransition，从 49 版 ChatActivityDisclosure 原样移植）。
///   思考行直接复用它，避免两套同功能实现各自漂移。
typedef ChatActivityDisclosure = ToolDisclosure;

/// 组淡入（49 版 _ThinkToolsGroupAlpha 原样移植）。
class _GroupAlpha extends StatefulWidget {
  const _GroupAlpha({
    required this.visible,
    required this.duration,
    required this.child,
  });

  final bool visible;
  final Duration duration;
  final Widget child;

  @override
  State<_GroupAlpha> createState() => _GroupAlphaState();
}

class _GroupAlphaState extends State<_GroupAlpha>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _alpha;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: widget.visible ? 1 : 0,
    );
    _alpha = CurvedAnimation(parent: _controller, curve: Curves.linear);
  }

  @override
  void didUpdateWidget(covariant _GroupAlpha oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = widget.duration;
    if (oldWidget.visible == widget.visible) return;
    if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _alpha,
      child: RepaintBoundary(child: widget.child),
    );
  }
}

/// 内容淡入/淡出（49 版 _ThinkToolsContentVisibility 原样移植）：
/// 折叠时播完退场动画才摘子树，避免「啪」一下跳掉。
class _ContentVisibility extends StatefulWidget {
  const _ContentVisibility({
    required this.visible,
    required this.duration,
    required this.builder,
  });

  final bool visible;
  final Duration duration;
  final WidgetBuilder builder;

  @override
  State<_ContentVisibility> createState() => _ContentVisibilityState();
}

class _ContentVisibilityState extends State<_ContentVisibility>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _alpha;
  late bool _present;
  Widget? _body;

  @override
  void initState() {
    super.initState();
    _present = widget.visible;
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: widget.visible ? 1 : 0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && _present) {
          setState(() => _present = false);
        }
      });
    _alpha = CurvedAnimation(parent: _controller, curve: Curves.linear);
  }

  @override
  void didUpdateWidget(covariant _ContentVisibility oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = widget.duration;
    if (oldWidget.visible == widget.visible) return;
    if (widget.visible) {
      setState(() => _present = true);
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_present) {
      _body = null;
      return const SizedBox.shrink();
    }
    if (widget.visible) _body = widget.builder(context);
    return FadeTransition(opacity: _alpha, child: _body);
  }
}