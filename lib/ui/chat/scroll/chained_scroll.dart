// 链式滚动控制器 —— 移植自 Operit2 ChainedScrollController。
//
// 【真源】
//   Operit2-2.0.0-preview.44/apps/flutter/app/lib/ui/common/interactions/
//     ChainedScrollController.dart（412 行）
//
// 【这个文件解决什么问题（真实的体感 bug）】
//   对话页里有嵌套滚动：
//     外层 = 消息列表（纵向滚）
//     内层 = 代码块（横向滚）/ 长表格（横向滚）/ 思考预览区（纵向限高滚）
//   Flutter 默认行为：手势落在内层，内层滚到边界后**不往下传**，
//   手指继续滑但页面不动 —— 用户感觉「卡死了」。
//   Operit2 的做法：内层滚到边界后，把剩余滚动量转交给父级。
//
// 【三层机制】
//   ① ChainedScrollController
//      自定义 ScrollPosition：pointerScroll / applyUserOffset 溢出的部分
//      转给祖先 ScrollPosition
//   ② ChainedScrollScope
//      给整个子树换 ScrollBehavior，接管「普通 ScrollController」的情况
//      （因为内层可能是别人的 controller，我们改不了它的 Position）
//   ③ _ScrollHandoffCoordinator
//      处理鼠标滚轮信号与惯性甩动的转交（否则一次滚轮会被两级都消费）
//
// 【移植改动】
//   原样保留全部逻辑。这是纯 Flutter 框架层机制，
//   没有 Operit2 业务依赖，可以 1:1 使用。
import 'dart:async';

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 内容到边界后把剩余滚动交给祖先的 ScrollController。
class ChainedScrollController extends ScrollController {
  ChainedScrollController({super.debugLabel});

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return ChainedScrollPosition(
      // 内层不能有回弹，否则会吃掉本该属于父级的位移
      physics: ClampingScrollPhysics(parent: physics),
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

class ChainedScrollPosition extends ScrollPositionWithSingleContext {
  ChainedScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  Iterable<ScrollPosition> get _ancestors =>
      _scrollAncestors(context, axisDirection);

  double _directionFactor(ScrollPosition position) =>
      _axisFactor(axisDirection, position.axisDirection);

  ScrollPosition? _forward(double delta) =>
      _forwardScroll(context, this, delta);

  /// 供 _forwardScroll 调用（同类 Position 直接滚，不重复转发）。
  void pointerScrollLocally(double delta) => super.pointerScroll(delta);

  @override
  void pointerScroll(double delta) {
    // 新的滚轮输入同时抢走父级的惯性（否则父级还在甩，用户已经想换方向）
    for (final parent in _ancestors) {
      if (parent is ScrollPositionWithSingleContext &&
          parent.isScrollingNotifier.value) {
        parent.goIdle();
      }
    }
    final before = pixels;
    super.pointerScroll(delta);
    _forward(delta - (pixels - before));
  }

  @override
  void applyUserOffset(double delta) {
    final movement = -physics.applyPhysicsToUserOffset(this, delta);
    final before = pixels;
    super.applyUserOffset(delta);
    _forward(movement - (pixels - before));
  }

  @override
  double setPixels(double newPixels) {
    final ballistic = activity is BallisticScrollActivity;
    final velocity = activity?.velocity ?? 0;
    final overscroll = super.setPixels(newPixels);
    if (ballistic && overscroll != 0) {
      final parent = _forward(overscroll);
      if (parent is ScrollPositionWithSingleContext) {
        parent.goBallistic(velocity * _directionFactor(parent));
      }
    }
    return overscroll;
  }

  @override
  void goBallistic(double velocity) {
    // 拖动已经到边界后起甩：直接把甩动交给父级
    if (velocity != 0 &&
        ((velocity < 0 && pixels <= minScrollExtent) ||
            (velocity > 0 && pixels >= maxScrollExtent))) {
      for (final parent in _ancestors) {
        final parentVelocity = velocity * _directionFactor(parent);
        final hasRoom = parentVelocity < 0
            ? parent.pixels > parent.minScrollExtent
            : parent.pixels < parent.maxScrollExtent;
        if (hasRoom && parent is ScrollPositionWithSingleContext) {
          parent.goBallistic(parentVelocity);
          break;
        }
      }
      super.goBallistic(0);
      return;
    }
    super.goBallistic(velocity);
  }
}

/// 自带链式滚动的单子滚动视图（用于思考预览这类限高区）。
class ChainedSingleChildScrollView extends StatefulWidget {
  const ChainedSingleChildScrollView({super.key, required this.child});

  final Widget child;

  @override
  State<ChainedSingleChildScrollView> createState() =>
      _ChainedSingleChildScrollViewState();
}

class _ChainedSingleChildScrollViewState
    extends State<ChainedSingleChildScrollView> {
  final _controller = ChainedScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      controller: _controller,
      primary: false,
      child: widget.child,
    );
  }
}

