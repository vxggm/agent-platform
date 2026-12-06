// 工具组渲染 —— 1:1 移植 Operit2 preview.49 的 _ThinkToolsXmlGroup 状态机。
//
// 【真源】
//   reference/Operit2-2.0.0-preview.49/apps/flutter/app/lib/ui/features/chat/
//     components/part/ThinkToolsXmlNodeGrouper.dart:155-789
//       常量       :15-18   （800/200/300ms）
//       _ThinkToolsXmlGroupState.build :302-534
//       动态标题   :372-400
//       展开体     :478-529  （1.5dp 竖线 + 12dp 内缩 + maxHeight 420 + ListView）
//       formatExecutionDuration :766-789
//
// 【49 版的三态状态机（文档 §5.2 的核心）】
//   · 执行中（isExecutionActive）→ 自动展开 + 秒表 + 标题「执行中 (3s) · 调用 2 次」
//   · 执行完成                    → 自动折叠（仅在用户没干预时）
//   · 用户点开/点过              → _userOverride 永久保持，不再自动折
//
// 【我们与 49 版的判定差异】
//   49 版：isExecutionActive = hasLiveXmlStream && isLastContentGroup && ...
//   我们：组内有 ToolPart.isRunning（finishedAt==null）即视为执行中。
//   因为我们的数据层没有 xmlStream，但 ToolPart 有真实 startedAt/finishedAt。
import 'dart:async';

import 'package:flutter/material.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import 'md/md_view.dart';
import 'tool_call_step.dart';

// 动画时长（49 版常量，一个不改）
const Duration _kGroupFade = Duration(milliseconds: 800);
const Duration _kContentFade = Duration(milliseconds: 200);
const Duration _kArrowRotate = Duration(milliseconds: 300);
const Duration _kInstant = Duration.zero;

/// 把耗时格式化成紧凑文本（49 版 formatExecutionDuration 原样移植）。
/// <60s → Xs；60s~59m59s → Xmin [Ys]；>=1h → Xh [Ymin] [Zs]。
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
///
/// 参数 [parts] 是当前组的部件切片，[isLast] 表示这是消息末尾组，
/// [stableKey] 来自分组器（跨流式刷新不变，保证 State 不重建）。
class ThinkToolsGroup extends StatefulWidget {
  const ThinkToolsGroup({
    super.key,
    required this.parts,
    required this.stableKey,
    required this.isLast,
    required this.isVisible,
    this.forceExpandGroups = false,
  });

  final List<UIMessagePart> parts;
  final String stableKey;
  final bool isLast;
  final bool isVisible;
  final bool forceExpandGroups;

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

  /// 组内是否有正在运行的工具（对应 49 版 isExecutionActive）。
  bool get _isExecutionActive =>
      widget.parts.any((p) => p is ToolPart && p.isRunning) && widget.isLast;

