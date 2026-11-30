// 思考深度选择器。
//
// 【原版是怎么做的，以及我为什么不用它】
//   一代（Kotlin）的 showReasoningPicker 是个 Android 原生 Dialog：
//   一串垂直的胶囊按钮（6 档），选中档之前的全部填成紫色。
//   参数本身很有参考价值，抄下来：
//       OFF(0,        none,   关闭)
//       AUTO(-1,      auto,   自动)
//       LOW(1000,     low,    低)
//       MEDIUM(2000,  medium, 中)
//       HIGH(8000,    high,   高)
//       XHIGH(16000,  xhigh,  超高)
//   主人明确说「原版的是靠深度调节不好看，你可以写个好看的版本」。
//
// 【这一版的设计】
//   不用「一排胶囊」的信息量极低的做法，改成：
//     · 顶部大号预览：一个会随档位变化的「思考强度」可视化——
//       用一排短竖条（类似信号强度）从低到高亮起，配合档位名与预算数字；
//     · 中间是**可拖动滑块**：连续调节，比点选胶囊更直观，
//       并且拖动时上方预览实时联动（这是原版没有的反馈）；
//     · 底部一行小字说明该档位实际会发什么给服务端（wire effort），
//       这样「为什么 medium 和 xhigh 都发 high」不再是个谜。
//
//   ⚠ 兼容性：DeepSeek 官方只认 none / low / high / max，
//     medium 与 xhigh 在 wire 层都映射成 high。这个映射抄自原版
//     ReasoningLevel.wireEffort，不是我自己编的。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

/// 思考深度档位（对应一代 ReasoningLevel）。
enum ReasoningLevel {
  off('关闭', 0, 'none'),
  auto('自动', -1, 'auto'),
  low('低', 1000, 'low'),
  medium('中', 2000, 'medium'),
  high('高', 8000, 'high'),
  xhigh('超高', 16000, 'xhigh'),
  max('最大', 32000, 'max');

  const ReasoningLevel(this.label, this.budgetTokens, this.effort);

  final String label;

  /// 思考预算（token）。-1 表示由服务端自动决定，0 表示关闭。
  final int budgetTokens;

  /// 本地档位名。
  final String effort;

  bool get isEnabled => this != ReasoningLevel.off;

  /// 实际发出去的 `reasoning_effort`。
  ///
  /// 【为什么 medium / xhigh 要归到 high】
  ///   DeepSeek 官方只接受 none / low / high / max。文档虽然给了兼容映射
  ///   （minimal→low、medium/xhigh→high），但各家网关的兼容层实现不一致，
  ///   直接发非法值容易吃 400。发合法值最稳，语义也最接近。
  ///   —— 这条结论来自一代 ai/ReasoningLevel.kt:26-30，不是推测。
  String get wireEffort {
    switch (this) {
      case ReasoningLevel.off:
        return 'none';
      case ReasoningLevel.low:
        return 'low';
      case ReasoningLevel.medium:
      case ReasoningLevel.high:
      case ReasoningLevel.xhigh:
        return 'high';
      case ReasoningLevel.max:
        return 'max';
      case ReasoningLevel.auto:
        return 'auto';
    }
  }

  /// 从持久化字符串还原（存的是 effort 名）。
  static ReasoningLevel fromName(String? name) {
    if (name == null || name.isEmpty) return ReasoningLevel.auto;
    for (final l in ReasoningLevel.values) {
      if (l.effort == name || l.name == name) return l;
    }
    return ReasoningLevel.auto;
  }

  /// 信号强度可视化用：0（不亮）到 5（全亮）。
  int get bars {
    switch (this) {
      case ReasoningLevel.off:
        return 0;
      case ReasoningLevel.auto:
        return 1;
      case ReasoningLevel.low:
        return 2;
      case ReasoningLevel.medium:
        return 3;
      case ReasoningLevel.high:
        return 4;
      case ReasoningLevel.xhigh:
      case ReasoningLevel.max:
        return 5;
    }
  }

  /// 一句话说明（显示在底部）。
  String get hint {
    switch (this) {
      case ReasoningLevel.off:
        return '不请求思考过程，最快、最省 token。';
      case ReasoningLevel.auto:
        return '由服务端自行决定思考量，通常适合日常问答。';
      case ReasoningLevel.low:
        return '轻量推理，适合格式整理、简单改写。';
      case ReasoningLevel.medium:
        return '中等推理，适合一般代码与解释类问题。';
      case ReasoningLevel.high:
        return '深入推理，适合复杂逻辑、多步计算。';
      case ReasoningLevel.xhigh:
        return '超高预算（16k）。注意：多数网关内部仍按 high 执行。';
      case ReasoningLevel.max:
        return '最大预算（32k），适合长链推理与数学证明。';
    }
  }
}

