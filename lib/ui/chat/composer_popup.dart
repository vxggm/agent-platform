// 输入框锚定弹窗通用组件 —— 移植 Operit2 preview.49 的
// InputMenuPopupTransition + ThemeComposerPopupSurface + _popupPlacement。
//
// 【真源】
//   .../agent/AgentInputMenuPopup.dart:82-279  弹簧容器形变（open 420/23，close 620/48）
//   .../operit_ui/composer_chrome.dart:986-1089 surface + 发光边框 + 分层阴影 + radius morph
//   .../agent/AgentChatInputSection.dart:159-181 锚点定位（anchor rect → popup left/bottom）
//
// 【为什么不是底部大 sheet】二代输入框的 tune（三条横线）/ 模型胶囊点开的是
//   锚定在按钮上方的浮层（maxWidth 280 / maxHeight 380），从按钮位置"长出来"，
//   不是从底部滑上来的 sheet。主人明确：加号弹层、模型选择弹层都要改成这种。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation, Tolerance;

import '../../theme/theme_store.dart';

/// 弹簧形变弹窗容器（真源 InputMenuPopupTransition）。builder 直接收到动画值。
class PopupSpringTransition extends StatefulWidget {
  const PopupSpringTransition({
    super.key,
    required this.anchorRect,
    required this.alignment,
    required this.dismiss,
    required this.builder,
    this.popupLeft,
    this.popupWidth,
    this.downward = false,
  });

  final Rect anchorRect;
  final Alignment alignment;
  final ValueNotifier<bool> dismiss;
  final Widget Function(BuildContext context, Animation<double> anim) builder;

  /// 【真源 :241-258】形变动画要用弹窗的真实 left/width 算 origin scale。
  /// 传了就走 scaleX/scaleY 分离形变（从按钮"长出来"），不传退化为统一缩放。
  final double? popupLeft;
  final double? popupWidth;
  final bool downward;

  @override
  State<PopupSpringTransition> createState() => _PopupSpringTransitionState();
}

class _PopupSpringTransitionState extends State<PopupSpringTransition>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _openSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 23.0,
  );
  static const SpringDescription _closeSpring = SpringDescription(
    mass: 1.0,
    stiffness: 620.0,
    damping: 48.0,
  );
  static const Tolerance _openTol = Tolerance(distance: 0.0005, velocity: 0.005);
  static const Tolerance _closeTol = Tolerance(distance: 0.002, velocity: 0.01);

  late final AnimationController _c;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _c = AnimationController.unbounded(vsync: this);
    _c.animateWith(SpringSimulation(_openSpring, 0.0, 1.0, 2.2, tolerance: _openTol));
    widget.dismiss.addListener(_onDismiss);
  }

  void _onDismiss() {
    if (!widget.dismiss.value || _closing || !mounted) return;
    _closing = true;
    _c.animateWith(SpringSimulation(_closeSpring, _c.value, 0.0, -1.6, tolerance: _closeTol));
  }

  @override
  void dispose() {
    widget.dismiss.removeListener(_onDismiss);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rect = widget.anchorRect;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        // 【真源 AgentInputMenuPopup.dart:233-275 逐行照搬】
        //   传了 popupLeft/popupWidth（锚定模式）→ scaleX/scaleY 分离形变，
        //   从按钮位置"长出来"；否则退化为统一 scale（+过冲 1.06）。
        late final double scaleX;
        late final double scaleY;
        late final double dx;
        late final double dy;
        final pLeft = widget.popupLeft;
        final pWidth = widget.popupWidth;
        if (pLeft != null && pWidth != null && pWidth > 0) {
          final originScaleX = (rect.width / pWidth).clamp(0.20, 1.0);
          scaleX = (originScaleX + (1.0 - originScaleX) * t).clamp(0.18, 1.08);
          scaleY = (0.18 + 0.82 * t).clamp(0.10, 1.08);
          if (widget.alignment.x > 0) {
            dx = (rect.right - (pLeft + pWidth)) * (1.0 - t);
          } else if (widget.alignment.x < 0) {
            dx = (rect.left - pLeft) * (1.0 - t);
          } else {
            dx = 0.0;
          }
          dy = (8.0 + rect.height * 0.90) * (1.0 - t);
          if (widget.downward) dy = -dy; // 向下弹出：从锚点位置向下生长
        } else {
          final s = (0.90 + 0.10 * t).clamp(0.20, 1.06);
          scaleX = s;
          scaleY = s;
          dx = 0.0;
          dy = 10.0 * (1.0 - t);
        }
        return Opacity(
          opacity: (_c.value / 0.22).clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(dx, dy),
            child: Transform.scale(
              scaleX: scaleX,
              scaleY: scaleY,
              alignment: widget.alignment,
              child: widget.builder(context, _c),
            ),
          ),
        );
      },
    );
  }
}

