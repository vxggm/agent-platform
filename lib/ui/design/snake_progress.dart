// 蛇形进度条 —— 一条像蛇一样扭动的线，蛇头沿轨道从 0 爬到终点。
//
// 【视觉】
//   · 轨道：一条浅色水平底线
//   · 蛇身：正弦波扭动的粗线，从头到尾亮度递减（头最亮、尾最淡）
//   · 蛇头：一个发光圆点，位置 = 当前进度（0~1）
//   · 扭动：相位随时间滚动，蛇身持续摆动，像在往前爬
//
// 【多阶段过渡】
//   外部传 progress（0~1）+ phaseColor（各阶段不同颜色），
//   颜色变化用 Color.lerp 平滑过渡，蛇头位置用 Tween 平滑推进。
//   不确定进度段（解析/解包）由外部给一个缓动的 progress，蛇头自己蠕动。
import 'dart:math' as math;

import 'package:flutter/material.dart';

class SnakeProgress extends StatefulWidget {
  const SnakeProgress({
    super.key,
    required this.progress,
    this.color = Colors.blue,
    this.trackColor = const Color(0x1AFFFFFF),
    this.height = 22,
  });

  /// 0~1，蛇头位置。
  final double progress;

  /// 蛇身颜色（阶段色）。
  final Color color;

  /// 轨道底色。
  final Color trackColor;

  final double height;

  @override
  State<SnakeProgress> createState() => _SnakeProgressState();
}

class _SnakeProgressState extends State<SnakeProgress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  /// 平滑推进的进度（避免阶段跳变时蛇头瞬移）。
  double _shown = 0;

  @override
  void didUpdateWidget(covariant SnakeProgress old) {
    super.didUpdateWidget(old);
    // 进度回退（新任务重来）时直接重置，否则向前平滑靠拢。
    if (widget.progress < _shown) {
      _shown = widget.progress;
    }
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
        // 每帧向目标进度靠拢 18%，形成平滑爬行
        _shown += (widget.progress - _shown) * 0.18;
        return CustomPaint(
          size: Size(double.infinity, widget.height),
          painter: _SnakePainter(
            progress: _shown.clamp(0.0, 1.0),
            phase: _c.value * math.pi * 2,
            color: widget.color,
            trackColor: widget.trackColor,
          ),
        );
      },
    );
  }
}

class _SnakePainter extends CustomPainter {
  _SnakePainter({
    required this.progress,
    required this.phase,
    required this.color,
    required this.trackColor,
  });

  final double progress;
  final double phase;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final midY = size.height / 2;
    final amplitude = size.height * 0.28;
    final left = 4.0;
    final right = size.width - 4;
    final span = right - left;

    // ---- 轨道底线 ----
    final track = Paint()
      ..color = trackColor
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(left, midY), Offset(right, midY), track);

    if (span <= 0) return;

    // 蛇尾长度：占整条轨道的固定比例，头到 tail 之间才有蛇身
    final headX = left + span * progress;
    final tailLen = span * 0.28;
    final tailX = math.max(left, headX - tailLen);
    if (headX <= tailX + 0.5) return;

    // ---- 蛇身：正弦波，从头到尾亮度递减 ----
    const segments = 60;
    final step = (headX - tailX) / segments;
    for (var i = 0; i < segments; i++) {
      final t0 = i / segments; // 0 = 尾, 1 = 头
      final t1 = (i + 1) / segments;
      final x0 = tailX + step * i;
      final x1 = tailX + step * (i + 1);
      // 相位沿身体推进 + 整体滚动 → 像蛇在爬
      final y0 = midY +
          math.sin(t0 * math.pi * 3 - phase) * amplitude * (0.4 + 0.6 * t0);
      final y1 = midY +
          math.sin(t1 * math.pi * 3 - phase) * amplitude * (0.4 + 0.6 * t1);
      // 头亮尾淡
      final alpha = (0.15 + 0.85 * t0 * t0).clamp(0.0, 1.0);
      final segPaint = Paint()
        ..color = color.withValues(alpha: alpha)
        ..strokeWidth = 2.5 + 2.5 * t0
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(x0, y0), Offset(x1, y1), segPaint);
    }

    // ---- 蛇头：发光圆点 ----
    final headY = midY + math.sin(math.pi * 3 - phase) * amplitude;
    // 外圈光晕
    canvas.drawCircle(
      Offset(headX, headY),
      9,
      Paint()..color = color.withValues(alpha: 0.18),
    );
    canvas.drawCircle(
      Offset(headX, headY),
      5,
      Paint()..color = color,
    );
    canvas.drawCircle(
      Offset(headX, headY),
      2,
      Paint()..color = Colors.white.withValues(alpha: 0.9),
    );
  }

  @override
  bool shouldRepaint(covariant _SnakePainter old) =>
      old.progress != progress ||
      old.phase != phase ||
      old.color != color ||
      old.trackColor != trackColor;
}