/// 向上找所有同轴、可滚动的祖先 Position。
Iterable<ScrollPosition> _scrollAncestors(
  ScrollContext context,
  AxisDirection direction,
) sync* {
  var ancestor = Scrollable.maybeOf(context.storageContext);
  while (ancestor != null) {
    final position = ancestor.position;
    if (axisDirectionToAxis(position.axisDirection) ==
            axisDirectionToAxis(direction) &&
        position.hasContentDimensions &&
        position.physics.shouldAcceptUserOffset(position)) {
      yield position;
    }
    ancestor = Scrollable.maybeOf(ancestor.context);
  }
}

double _axisFactor(AxisDirection source, AxisDirection target) =>
    axisDirectionIsReversed(source) == axisDirectionIsReversed(target) ? 1 : -1;

/// 把滚动量沿祖先链逐级转交，返回最后真正移动的那个。
ScrollPosition? _forwardScroll(
  ScrollContext context,
  ScrollPosition source,
  double delta,
) {
  ScrollPosition? lastMoved;
  for (final parent in _scrollAncestors(context, source.axisDirection)) {
    if (delta.abs() < precisionErrorTolerance) break;
    final factor = _axisFactor(source.axisDirection, parent.axisDirection);
    final before = parent.pixels;
    if (parent is ChainedScrollPosition) {
      parent.pointerScrollLocally(delta * factor);
    } else {
      parent.pointerScroll(delta * factor);
    }
    final consumed = (parent.pixels - before) * factor;
    if (consumed != 0) lastMoved = parent;
    delta -= consumed;
  }
  return lastMoved;
}

/// 给子树换上「会转交滚动」的 ScrollBehavior。
///
/// 【为什么还需要这个】
///   内层滚动视图可能用的是别人创建的普通 ScrollController
///   （比如 MdCodeBlock 里的横向滚动），我们换不掉它的 Position，
///   只能在 ScrollBehavior 层拦截手势/通知做转交。
class ChainedScrollScope extends StatefulWidget {
  const ChainedScrollScope({super.key, required this.child});

  final Widget child;

  @override
  State<ChainedScrollScope> createState() => _ChainedScrollScopeState();
}

class _ChainedScrollScopeState extends State<ChainedScrollScope> {
  final _coordinator = _ScrollHandoffCoordinator();

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
        behavior: _HandoffScrollBehavior(
          ScrollConfiguration.of(context),
          _coordinator,
        ),
        child: widget.child,
      );
}

class _ScrollHandoffCoordinator {
  final _claimedSignals = Expando<bool>();
  final _userScrolls = Expando<bool>();

  /// 处理鼠标滚轮：保证一次滚轮事件只被整条链消费一次。
  void pointerSignal(
    ScrollableState scrollable,
    PointerSignalEvent event,
    Set<LogicalKeyboardKey> axisModifiers,
  ) {
    if (event is! PointerScrollEvent) return;
    final original = event.original ?? event;
    if (_claimedSignals[original] == true) return;
    final source = scrollable.position;
    if (!source.hasContentDimensions ||
        !source.physics.shouldAcceptUserOffset(source)) {
      return;
    }
    var axis = axisDirectionToAxis(source.axisDirection);
    if (event.kind == PointerDeviceKind.mouse &&
        HardwareKeyboard.instance.logicalKeysPressed.any(
          axisModifiers.contains,
        )) {
      axis = flipAxis(axis);
    }
    var delta =
        axis == Axis.vertical ? event.scrollDelta.dy : event.scrollDelta.dx;
    if (axisDirectionIsReversed(source.axisDirection)) delta = -delta;
    if (delta == 0 ||
        (source.pixels + delta)
                .clamp(source.minScrollExtent, source.maxScrollExtent) ==
            source.pixels) {
      return;
    }
    // 命中测试最先到达最内层，所有包装层共享这个标记，
    // 保证三级嵌套时事件只被对账一次
    _claimedSignals[original] = true;
    if (source is ChainedScrollPosition) return;
    final positions = [
      source,
      ..._scrollAncestors(scrollable, source.axisDirection),
    ];
    for (final parent in positions.skip(1)) {
      if (parent is ScrollPositionWithSingleContext &&
          parent.isScrollingNotifier.value) {
        parent.goIdle();
      }
    }
    final offsets = [for (final position in positions) position.pixels];
    scheduleMicrotask(() {
      if (!scrollable.mounted || !identical(scrollable.position, source)) {
        return;
      }
      var remainder = delta;
      for (var index = 0; index < positions.length; index++) {
        final position = positions[index];
        remainder -= (position.pixels - offsets[index]) *
            _axisFactor(source.axisDirection, position.axisDirection);
      }
      // 普通 pointerScroll 会被 Flutter 先行 clamp，
      // 所以在这里补上剩余的滚动量
      if (remainder.abs() >= precisionErrorTolerance) {
        _forwardScroll(scrollable, source, remainder);
      }
    });
  }

