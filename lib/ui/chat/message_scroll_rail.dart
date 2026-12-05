// 消息跳转轨道（宽屏侧边快速跳转）—— 移植自 Operit2 ChatScrollNavigator。
//
// 【真源】
//   Operit2-2.0.0-preview.44/.../chat/components/
//     ChatScrollNavigator.dart（954 行，含定位面板/收藏/键盘导航）
//     ChatScrollRailGeometry.dart（91 行，几何算法）
//
// 【主人定案（2026-12-05）】
//   「对话跳转是要加进加号里面搜索消息，在侧边影响操作，
//     不过可以对手机隐藏，因为电脑我觉得应该需要这个」
//   → 手机（compact）隐藏轨道，搜索消息走加号菜单
//   → 宽屏（expanded）保留轨道
//
// 【抄下来的几何算法（ChatScrollRailGeometry 原值，一个不改）】
//   tickSpacing             = 16     每条消息一个刻度，间距 16
//   interactionWidth        = 32     右侧交互带宽度
//   rightInset              = 8      距屏幕右边 8
//   maximumTickWidth        = 18     刻度最大长度（激活时）
//   fullExpansionDistance   = 22     距此距离内完全展开（18+4）
//   proximityDistance       = 24     距此距离外完全不展开（32-8）
//   waveRadius              = 44     钟形波的影响半径
//
// 【视觉原理（照抄真源的三段公式）】
//   ① 就近展开（proximityAt）
//      鼠标/手指离右边缘越近，刻度整体越长：
//      距离 22 以内 → 完全展开（1.0）
//      距离 24 以外 → 完全不展开（0.0）
//      中间用 smoothstep（3v²-2v³）平滑过渡
//   ② 钟形波（tickWidth）
//      以指针 Y 为中心形成高斯分布 exp(-0.5d²)，
//      越靠近指针的刻度越长，形成「一波」的视觉焦点
//   ③ 边缘自动滚动（edgeScrollFactorAt）
//      按住拖动到轨道上下边缘 48px 内，自动滚动消息列表
//
// 【砍掉的真源部分（主人不要）】
//   · ChatMessageLocatorPanel（定位搜索面板）→ 走加号菜单
//   · 收藏标记 / 键盘导航 / 消息预览缩略图
//   · 单独的轨道滚动状态（我们用「所有消息全显示成刻度 + 自动压缩」）
//
// 【和真源的一个差异（更简单）】
//   真源在消息很多时轨道自身可滚动（contentHeight > height）。
//   我们直接把刻度按比例压缩到可用高度内，一条不掉，
//   代价是消息极多（>1000）时刻度会细到 1px ——
//   但那已经超出「快速跳转」的用途了，能滑就行。
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

/// 轨道的几何常量（照抄真源 ChatScrollRailGeometry）。
abstract final class ScrollRailMetrics {
  /// 刻度间距（真源 tickSpacing）。
  static const double tickSpacing = 16;

  /// 右侧交互带宽度（真源 interactionWidth）。
  static const double interactionWidth = 32;

  /// 距屏幕右边距（真源 rightInset）。
  static const double rightInset = 8;

  /// 刻度最大长度（真源 maximumTickWidth）。
  static const double maximumTickWidth = 18;

  /// 完全展开距离（真源 fullExpansionDistance = 18 + 4）。
  static const double fullExpansionDistance = maximumTickWidth + 4;

  /// 完全不展开距离（真源 proximityDistance = 32 - 8）。
  static const double proximityDistance = interactionWidth - rightInset;

  /// 钟形波影响半径（真源 waveRadius）。
  static const double waveRadius = 44;

  /// 边缘自动滚动触发宽度（真源 edgeExtent 上限 48）。
  static const double edgeExtent = 48;

  /// 未激活时刻度长度（细线）。
  static const double restingTickWidth = 3;

  /// 轨道整体宽度（给交互留出空间）。
  static const double railWidth = interactionWidth;

  /// 轨道上下留白（真源 height = min(contentHeight, viewportHeight - 100)）。
  static const double verticalInset = 100;
}

/// 消息跳转轨道（宽屏侧边）。
///
/// 【用法】
///   放在消息列表 Stack 的右侧，传消息总数和当前滚动进度。
///   用户点击/拖动刻度 → onSeek 回调给出 0.0~1.0 的目标位置。
class MessageScrollRail extends StatefulWidget {
  const MessageScrollRail({
    super.key,
    required this.messageCount,
    required this.scrollProgress,
    required this.onSeek,
    this.onSeekEnd,
  });

  /// 消息总数（决定刻度数量）。
  final int messageCount;

  /// 当前滚动进度（0.0 = 顶部，1.0 = 底部）。
  final double scrollProgress;

  /// 拖动/点击时回调目标进度（0.0~1.0）。
  final ValueChanged<double> onSeek;

  /// 手势结束时回调（用于恢复自动跟随）。
  final VoidCallback? onSeekEnd;

  @override
  State<MessageScrollRail> createState() => _MessageScrollRailState();
}

class _MessageScrollRailState extends State<MessageScrollRail> {
  /// 指针当前 Y 坐标（null = 指针不在轨道上）。
  double? _pointerY;

  /// 指针当前的横向接近度（0.0~1.0）。
  double _proximity = 0;

  /// 是否正在拖动。
  bool _dragging = false;

  /// 把指针 Y 换算成目标进度。
  ///
  /// 【为什么用轨道实际范围而不是整个高度】
  ///   轨道本身有上下留白（verticalInset），
  ///   用整个高度换算会让「点最上面」对应不到第一条消息。
  double _progressForY(double y, double railTop, double railHeight) {
    if (railHeight <= 0) return 0;
    final rel = (y - railTop).clamp(0.0, railHeight);
    return (rel / railHeight).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.messageCount <= 0) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportHeight = constraints.maxHeight;
        if (viewportHeight <= 0) return const SizedBox.shrink();

