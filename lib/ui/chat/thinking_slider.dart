// 思考强度滑块 —— 1:1 照搬 Operit2 preview.49 的 AgentThinkingSliderRow。
//
// 【真源】.../input/agent/AgentModelSelectorPopup.dart:582-906
//   二代是**单行紧凑**布局：psychology 图标 + "思考强度:" + 当前档位名(宽64右对齐)
//   + 一条胶囊轨道。不是"顶行+轨道+底部档位文字"三行，档位名直接在行内。
// 【关键参数（真源原样）】
//   morph 380ms / position 160ms；fill=Interval(0.2,0.85) /
//   tick=Interval(0.45,0.9) / thumbFade=Interval(0.52,0.8) /
//   thumbScale=Interval(0.5,1)；travel=trackWidth-25；
//   thumbLeft=3+fraction*travel；fillWidth=(19+fraction*(travel+3))*fillReveal。
//   拖动跟手连续写值，松手吸附到最近档位。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../../theme/theme_store.dart';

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
  final bool offStop;

  @override
  State<ThinkingQualitySlider> createState() => _ThinkingQualitySliderState();
}

class _ThinkingQualitySliderState extends State<ThinkingQualitySlider>
    with TickerProviderStateMixin {
  static const Duration _morphDuration = Duration(milliseconds: 380);
  static const Duration _positionDuration = Duration(milliseconds: 160);
  static const Curve _morphCurve = Curves.easeOutCubic;
  static const Curve _fillRevealCurve =
      Interval(0.2, 0.85, curve: Curves.easeOutCubic);
  static const Curve _tickRevealCurve =
      Interval(0.45, 0.9, curve: Curves.easeOutCubic);
  static const Curve _thumbFadeCurve =
      Interval(0.52, 0.8, curve: Curves.easeOutCubic);
  static const Curve _thumbScaleCurve =
      Interval(0.5, 1, curve: Curves.easeOutCubic);

  late final AnimationController _morph;
  late final AnimationController _position;
  late final Listenable _animations;
  int _stop = 0;
  bool _dragging = false;

  bool get _on => !(widget.offStop && _stop == 0);

  int get _last => widget.labels.length - 1 < 1 ? 1 : widget.labels.length - 1;

  @override
  void initState() {
    super.initState();
    _stop = widget.value.clamp(0, widget.labels.length - 1);
    _morph = AnimationController(
      vsync: this,
      duration: _morphDuration,
      value: _on ? 1 : 0,
    );
    _position = AnimationController(vsync: this, value: _stop / _last);
    _animations = Listenable.merge(<Listenable>[_morph, _position]);
  }

  @override
  void dispose() {
    _morph.dispose();
    _position.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ThinkingQualitySlider old) {
    super.didUpdateWidget(old);
    final scaleChanged = old.labels.length != widget.labels.length ||
        old.offStop != widget.offStop;
    final selectionChanged =
        !_dragging && old.value != widget.value && _stop != widget.value;
    if (scaleChanged || selectionChanged) {
      _dragging = false;
      _stop = widget.value.clamp(0, widget.labels.length - 1);
      _syncAnimations();
    }
  }

  void _syncAnimations({bool updatePosition = true}) {
    if (updatePosition) {
      if (_on) {
        _animatePosition(_stop / _last);
      } else {
        _position.stop();
      }
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _morph.value = _on ? 1 : 0;
    } else if (_on) {
      _morph.forward();
    } else {
      _morph.reverse();
    }
  }

  void _animatePosition(double fraction) {
    if (_morph.isDismissed || MediaQuery.disableAnimationsOf(context)) {
      _position.value = fraction;
      return;
    }
    _position.animateTo(fraction,
        duration: _positionDuration, curve: _morphCurve);
  }

  void _applyPosition(double dx, double trackWidth) {
    final last = _last;
    final fraction = ((dx - 12.5) / (trackWidth - 25))
        .clamp(0.0, 1.0)
        .toDouble();
    final next = (fraction * last).round().clamp(0, last);
    if (_dragging) _position.value = fraction;
    if (next == _stop) return;
    HapticFeedback.selectionClick();
    setState(() => _stop = next);
    _syncAnimations(updatePosition: !_dragging);
    widget.onChanged(next);
  }

  void _finishDrag() {
    if (!_dragging) return;
    setState(() => _dragging = false);
    _animatePosition(_stop / _last);
  }

  @override
  Widget build(BuildContext context) {
    final last = _last;
    final on = _on;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            Icon(
              Icons.psychology,
              size: 16,
              color: on ? AColors.accent : AColors.muted.withValues(alpha: 0.7),
            ),
            const SizedBox(width: 4),
            Text('思考强度:',
                style: TextStyle(fontSize: 12, color: AColors.inkSoft)),
            const SizedBox(width: 6),
            AnimatedDefaultTextStyle(
              duration: _morphDuration,
              style: TextStyle(
                fontSize: 12,
                fontWeight: on ? FontWeight.bold : FontWeight.normal,
                color: on ? AColors.accent : AColors.muted,
              ),
              child: SizedBox(
                width: 64,
                child: Text(
                  widget.labels[_stop],
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final trackWidth = constraints.maxWidth;
                  final travel = trackWidth - 25;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) => _applyPosition(d.localPosition.dx, trackWidth),
                    onHorizontalDragStart: (d) {
                      setState(() => _dragging = true);
                      _applyPosition(d.localPosition.dx, trackWidth);
                    },
                    onHorizontalDragUpdate: (d) {
                      if (_dragging) _applyPosition(d.localPosition.dx, trackWidth);
                    },
                    onHorizontalDragEnd: (_) => _finishDrag(),
                    onHorizontalDragCancel: _finishDrag,
                    child: Center(
                      child: AnimatedBuilder(
                        animation: _animations,
                        builder: (context, _) {
                          final progress = _morph.value;
                          final fraction = _position.value;
                          final fillReveal = _fillRevealCurve.transform(progress);
                          final tickOpacity = _tickRevealCurve.transform(progress);
                          final thumbOpacity = _thumbFadeCurve.transform(progress);
                          final thumbScale = _thumbScaleCurve.transform(progress);
                          final thumbLeft = 3 + fraction * travel;
                          final fillWidth =
                              (19 + fraction * (travel + 3)) * fillReveal;
                          return Container(
                            height: 21,
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: AColors.surfaceAlt,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                width: 1.5,
                                color: Color.lerp(
                                  AColors.line,
                                  Colors.transparent,
                                  fillReveal,
                                )!,
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Positioned(
                                    left: 0,
                                    top: 0,
                                    bottom: 0,
                                    child: Container(
                                      width: fillWidth,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(999),
                                        gradient: LinearGradient(
                                          colors: [
                                            AColors.accent.withValues(alpha: 0.30),
                                            AColors.accent.withValues(alpha: 0.92),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  for (var i = 0; i <= last; i++)
                                    Positioned(
                                      left: 3 + travel * (i / last) - 1,
                                      top: 8,
                                      child: Opacity(
                                        opacity: tickOpacity,
                                        child: Container(
                                          width: 2,
                                          height: 5,
                                          decoration: BoxDecoration(
                                            color: i <= _stop
                                                ? AColors.accent
                                                : AColors.line,
                                            borderRadius: BorderRadius.circular(1),
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (on)
                                    Positioned(
                                      left: thumbLeft - 8,
                                      top: 2.5,
                                      child: Opacity(
                                        opacity: thumbOpacity,
                                        child: Transform.scale(
                                          scale: thumbScale,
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
                                                  color: AColors.accent
                                                      .withValues(alpha: 0.35),
                                                  blurRadius: 6,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}