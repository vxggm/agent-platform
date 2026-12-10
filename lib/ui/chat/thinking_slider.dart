// 思考强度滑块 —— 1:1 照搬 Operit2 preview.49 的 AgentThinkingSliderRow。
//
// 【真源】.../input/agent/AgentModelSelectorPopup.dart:582-996
//   二代是**单行紧凑**布局：psychology 图标 + "思考强度:" + 当前档位名(宽64右对齐)
//   + 一条胶囊轨道。不是"顶行+轨道+底部档位文字"三行，档位名直接在行内。
//
// 【关键参数（真源原样）】
//   morph 380ms / position 160ms；fill=Interval(0.2,0.85) /
//   tick=Interval(0.45,0.9) / thumbFade=Interval(0.52,0.8) /
//   thumbScale=Interval(0.5,1)；travel=trackWidth-25；
//   开关块：widthFactor 0.5，padding(2,3)，alignment -1+switchSlide*2，
//           color primary@0.55，圆角5；
//   刻度：left=11+(j/last)*travel-2，top=7，4x4 圆点；
//   thumb：left=3+f*travel，top=1，16x16 onSurfaceVariant，拖动 scale 1.14。
//   拖动跟手连续写值，松手吸附到最近档位。
//
// 【2026-12-08 修正】上次只抄了一半：缺了「半宽开关块」+ 刻度是竖条不是圆点
//   + thumb 颜色用了 accent 而真源是 onSurfaceVariant —— 这就是主人说
//   「滑块依旧没和二代对齐」的原因。这次逐行照真源 904-978 补齐。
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
    this.tickLabels = const [],
  });

  final List<String> labels;
  final int value;
  final ValueChanged<int> onChanged;
  final bool offStop;

  /// 刻度上方显示的准确档位名（如 OFF/LOW/MED/HIGH/MAX）。
  /// 传入时长度应与 labels 一致；为空则不显示。
  final List<String> tickLabels;

  @override
  State<ThinkingQualitySlider> createState() => _ThinkingQualitySliderState();
}

