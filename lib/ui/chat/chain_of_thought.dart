// 思考过程 / 工具步骤时间线卡片，平移自 Android 侧 ui/ChainOfThought.kt
// （源头 RikkaHub 2.4.17 的 ChainOfThought）。
//
// 【核心行为】
//   · 步骤多时自动折叠，默认只露末尾 2 步（collapsedVisibleCount = 2）
//   · 点顶部控制条展开 / 收起全部
//   · 折叠态可选「自适应宽度」还是「撑满」，由 collapsedAdaptiveWidth 控制
//   · 展开 / 收起走弹簧动画（对应 spring()），不是线性
//
// 【左侧时间线】
//   每个步骤左侧有一个圆点 + 一条竖线，圆点用 accent 色，
//   竖线在最后一项之后不再画（避免拖出尾巴）。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

/// 一个思考 / 工具步骤。
class CotStep {
  const CotStep({
    required this.title,
    this.subtitle,
    this.content,
    this.icon,
    this.running = false,
  });

  final String title;
  final String? subtitle;

  /// 步骤展开后的详细内容（工具输出、推理正文等）。
  final Widget? content;
  final IconData? icon;

  /// 运行中：左侧圆点换成呼吸动画。
  final bool running;
}

class ChainOfThought extends StatefulWidget {
  const ChainOfThought({
    super.key,
    required this.steps,
    this.collapsedVisibleCount = 2,
    this.collapsedAdaptiveWidth = false,
    this.onExpansionChanged,
    this.titleText,
  });

  final List<CotStep> steps;
  final int collapsedVisibleCount;
  final bool collapsedAdaptiveWidth;
  final ValueChanged<bool>? onExpansionChanged;

  /// 控制条左侧文字，默认「思考过程」。
  final String? titleText;

  @override
  State<ChainOfThought> createState() => _ChainOfThoughtState();
}

class _ChainOfThoughtState extends State<ChainOfThought> {
  bool _expanded = false;

  bool get _canCollapse => widget.steps.length > widget.collapsedVisibleCount;

  /// 折叠态下实际渲染的步骤：只保留末尾 N 个。
  List<CotStep> get _visible {
    if (_expanded || !_canCollapse) return widget.steps;
    final start = widget.steps.length - widget.collapsedVisibleCount;
    return widget.steps.sublist(start);
  }

  void _toggle() {
    setState(() => _expanded = !_expanded);
    widget.onExpansionChanged?.call(_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final adaptive = _expanded || !widget.collapsedAdaptiveWidth;
    return Container(
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      child: Column(
        crossAxisAlignment:
            adaptive ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _controlBar(),
          // 折叠时上方补一行「之前还有 N 步」的省略提示
          if (_canCollapse && !_expanded)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 2, bottom: 4),
              child: Text(
                '前面还有 ${widget.steps.length - widget.collapsedVisibleCount} 个步骤',
                style: TextStyle(fontSize: 11, color: AColors.faint),
              ),
            ),
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < _visible.length; i++)
                  _StepRow(
                    step: _visible[i],
                    isLast: i == _visible.length - 1,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _controlBar() {
    return InkWell(
      onTap: _canCollapse ? _toggle : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Icon(
              Icons.lightbulb_outline,
              size: 14,
              color: AColors.muted,
            ),
            const SizedBox(width: 6),
            Text(
              widget.titleText ?? '思考过程',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: AColors.muted,
              ),
            ),
            if (_canCollapse) ...[
              const Spacer(),
              AnimatedRotation(
                turns: _expanded ? 0.5 : 0,
                duration: const Duration(milliseconds: 200),
                child: Icon(
                  Icons.expand_more,
                  size: 16,
                  color: AColors.muted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 单个步骤：左侧圆点 + 竖线，右侧标题 / 副标题 / 内容。
class _StepRow extends StatelessWidget {
  const _StepRow({required this.step, required this.isLast});

  final CotStep step;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 左侧时间线列：圆点 + 竖线
          SizedBox(
            width: 22,
            child: Column(
              children: [
                const SizedBox(height: 4),
                _dot(),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      color: AColors.line,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      if (step.icon != null) ...[
                        Icon(step.icon, size: 12, color: AColors.inkSoft),
                        const SizedBox(width: 4),
                      ],
                      Flexible(
                        child: Text(
                          step.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: AColors.ink,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (step.subtitle != null && step.subtitle!.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        step.subtitle!,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: AColors.muted),
                      ),
                    ),
                  if (step.content != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: step.content!,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dot() {
    if (step.running) {
      // 注意：不能写 const BreathingDot(color: ChatAccent)，
      // ChatAccent 是运行时 getter（随主题变化），const 构造只吃编译期常量。
      return BreathingDot(size: 8, color: ChatAccent);
    }
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: AColors.accent,
        shape: BoxShape.circle,
      ),
    );
  }
}

/// 单个呼吸点（时间线圆点用 8dp）。
class BreathingDot extends StatefulWidget {
  const BreathingDot({super.key, this.size = 8, this.color = const Color(0xFF5267E8)});

  final double size;
  final Color color;

  @override
  State<BreathingDot> createState() => _BreathingDotState();
}

class _BreathingDotState extends State<BreathingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) {
        return Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: widget.color.withValues(alpha: 0.45 + _c.value * 0.55),
            shape: BoxShape.circle,
          ),
        );
      },
    );
  }
}