/// 弹窗表面（真源 ThemeComposerPopupSurface）：surface + 发光边框 + 双层阴影 +
/// 入场圆角 16→12 + 边框高亮渐隐。
class PopupSurface extends StatelessWidget {
  const PopupSurface({super.key, required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final raw = animation.value.clamp(0.0, 1.0);
    final reveal = Curves.easeOutCubic.transform(
      ((animation.value - 0.08) / 0.44).clamp(0.0, 1.0),
    );
    final glow = 1.0 - ((raw - 0.12) / 0.88).clamp(0.0, 1.0);
    final radius = 16.0 - 4.0 * raw;
    final base = AColors.line.withValues(alpha: 0.8);
    final hi = AColors.accent.withValues(alpha: 0.68);
    return Material(
      color: Colors.transparent,
      child: AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (context, built) => DecoratedBox(
          decoration: BoxDecoration(
            color: AColors.surface,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: Color.lerp(base, hi, glow)!,
              width: 1.0 + 0.35 * glow,
            ),
            boxShadow: const [
              BoxShadow(color: Color(0x1C000000), blurRadius: 18, offset: Offset(0, 6)),
              BoxShadow(color: Color(0x0A000000), blurRadius: 5, offset: Offset(0, 2)),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular((radius - 1).clamp(0, 20)),
            child: Opacity(
              opacity: reveal,
              child: Transform.translate(
                offset: Offset(0, (1.0 - reveal) * 8.0),
                child: built,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 显示锚定在 [anchorKey] 上方的弹窗浮层。点外部关闭，退场播弹簧后 remove。
/// builder 收到 (context, animation, dismiss)，dismiss.value=true 触发退场。
///
/// 【返回值】resultOut.value 或 close(value) 作为 Future 的结果 —— 模型选择器
/// 需要在关闭时把选中的 (profileName, modelId) 回传给调用方（加号面板不需要值）。
Future<T?> showAnchoredPopup<T>({
  required BuildContext context,
  GlobalKey? anchorKey,
  Rect? anchorRect,
  ValueNotifier<bool>? dismissOut,
  ValueNotifier<T?>? resultOut,
  required Widget Function(
    BuildContext context,
    Animation<double> animation,
    ValueNotifier<bool> dismiss,
  ) builder,
  Alignment alignment = Alignment.bottomRight,
  double maxWidth = 300,
  double maxHeight = 420,
  /// true = 从锚点「下方」长出（IDE 顶栏菜单专用）；false = 从锚点上方长出（输入框加号）。
  bool downward = false,
  /// 是否显示全屏透明点击外部关闭层；IDE 顶栏菜单不需要暗色遮罩。
  bool barrier = true,
}) {
  final renderObject = anchorKey?.currentContext?.findRenderObject();
  final media = MediaQuery.of(context);
  final screen = media.size;
  double left, bottom, top, width, maxH;
  Rect resolvedRect;
  if (anchorRect != null) {
    resolvedRect = anchorRect;
  } else if (renderObject is RenderBox && renderObject.hasSize) {
    resolvedRect = renderObject.localToGlobal(Offset.zero) & renderObject.size;
  } else {
    // 锚点没布局好：退化成屏幕底部居中的浮层，不崩。
    resolvedRect = Rect.fromLTWH(screen.width / 2, screen.height - 60, 1, 1);
  }

  // 统一按 resolvedRect 计算定位（真源 _popupPlacement:159-181）。
  final horizontalPad = 12.0 + media.padding.left;
  final rightPad = 12.0 + media.padding.right;
  final availableWidth = screen.width - horizontalPad - rightPad;
  width = availableWidth < maxWidth ? availableWidth : maxWidth;
  final alignEnd = alignment.x > 0;
  final desiredLeft = alignEnd ? resolvedRect.right - width : resolvedRect.left;
  final maxLeft = screen.width - rightPad - width;
  left = desiredLeft.clamp(
    horizontalPad,
    maxLeft < horizontalPad ? horizontalPad : maxLeft,
  ).toDouble();
  if (downward) {
    // 顶栏锚点：浮层顶边紧贴按钮底边 + 4，向下展开，高度受屏幕底部约束。
    top = resolvedRect.bottom + 4;
    bottom = 0;
    maxH = (screen.height - top - media.padding.bottom - 12).clamp(140.0, maxHeight);
  } else {
    top = 0;
    bottom = screen.height - resolvedRect.top + 8;
    maxH = (resolvedRect.top - media.padding.top - 20).clamp(140.0, maxHeight);
  }

  final completer = Completer<T?>();
  final dismiss = dismissOut ?? ValueNotifier<bool>(false);
  OverlayEntry? entry;
  bool _finalized = false;

  // 【关键修复：点其他东西没反应】
  //   之前只有 close() 里手动 remove entry。但模型/加号面板内部选中时
  //   调的是自己的 _close()（只置 dismiss.value=true），绕过 close()，
  //   entry 永远不 remove → 全屏透明遮罩吃掉所有点击。
  //   现在监听 dismiss：只要 value 变 true（无论谁触发），统一 finalize。
  //   Dart 局部函数不能前向引用，用一个 Completer 打破循环：
  //   listener 只置 dismiss 通知，finalize 独立定义在前。
  void finalize() {
    if (_finalized) return;
    _finalized = true;
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      entry?.remove();
      if (!completer.isCompleted) completer.complete(resultOut?.value);
    });
  }

  // listener 里读 dismiss.value 再调 finalize（此时 finalize 已声明）。
  final dismissListener = () {
    // finalize 在上方已声明，这里可以安全引用。
    if (dismiss.value) finalize();
  };
  dismiss.addListener(dismissListener);

  void close([T? value]) {
    if (value != null && resultOut != null) resultOut.value = value;
    if (dismiss.value) return;
    dismiss.value = true; // → _onDismissChanged → finalize
  }
  entry = OverlayEntry(
    builder: (ctx) => Stack(
      children: [
        if (barrier)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => close(),
              child: const SizedBox.expand(),
            ),
          ),
        Positioned(
          left: left,
          top: downward ? top : null,
          bottom: downward ? null : bottom,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width, maxHeight: maxH),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () {}, // 吃掉点击，不穿透关闭
              child: PopupSpringTransition(
                anchorRect: resolvedRect,
                alignment: alignment,
                dismiss: dismiss,
                popupLeft: left,
                popupWidth: width,
                downward: downward,
                builder: (ctx2, anim) => PopupSurface(
                  animation: anim,
                  child: builder(ctx2, anim, dismiss),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
  Overlay.of(context).insert(entry!);
  return completer.future;
}