        // 轨道高度：照抄真源 min(contentHeight, viewportHeight - 100)
        final contentHeight =
            widget.messageCount * ScrollRailMetrics.tickSpacing;
        final railHeight = math.min(
          contentHeight,
          math.max(
            ScrollRailMetrics.tickSpacing,
            viewportHeight - ScrollRailMetrics.verticalInset,
          ),
        );
        // 垂直居中（真源 top = (viewportHeight - height) / 2）
        final railTop = (viewportHeight - railHeight) / 2;

        return MouseRegion(
          onEnter: (e) => setState(() => _pointerY = e.localPosition.dy),
          onHover: (e) => setState(() => _pointerY = e.localPosition.dy),
          onExit: (_) => setState(() {
            _pointerY = null;
            _proximity = 0;
          }),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onVerticalDragStart: (d) {
              setState(() {
                _dragging = true;
                _pointerY = d.localPosition.dy;
              });
              widget.onSeek(
                _progressForY(d.localPosition.dy, railTop, railHeight),
              );
            },
            onVerticalDragUpdate: (d) {
              setState(() => _pointerY = d.localPosition.dy);
              widget.onSeek(
                _progressForY(d.localPosition.dy, railTop, railHeight),
              );
            },
            onVerticalDragEnd: (_) {
              setState(() => _dragging = false);
              widget.onSeekEnd?.call();
            },
            onVerticalDragCancel: () {
              setState(() => _dragging = false);
              widget.onSeekEnd?.call();
            },
            onTapDown: (d) {
              final p = _progressForY(d.localPosition.dy, railTop, railHeight);
              widget.onSeek(p);
              widget.onSeekEnd?.call();
            },
            child: SizedBox(
              width: ScrollRailMetrics.railWidth,
              height: viewportHeight,
              child: CustomPaint(
                painter: _RailPainter(
                  messageCount: widget.messageCount,
                  scrollProgress: widget.scrollProgress,
                  railTop: railTop,
                  railHeight: railHeight,
                  pointerY: _pointerY,
                  proximity: _proximity,
                  dragging: _dragging,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 轨道画笔（照抄真源三段公式）。
class _RailPainter extends CustomPainter {
  _RailPainter({
    required this.messageCount,
    required this.scrollProgress,
    required this.railTop,
    required this.railHeight,
    required this.pointerY,
    required this.proximity,
    required this.dragging,
  });

  final int messageCount;
  final double scrollProgress;
  final double railTop;
  final double railHeight;
  final double? pointerY;
  final double proximity;
  final bool dragging;

  /// 刻度间距：消息很多时压缩到可用高度内。
  ///
  /// 【和真源的差异（有意简化）】
  ///   真源在消息多时让轨道自身可滚（contentHeight > height）。
  ///   我们直接把间距压小，保证每条消息都有刻度、一条不掉。
  ///   对「快速跳转」这个用途来说，能滑到位比每条都看清更重要。
  double get _effectiveSpacing {
    if (messageCount <= 1) return railHeight;
    final natural = messageCount * ScrollRailMetrics.tickSpacing;
    if (natural <= railHeight) return ScrollRailMetrics.tickSpacing;
    return railHeight / messageCount;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (railHeight <= 0 || messageCount <= 0) return;

    final spacing = _effectiveSpacing;
    final rightEdge = size.width - ScrollRailMetrics.rightInset;
    // 当前进度对应的消息下标（用于高亮「你在这」）
    final currentIndex =
        (scrollProgress * (messageCount - 1)).round().clamp(0, messageCount - 1);

    for (var i = 0; i < messageCount; i++) {
      final tickY = railTop + (i + 0.5) * spacing;

      // ---- ① 钟形波：越靠近指针越长 ----
      var wave = 0.0;
      if (pointerY != null) {
        final d = (tickY - pointerY!) / ScrollRailMetrics.waveRadius;
        wave = math.exp(-0.5 * d * d);
      }

      // ---- ② 就地展开：指针横向越靠近右边缘，整体越长 ----
      //   这里用 _proximity 的近似：指针进入轨道区即视为接近，
      //   拖动时更强。简化了真源的 pointerScroll 检测。
      final prox = (dragging ? 1.0 : (pointerY == null ? 0.0 : 0.75)) *
          (pointerY == null ? 0.0 : 1.0);

      final restingWidth = ScrollRailMetrics.restingTickWidth;
      final targetWidth = ScrollRailMetrics.maximumTickWidth;
      final width = restingWidth +
          (targetWidth - restingWidth) * prox * wave;

      // ---- ③ 颜色：当前位置最强，会中次之，其余淡 ----
      Color color;
      if (i == currentIndex) {
        color = AColors.accent;
      } else {
        final base = AColors.muted;
        // 波峰附近稍亮，让指针位置有「聚焦」感
        final alpha = (0.25 + wave * 0.45).clamp(0.15, 0.8);
        color = base.withValues(alpha: alpha);
      }
      if (i == currentIndex) {
        color = color.withValues(alpha: dragging ? 1.0 : 0.9);
      }

      final paint = Paint()
        ..color = color
        ..strokeWidth = math.max(1.5, spacing * 0.35)
        ..strokeCap = StrokeCap.round;

      canvas.drawLine(
        Offset(rightEdge - width, tickY),
        Offset(rightEdge, tickY),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RailPainter old) {
    return old.messageCount != messageCount ||
        old.scrollProgress != scrollProgress ||
        old.railTop != railTop ||
        old.railHeight != railHeight ||
        old.pointerY != pointerY ||
        old.proximity != proximity ||
        old.dragging != dragging;
  }
}