  /// 处理拖动/惯性到边界后的转交。
  bool notification(
    ScrollableState scrollable,
    ScrollNotification notification,
  ) {
    final source = scrollable.position;
    final origin = notification.context;
    if (source is ChainedScrollPosition ||
        origin == null ||
        Scrollable.maybeOf(origin)?.position != source) {
      return false;
    }
    if (notification is ScrollStartNotification) {
      _userScrolls[source] = notification.dragDetails != null;
    } else if (notification is OverscrollNotification &&
        _userScrolls[source] == true) {
      final parent =
          _forwardScroll(scrollable, source, notification.overscroll);
      if (parent is ScrollPositionWithSingleContext &&
          notification.velocity != 0) {
        parent.goBallistic(
          notification.velocity *
              _axisFactor(source.axisDirection, parent.axisDirection),
        );
        // 下一级普通视口要继续转交同一个惯性
        _userScrolls[parent] = true;
      }
      return parent != null;
    } else if (notification is ScrollEndNotification) {
      final velocity = notification.dragDetails?.primaryVelocity ?? 0;
      if (_userScrolls[source] == true && velocity != 0) {
        final direction =
            axisDirectionIsReversed(source.axisDirection) ? 1 : -1;
        final scrollVelocity = velocity * direction;
        if ((scrollVelocity < 0 && source.pixels <= source.minScrollExtent) ||
            (scrollVelocity > 0 && source.pixels >= source.maxScrollExtent)) {
          for (final parent
              in _scrollAncestors(scrollable, source.axisDirection)) {
            final targetVelocity = scrollVelocity *
                _axisFactor(source.axisDirection, parent.axisDirection);
            final hasRoom = targetVelocity < 0
                ? parent.pixels > parent.minScrollExtent
                : parent.pixels < parent.maxScrollExtent;
            if (hasRoom && parent is ScrollPositionWithSingleContext) {
              parent.goBallistic(targetVelocity);
              _userScrolls[parent] = true;
              break;
            }
          }
        }
      }
      _userScrolls[source] = null;
    }
    return false;
  }
}

class _HandoffScrollBehavior extends ScrollBehavior {
  const _HandoffScrollBehavior(this.delegate, this.coordinator);

  final ScrollBehavior delegate;
  final _ScrollHandoffCoordinator coordinator;

  @override
  Set<PointerDeviceKind> get dragDevices => delegate.dragDevices;
  @override
  Set<LogicalKeyboardKey> get pointerAxisModifiers =>
      delegate.pointerAxisModifiers;
  @override
  TargetPlatform getPlatform(BuildContext context) =>
      delegate.getPlatform(context);
  @override
  MultitouchDragStrategy getMultitouchDragStrategy(BuildContext context) =>
      delegate.getMultitouchDragStrategy(context);
  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) =>
      delegate.velocityTrackerBuilder(context);
  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) =>
      delegate.getKeyboardDismissBehavior(context);

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    final physics = delegate.getScrollPhysics(context);
    final widget = context.widget;
    return widget is Scrollable &&
            axisDirectionToAxis(widget.axisDirection) == Axis.vertical
        ? ClampingScrollPhysics(parent: physics)
        : physics;
  }

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) =>
      delegate.buildScrollbar(context, child, details);

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final decorated = delegate.buildOverscrollIndicator(context, child, details);
    if (context is! StatefulElement || context.state is! ScrollableState) {
      return decorated;
    }
    final scrollable = context.state as ScrollableState;
    return Listener(
      onPointerSignal: (event) =>
          coordinator.pointerSignal(scrollable, event, pointerAxisModifiers),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) =>
            coordinator.notification(scrollable, notification),
        child: decorated,
      ),
    );
  }

  @override
  bool shouldNotify(covariant _HandoffScrollBehavior oldDelegate) =>
      delegate != oldDelegate.delegate ||
      coordinator != oldDelegate.coordinator;
}