  @override
  Widget build(BuildContext context) {
    final active = _isExecutionActive;

    // 统计（对应 49 版 toolCount/searchCount/thinkCount）
    final toolCount = widget.parts.whereType<ToolPart>().length;
    final thinkCount = widget.parts.whereType<ReasoningPart>().length;

    if (active) {
      if (!_wasExecutionActive && _userOverride == null) {
        _expanded = true;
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

    // 状态 key 变化时重置覆盖（对应 49 版 _stateKey 逻辑）。
    final nextKey = '${widget.stableKey}-${widget.forceExpandGroups}';
    if (_stateKey != nextKey) {
      _stateKey = nextKey;
      _userOverride = null;
      _expanded = widget.forceExpandGroups || active;
    }
    if (widget.forceExpandGroups) _expanded = true;
    _wasExecutionActive = active;

    // 箭头动画
    if (_expanded) {
      _arrowCtrl.forward();
    } else {
      _arrowCtrl.reverse();
    }

    // 动态标题（49 版 buildDynamicTitle）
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

    // toolCallStep 需要「整条消息是否流式」来判定 running；这里用组内活跃度
    final pieces = <Widget>[];
    for (final part in widget.parts) {
      if (part is ReasoningPart) {
        if (part.reasoning.trim().isEmpty) continue;
        pieces.add(_GroupReasoningRow(part: part));
      } else if (part is ToolPart) {
        // buildToolStep 返回 CotStep（声明式描述），这里取它的 content
        // （即 ToolCallRow）直接当 Widget 渲染 —— 49 版组内每项都是裸工具行。
        final step = buildToolStep(part: part, running: part.isRunning);
        if (step.content != null) pieces.add(step.content!);
      }
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      // 【组淡入（49 版 _ThinkToolsGroupAlpha，800ms）】
      //   组首次出现时从透明淡入，避免流式中工具组突然弹出。
      child: _GroupAlpha(
        visible: widget.isVisible || widget.forceExpandGroups,
        duration: widget.forceExpandGroups ? _kInstant : _kGroupFade,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ---- 标题行（点击切换展开，记录用户覆盖）----
            SelectionContainer.disabled(
              child: InkWell(
                onTap: () => setState(() {
                  _expanded = !_expanded;
                  _userOverride = _expanded;
                }),
                borderRadius: BorderRadius.circular(6),
                child: Row(
                  children: [
                    // 【箭头旋转（49 版 AnimatedRotation，300ms）】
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
            // ---- 展开体（49 版：竖线 + 内缩 + 限高 420 + 滚动）----
            //   【内容淡入（49 版 _ThinkToolsContentVisibility，200ms）】
            //   关键：折叠时不能立刻移除子树，要播完退场动画再摘掉，
            //   否则收起会「啪」地跳一下（49 版用 _present 标志做这件事）。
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
                    child: ListView(
                      shrinkWrap: true,
                      primary: false,
                      padding: const EdgeInsets.only(right: 14),
                      children: pieces,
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

/// 组内单条思考 —— 49 版真机制：默认折叠成「标题 + 横向滚动预览」，
/// 点标题展开限高正文，再点正文切全高（三态）。
///
/// 【为什么不是整段平铺】主人指出「工具展开后，里面的思考明明默认被折叠」。
/// 真源 ThinkToolsXmlNodeGrouper 组内每个 think xmlBlock 都走 CustomXmlRenderer
/// → _ThinkPanel（默认折叠），不是把思考文本整段摊开。这里对齐该行为。
class _GroupReasoningRow extends StatefulWidget {
  const _GroupReasoningRow({required this.part});
  final ReasoningPart part;

  @override
  State<_GroupReasoningRow> createState() => _GroupReasoningRowState();
}

class _GroupReasoningRowState extends State<_GroupReasoningRow> {
  bool _expanded = false; // 真源默认折叠
  bool _fullHeight = false;
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  String get _preview {
    final text = widget.part.reasoning.trim();
    for (final line in text.split(RegExp(r'\r?\n'))) {
      var l = line.trim();
      if (l.isEmpty) continue;
      l = l.replaceFirst(RegExp(r'^[#*\->\s]+'), '');
      if (l.isEmpty) continue;
      return l.length > 50 ? '${l.substring(0, 50)}…' : l;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.part.reasoning.trim();
    if (content.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Row(
              children: [
                Icon(Icons.psychology_outlined, size: 15, color: AColors.violet),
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
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const NeverScrollableScrollPhysics(),
                      child: Text(
                        '· $_preview',
                        maxLines: 1,
                        style: TextStyle(fontSize: 11.5, color: AColors.faint),
                      ),
                    ),
                  ),
                ],
                if (_expanded)
                  Icon(Icons.keyboard_arrow_up, size: 14, color: AColors.faint),
              ],
            ),
          ),
          if (_expanded)
            GestureDetector(
              onTap: () => setState(() => _fullHeight = !_fullHeight),
              child: ConstrainedBox(
                constraints: _fullHeight
                    ? const BoxConstraints()
                    : const BoxConstraints(maxHeight: 200),
                child: SingleChildScrollView(
                  controller: _scroll,
                  physics: _fullHeight
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  child: MdView(data: content, streaming: false),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
/// 【组淡入（49 版 _ThinkToolsGroupAlpha 原样移植）】
///
/// 首次出现时 0→1 淡入（800ms）；forceExpand 时用 Duration.zero 直接显示。
/// 包 RepaintBoundary：淡入期间组内内容不重绘，省一帧。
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

/// 【内容淡入/淡出（49 版 _ThinkToolsContentVisibility 原样移植）】
///
/// 【为什么不能直接用 if (visible) child】
///   那样折叠时子树瞬间消失 → 视觉上「啪」一下跳掉，没有退场。
///   这里用 _present 标志：
///     · 展开：先 setState(_present=true) 再 forward()
///     · 折叠：reverse()，等动画 dismissed 才把 _present 置 false 摘掉子树
///   代价是折叠期间子树还在（动画完才释放），换来顺滑的退场。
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

  /// 缓存最后一次构建的子树：退场动画期间复用同一棵，不重建。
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
    // 展开中（含退场动画期间）才重建子树；折叠后不重建，省性能。
    if (widget.visible) _body = widget.builder(context);
    return FadeTransition(opacity: _alpha, child: _body);
  }
}
