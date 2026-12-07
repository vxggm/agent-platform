// 曲线进度条 —— 一条固定蜿蜒的曲线，进度沿曲线从起点画到终点。
//
// 【2026-12-07 重做】旧版是"蛇"：直线轨道 + 正弦扭动蛇身（头大尾细），
//   主人吐槽"精子一样的蛇，太抽象太难看"。
//   新版 = 一条固定的贝塞尔曲线路径（像蜿蜒的山路/小溪），
//   已完成段用彩色沿曲线铺到当前进度，终点一个光点。没有尾巴、没有扭动。
//   progress 0→1 就是把曲线从左到右逐渐点亮到终点。
import 'dart:math' as math;

import 'package:flutter/material.dart';

class SnakeProgress extends StatefulWidget {
  const SnakeProgress({
    super.key,
    required this.progress,
    this.color = Colors.blue,
    this.trackColor = const Color(0x1AFFFFFF),
    this.height = 28,
  });

  /// 0~1，沿曲线画到的位置。
  final double progress;

  /// 已完成段颜色（阶段色）。
  final Color color;

  /// 曲线轨道底色。
  final Color trackColor;

  final double height;

  @override
  State<SnakeProgress> createState() => _SnakeProgressState();
}

class _SnakeProgressState extends State<SnakeProgress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  /// 平滑推进的进度（阶段跳变时曲线头不瞬移）。
  double _shown = 0;

  @override
  void didUpdateWidget(covariant SnakeProgress old) {
    super.didUpdateWidget(old);
    if (widget.progress < _shown) _shown = widget.progress;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        _shown += (widget.progress - _shown) * 0.15;
        return CustomPaint(
          size: Size(double.infinity, widget.height),
          painter: _CurveProgressPainter(
            progress: _shown.clamp(0.0, 1.0),
            pulse: _c.value,
            color: widget.color,
            trackColor: widget.trackColor,
          ),
        );
      },
    );
  }
}

class _CurveProgressPainter extends CustomPainter {
  _CurveProgressPainter({
    required this.progress,
    required this.pulse,
    required this.color,
    required this.trackColor,
  });

  final double progress;
  final double pulse;
  final Color color;
  final Color trackColor;

  /// 固定蜿蜒曲线：起点 (0, mid) → 波峰 → 波谷 → 波峰 → 终点 (1, mid)。
  /// 用正弦包络，两端收敛到中线，中间蜿蜒。
  Offset _point(double t, double width, double height) {
    final mid = height / 2;
    final amp = height * 0.32;
    // 两端 sin(pi*t) => 0，中间最大；再乘 2.5 个周期的蜿蜒
    final envelope = math.sin(math.pi * t);
    final wave = math.sin(t * math.pi * 3.0);
    final x = 4.0 + (width - 8.0) * t;
    final y = mid - wave * envelope * amp;
    return Offset(x, y);
  }

  void _strokePath(Canvas canvas, double width, double height, double from,
      double to, Paint paint) {
    if (to <= from) return;
    const steps = 160;
    final path = Path();
    final start = _point(from, width, height);
    path.moveTo(start.dx, start.dy);
    for (var i = 1; i <= steps; i++) {
      final t = from + (to - from) * (i / steps);
      final p = _point(t, width, height);
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(path, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // ---- 底轨：整条蜿蜒曲线（浅色）----
    _strokePath(
      canvas,
      w,
      h,
      0,
      1,
      Paint()
        ..color = trackColor
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );

    if (progress <= 0) return;

    // ---- 已完成段：沿同一条曲线铺到 progress（彩色）----
    _strokePath(
      canvas,
      w,
      h,
      0,
      progress,
      Paint()
        ..color = color
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );

    // ---- 终点光点：脉冲呼吸 ----
    final head = _point(progress, w, h);
    final breathe = 1.0 + 0.18 * math.sin(pulse * math.pi * 2);
    canvas.drawCircle(
      head,
      10 * breathe,
      Paint()..color = color.withValues(alpha: 0.18),
    );
    canvas.drawCircle(
      head,
      6,
      Paint()..color = color,
    );
    canvas.drawCircle(
      head,
      2.5,
      Paint()..color = Colors.white.withValues(alpha: 0.95),
    );
  }

  @override
  bool shouldRepaint(covariant _CurveProgressPainter old) =>
      old.progress != progress ||
      old.pulse != pulse ||
      old.color != color ||
      old.trackColor != trackColor;
}