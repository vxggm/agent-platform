// 思考强度进度条 —— 照一代 ThinkingQualitySlider.kt + 49 版 AgentThinkingSliderRow。
//
// 【一代真源（参考目录）】
//   .参考源码Agent终端型/operit/Operit-main/.../input/common/ThinkingQualitySlider.kt
//     样式：速度图标 + 标签 + 当前档位名（顶），渐变填充轨道 + 圆点刻度（中），
//           每档文字标签（底）；拖动时 shimmer 流光。
// 【49 版真源（动画蓝本）】
//   AgentModelSelectorPopup.dart:613-906 _AgentThinkingSliderRowState
//     _morphDuration 380ms（档位切换整体过渡）、_positionDuration 160ms
//     拖动时 _position.value = fraction（**跟手，连续，不 snap**）；
//     外部改档位才 animateTo（平滑过渡）——这正是"一代切换缺动画"要补的。
//
// 【主人要求】
//   · 进度条样式（不是一排胶囊）
//   · 平滑（外部改档位有动画）
//   · 支持拖动，拖到哪里是哪里（连续 thumb，不硬性吸附到档位节点）
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../../theme/theme_store.dart';

/// 思考强度进度条。
/// [value] 当前档位索引；[labels] 档位名列表；拖动结束回调 [onChanged]。
/// 拖动过程中 thumb 位置由内部 _position 连续控制（跟手），松手才吸附到最近档位。
class ThinkingQualitySlider extends StatefulWidget {
  const ThinkingQualitySlider({
    super.key,
    required this.labels,
    required this.value,
    required this.onChanged,
    this.offStop = false,
  });

  final List<String> labels;
  final int value;
  final ValueChanged<int> onChanged;

  /// 第一档是否代表"关闭"（关闭时轨道收起、不显示 thumb）。
  final bool offStop;

  @override
  State<ThinkingQualitySlider> createState() => _ThinkingQualitySliderState();
}