class _ThinkingQualitySliderState extends State<ThinkingQualitySlider>
    with TickerProviderStateMixin {
  // 真源常量（AgentThinkingSliderRow，一个不改）
  static const Duration _morphDuration = Duration(milliseconds: 380);
  static const Duration _positionDuration = Duration(milliseconds: 160);
  static const Curve _morphCurve = Curves.easeOutCubic;
  static const Curve _switchSlideCurve =
      Interval(0, 0.5, curve: Curves.easeInOutCubic);
  static const Curve _switchFadeCurve =
      Interval(0.42, 0.82, curve: Curves.easeInOutCubic);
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
    // 真源 :735：1.5px 边框 + inset + 半个 thumb => 12.5px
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
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final on = _on;
    final last = _last;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: SizedBox(
        height: 54, // 上方多一排小写档位名标签
        child: Row(
          children: [
            Icon(
              Icons.psychology,
              size: 16,
              color: on
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
            const SizedBox(width: 4),
            Text('思考程度:', style: textTheme.bodySmall), // 二代 l10n thinkingLevelLabel
            const SizedBox(width: 6),
            AnimatedDefaultTextStyle(
              duration: _morphDuration,
              style: textTheme.bodySmall!.copyWith(
                color: on ? colorScheme.primary : colorScheme.onSurfaceVariant,
                fontWeight: on ? FontWeight.bold : FontWeight.normal,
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
                  return Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                    // 档位名标签行（小写 API 名：off/low/medium/high/max），
                    // 位置跟下方刻度点对齐：left = 11 + (j/last)*travel - 2。
                    if (widget.tickLabels.isNotEmpty)
                      SizedBox(
                        height: 16,
                        child: Stack(
                          children: [
                            for (var j = 0; j < widget.tickLabels.length; j++)
                              Positioned(
                                left: (11 + (j / last) * travel - 2)
                                    .clamp(0.0, trackWidth - 28.0)
                                    .toDouble(),
                                child: Text(
                                  widget.tickLabels[j],
                                  style: textTheme.labelSmall?.copyWith(
                                    fontSize: 8,
                                    color: j / last <= _position.value
                                        ? colorScheme.primary
                                        : colorScheme.onSurfaceVariant
                                            .withValues(alpha: 0.65),
                                    fontWeight: j == _stop
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) =>
                        _applyPosition(d.localPosition.dx, trackWidth),
                    onHorizontalDragStart: (d) {
                      setState(() => _dragging = true);
                      _applyPosition(d.localPosition.dx, trackWidth);
                    },
                    onHorizontalDragUpdate: (d) {
                      if (_dragging) {
                        _applyPosition(d.localPosition.dx, trackWidth);
                      }
                    },
                    onHorizontalDragEnd: (_) => _finishDrag(),
                    onHorizontalDragCancel: _finishDrag,
                    child: Center(
                      child: AnimatedBuilder(
                        animation: _animations,
                        builder: (context, _) {
                          final progress = _morph.value;
                          final fraction = _position.value;
                          final switchSlide =
                              _switchSlideCurve.transform(progress);
                          final switchOpacity =
                              1 - _switchFadeCurve.transform(progress);
                          final fillReveal =
                              _fillRevealCurve.transform(progress);
                          final tickOpacity =
                              _tickRevealCurve.transform(progress);
                          final thumbOpacity =
                              _thumbFadeCurve.transform(progress);
                          final thumbScale =
                              _thumbScaleCurve.transform(progress);
                          final thumbLeft = 3 + fraction * travel;
                          final fillWidth =
                              (19 + fraction * (travel + 3)) * fillReveal;
                          return Container(
                            height: 21,
                            width: double.infinity,
                            decoration: BoxDecoration(
                              // 【2026-12-10】照二代：整条轨道跟 colorScheme 一套，
                              // 不再混 AColors（主人嫌配色丑的根因）。
                              color: colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                width: 1.5,
                                color: Color.lerp(
                                  colorScheme.outline,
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
                                  // ① 填充渐变（真源 :876-899）
                                  Positioned(
                                    left: 0,
                                    top: 0,
                                    bottom: 0,
                                    child: Container(
                                      width: fillWidth,
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        gradient: LinearGradient(
                                          begin: Alignment.centerLeft,
                                          end: Alignment.centerRight,
                                          colors: <Color>[
                                            colorScheme.primary
                                                .withValues(alpha: 0.30),
                                            colorScheme.primary
                                                .withValues(alpha: 0.92),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  // ② 半宽开关块（真源 :904-931）—— 上次就是缺这个
                                  Positioned.fill(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 2, vertical: 3),
                                      child: Align(
                                        alignment: Alignment(
                                            -1 + switchSlide * 2, 0),
                                        child: Opacity(
                                          opacity: switchOpacity,
                                          child: FractionallySizedBox(
                                            widthFactor: 0.5,
                                            child: Container(
                                              decoration: BoxDecoration(
                                                color: colorScheme.primary
                                                    .withValues(alpha: 0.55),
                                                borderRadius:
                                                    BorderRadius.circular(5),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  // ③ 圆点刻度（真源 :932-950）：4x4 圆点，不是竖条
                                  for (var j = 0; j <= last; j++)
                                    Positioned(
                                      left: 11 + (j / last) * travel - 2,
                                      top: 7,
                                      child: Opacity(
                                        opacity: tickOpacity,
                                        child: Container(
                                          width: 4,
                                          height: 4,
                                          decoration: BoxDecoration(
                                            color: j / last <= fraction
                                                ? colorScheme.onSurfaceVariant
                                                : colorScheme.outlineVariant,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                      ),
                                    ),
                                  // ④ thumb（真源 :953-978）：16x16 onSurfaceVariant
                                  Positioned(
                                    left: thumbLeft,
                                    top: 1,
                                    child: AnimatedScale(
                                      scale: _dragging ? 1.14 : 1.0,
                                      duration:
                                          const Duration(milliseconds: 120),
                                      curve: Curves.easeOutCubic,
                                      child: Transform.scale(
                                        scale: thumbScale,
                                        child: Opacity(
                                          opacity: thumbOpacity,
                                          child: Container(
                                            width: 16,
                                            height: 16,
                                            decoration: BoxDecoration(
                                              color: colorScheme.onSurfaceVariant,
                                              shape: BoxShape.circle,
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
                        },
                      ),
                    ),
                    ),
                    ],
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