/// 弹出思考深度选择面板。返回选择结果；用户取消则返回 null。
Future<ReasoningLevel?> showReasoningPicker(
  BuildContext context, {
  required ReasoningLevel current,
}) {
  return showModalBottomSheet<ReasoningLevel>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _ReasoningSheet(initial: current),
  );
}

class _ReasoningSheet extends StatefulWidget {
  const _ReasoningSheet({required this.initial});
  final ReasoningLevel initial;

  @override
  State<_ReasoningSheet> createState() => _ReasoningSheetState();
}

class _ReasoningSheetState extends State<_ReasoningSheet> {
  late ReasoningLevel _value = widget.initial;

  @override
  Widget build(BuildContext context) {
    final enabled = _value.isEnabled;

    return Container(
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部拖拽条
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 18),
                  decoration: BoxDecoration(
                    color: AColors.lineSoft,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              const Text(
                '思考深度',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: AColors.ink,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '并非所有模型都支持深度调节，请参考模型与提供商文档',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, color: AColors.faint),
              ),
              const SizedBox(height: 20),

              // ---------------- 预览区 ----------------
              //
              // 【为什么做成信号条 + 大号数字】
              //   深度是一个"连续的感觉"，用一排渐次亮起的竖条比文字更直观；
              //   转动滑块时这一块实时变化，能立刻感受到"更深/更浅"。
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 18,
                ),
                decoration: BoxDecoration(
                  color: enabled
                      ? AColors.violet.withValues(alpha: 0.08)
                      : AColors.surfaceAlt,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: enabled
                        ? AColors.violet.withValues(alpha: 0.22)
                        : AColors.lineSoft,
                  ),
                ),
                child: Column(
                  children: [
                    // 信号条
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (var i = 0; i < 5; i++)
                          _Bar(
                            index: i,
                            active: i < _value.bars,
                            enabled: enabled,
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    // 档位名
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 160),
                      child: Text(
                        _value.label,
                        key: ValueKey(_value),
                        style: TextStyle(
                          fontSize: 26,
                          height: 1.1,
                          fontWeight: FontWeight.w600,
                          color: enabled ? AColors.violet : AColors.muted,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    // 预算数字
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 160),
                      child: Text(
                        _budgetLabel(),
                        key: ValueKey('${_value}_budget'),
                        style: TextStyle(
                          fontSize: 12,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: AColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // ---------------- 滑块 ----------------
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 6,
                  activeTrackColor: AColors.violet,
                  inactiveTrackColor: AColors.lineSoft,
                  thumbColor: AColors.violet,
                  overlayColor: AColors.violet.withValues(alpha: 0.12),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 10,
                  ),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 22),
                ),
                child: Slider(
                  value: _value.index.toDouble(),
                  min: 0,
                  max: (ReasoningLevel.values.length - 1).toDouble(),
                  divisions: ReasoningLevel.values.length - 1,
                  label: _value.label,
                  onChanged: (v) {
                    setState(() {
                      _value = ReasoningLevel.values[v.round()];
                    });
                  },
                ),
              ),

              // 档位刻度文字
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final l in ReasoningLevel.values)
                      GestureDetector(
                        onTap: () => setState(() => _value = l),
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 2,
                            vertical: 4,
                          ),
                          child: Text(
                            l.label,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: l == _value
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: l == _value
                                  ? AColors.violet
                                  : AColors.faint,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              const SizedBox(height: 14),

              // ---------------- 说明 ----------------
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                child: Container(
                  key: ValueKey('${_value}_hint'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: 14,
                        color: AColors.faint,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _value.hint,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.5,
                            color: AColors.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // wire effort 提示：让"发了什么"透明
              if (enabled) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      '实际发送 reasoning_effort = ',
                      style: TextStyle(fontSize: 10.5, color: AColors.faint),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: AColors.lineSoft,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        _value.wireEffort,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ],

              const SizedBox(height: 20),

              // ---------------- 按钮 ----------------
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: TextButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        foregroundColor: AColors.muted,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(color: AColors.lineSoft),
                        ),
                      ),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: () => Navigator.of(context).pop(_value),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        backgroundColor: AColors.violet,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text('应用'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _budgetLabel() {
    if (_value == ReasoningLevel.off) return '不启用思考';
    if (_value == ReasoningLevel.auto) return '由服务端决定预算';
    final t = _value.budgetTokens;
    if (t >= 1000) return '预算 ${(t / 1000).round()}k tokens';
    return '预算 $t tokens';
  }
}

/// 信号条的单根。
class _Bar extends StatelessWidget {
  const _Bar({
    required this.index,
    required this.active,
    required this.enabled,
  });

  final int index;
  final bool active;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    // 从矮到高：12 / 18 / 24 / 30 / 36
    final h = 12.0 + index * 6.0;
    return AnimatedContainer(
      duration: Duration(milliseconds: 140 + index * 25),
      curve: Curves.easeOut,
      width: 7,
      height: h,
      margin: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(
        color: active
            ? (enabled ? AColors.violet : AColors.muted)
            : AColors.lineSoft,
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}