class _ThinkingQualitySliderState extends State<ThinkingQualitySlider>
    with SingleTickerProviderStateMixin {
  static const Duration _morphDuration = Duration(milliseconds: 380);
  static const Duration _positionDuration = Duration(milliseconds: 160);
  static const Curve _curve = Curves.easeOutCubic;

  late final AnimationController _morph; // 0..1 开/关整体过渡
  late final AnimationController _position; // 0..1 thumb 连续位置
  late final Listenable _animations;

  int _stop = 0;
  bool _dragging = false;
  bool _shimmer = false;

  bool get _on => !(widget.offStop && _stop == 0);

  @override
  void initState() {
    super.initState();
    _stop = widget.value.clamp(0, widget.labels.length - 1);
    _morph = AnimationController(
      vsync: this,
      duration: _morphDuration,
      value: _on ? 1 : 0,
    );
    _position = AnimationController(
      vsync: this,
      value: _fractionOf(_stop),
    );
    _animations = Listenable.merge([_morph, _position]);
  }

  double _fractionOf(int stop) {
    final last = widget.labels.length - 1;
    return last <= 0 ? 0 : stop / last;
  }

  @override
  void didUpdateWidget(covariant ThinkingQualitySlider old) {
    super.didUpdateWidget(old);
    final scaleChanged = old.labels.length != widget.labels.length ||
        old.offStop != widget.offStop;
    // 外部改档位（不是我们刚回调出去的确认）→ 平滑过渡补动画。
    final selectionChanged =
        !_dragging && old.value != widget.value && _stop != widget.value;
    if (scaleChanged || selectionChanged) {
      _stop = widget.value.clamp(0, widget.labels.length - 1);
      _sync();
    }
  }

  void _sync() {
    if (_on) {
      _position.animateTo(
        _fractionOf(_stop),
        duration: _positionDuration,
        curve: _curve,
      );
      _morph.forward();
    } else {
      _position.stop();
      _morph.reverse();
    }
  }

  /// 拖到哪里是哪里：直接把 fraction 写入 position，不吸附。
  void _applyPosition(double dx, double trackWidth) {
    final last = widget.labels.length - 1;
    // 轨道左右各留 13px 给 thumb 半径，thumb 中心在这个区间连续移动。
    const inset = 13.0;
    final usable = (trackWidth - inset * 2).clamp(1.0, double.infinity);
    final fraction = ((dx - inset) / usable).clamp(0.0, 1.0).toDouble();
    if (_dragging) {
      // 跟手：连续写值，不 round。
      _position.value = fraction;
    }
    final next = (fraction * last).round().clamp(0, last);
    if (next != _stop) {
      HapticFeedback.selectionClick();
      setState(() => _stop = next);
    }
  }

  void _finishDrag() {
    if (!_dragging) return;
    setState(() {
      _dragging = false;
      _shimmer = false;
    });
    // 松手才吸附到最近档位，带 160ms 动画。
    _position.animateTo(
      _fractionOf(_stop),
      duration: _positionDuration,
      curve: _curve,
    );
    widget.onChanged(_stop);
  }

  @override
  void dispose() {
    _morph.dispose();
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final last = widget.labels.length - 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // ---- 顶行：速度图标 + "思考强度" + 当前档位名 ----
        Row(
          children: [
            Icon(
              Icons.speed,
              size: 16,
              color: _on ? AColors.accent : AColors.muted,
            ),
            const SizedBox(width: 6),
            Text(
              '思考强度',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AColors.inkSoft,
              ),
            ),
            const Spacer(),
            AnimatedDefaultTextStyle(
              duration: _morphDuration,
              curve: _curve,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: _on ? FontWeight.bold : FontWeight.normal,
                color: _on ? AColors.accent : AColors.muted,
              ),
              child: Text(widget.labels[_stop]),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // ---- 轨道：渐变填充 + 圆点刻度 + 连续 thumb ----
        LayoutBuilder(
          builder: (context, constraints) {
            final trackWidth = constraints.maxWidth;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                final wasDragging = _dragging;
                if (!wasDragging) {
                  _applyPosition(d.localPosition.dx, trackWidth);
                  widget.onChanged(_stop);
                }
              },
              onHorizontalDragStart: (d) {
                setState(() {
                  _dragging = true;
                  _shimmer = true;
                });
                _applyPosition(d.localPosition.dx, trackWidth);
              },
              onHorizontalDragUpdate: (d) {
                if (_dragging) _applyPosition(d.localPosition.dx, trackWidth);
              },
              onHorizontalDragEnd: (_) => _finishDrag(),
              onHorizontalDragCancel: _finishDrag,
              child: SizedBox(
                height: 28,
                child: AnimatedBuilder(
                  animation: _animations,
                  builder: (context, _) {
                    final reveal = Curves.easeOutCubic.transform(
                      ((_morph.value - 0.2) / 0.65).clamp(0.0, 1.0),
                    );
                    final fraction = _position.value;
                    const inset = 13.0;
                    final usable = (trackWidth - inset * 2).clamp(1.0, double.infinity);
                    final thumbLeft = inset + fraction * usable;
                    final fillWidth = (inset + fraction * usable + inset) * reveal;
                    return Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        // 底轨
                        Container(
                          height: 10,
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: BoxDecoration(
                            color: AColors.surfaceAlt,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: AColors.line.withValues(alpha: 1 - reveal),
                            ),
                          ),
                        ),
                        // 渐变填充（拖到哪里是哪里）
                        if (fillWidth > 0)
                          Container(
                            height: 10,
                            margin: const EdgeInsets.only(left: 3),
                            width: fillWidth,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              gradient: LinearGradient(
                                colors: [
                                  AColors.accent.withValues(alpha: 0.30),
                                  AColors.accent.withValues(alpha: 0.95),
                                ],
                              ),
                            ),
                          ),
                        // 圆点刻度
                        for (var i = 0; i <= last; i++)
                          Positioned(
                            left: inset + (usable * (last == 0 ? 0 : i / last)) - 2,
                            child: Container(
                              width: 4,
                              height: 4,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: i <= (_stop)
                                    ? AColors.accent.withValues(alpha: 0.5 * reveal)
                                    : AColors.line.withValues(alpha: 0.9),
                              ),
                            ),
                          ),
                        // thumb（连续位置）
                        if (_on)
                          Positioned(
                            left: thumbLeft - 8,
                            child: AnimatedScale(
                              scale: _revealScale(reveal),
                              duration: const Duration(milliseconds: 120),
                              child: Container(
                                width: 16,
                                height: 16,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: AColors.accent,
                                  border: Border.all(
                                    color: AColors.surface,
                                    width: 2,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: AColors.accent.withValues(alpha: 0.35),
                                      blurRadius: _shimmer ? 12 : 6,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            );
          },
        ),
        // ---- 底部档位文字 ----
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (var i = 0; i <= last; i++)
              GestureDetector(
                onTap: () {
                  setState(() => _stop = i);
                  _sync();
                  widget.onChanged(i);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 2),
                  child: Text(
                    widget.labels[i],
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: i == _stop ? FontWeight.w700 : FontWeight.w400,
                      color: i == _stop ? AColors.accent : AColors.faint,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  double _revealScale(double reveal) => (0.4 + 0.6 * reveal).clamp(0.0, 1.0);
}