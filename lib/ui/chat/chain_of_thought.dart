// ChainOfThought —— 时间线步骤容器（照**一代** ui/ChainOfThought.kt 逐条移植）。
//
// 【一代真源】app/src/main/java/com/agentpad/workspace/ui/ChainOfThought.kt
//   （上游 RikkaHub 2.4.17 ChatMessageReasoning / ChatMessageTools）
//
// 【上一版为什么是错的】
//   我给每个工具调用做一个独立小卡片，一个个方块堆在一起，
//   突兀、没关联、没有整体折叠。一代根本不是这样：
//   **所有步骤（思考 / 工具 / …）在同一个 Card 里，由一条竖线串成时间线。**
//
// 【一代的六个关键机制，这里一一对应】
//   ① 统一容器：一个 Card(圆角 16) 包住全部步骤，不是每步一张卡
//   ② 竖线时间线：在 x=12dp 画 1dp 竖线，上下各留 18dp
//   ③ 图标遮线：图标外层 Box(20dp, 卡片底色填充) 把竖线遮断 ——
//      这是时间线看起来「干净」的核心，不做就是一条线穿过所有图标
//   ④ 整体折叠：步骤数 > 2 时顶部出现「展开其余 N 步 / 收起步骤」，
//      折叠态只显示最后 2 步
//   ⑤ 弹性动画：AnimatedSize + easeOutBack 让展开/收起有回弹感
//   ⑥ 内容缩进：start 32dp / top 4 / bottom 8，与 label 文字对齐
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

/// 一个步骤的声明式描述。
class CotStep {
  const CotStep({
    required this.label,
    this.icon,
    this.extra,
    this.content,
    this.initiallyExpanded = false,
    this.onTap,
    this.tintCardColor,
  });

  /// 标题行（通常是一个 Text）。
  final Widget label;

  /// 左侧图标；为 null 时画一个小圆点（一代同款）。
  final Widget? icon;

  /// 标题右侧的附加信息（如 +12 行数统计）。
  final Widget? extra;

  /// 展开后的内容；为 null 表示该步骤不可展开。
  final Widget? content;

  /// 初始是否展开（思考步骤在流式时用 true 进「预览态」）。
  final bool initiallyExpanded;

  /// 自定义点击行为（设置后优先于展开/折叠）。
  final VoidCallback? onTap;

  /// 覆盖图标遮线的底色（默认用卡片底色）。
  final Color? tintCardColor;
}

/// 时间线容器。
class ChainOfThought extends StatefulWidget {
  const ChainOfThought({
    super.key,
    required this.steps,
    this.collapsedVisibleCount = 2,
    this.collapsedAdaptiveWidth = false,
    this.onExpansionChanged,
    this.cardColor,
  });

  final List<CotStep> steps;

  /// 折叠时保留可见的尾部步骤数（一代默认 2）。
  final int collapsedVisibleCount;

  /// 折叠态是否用内容自适应宽度（气泡小胶囊用 true）。
  final bool collapsedAdaptiveWidth;

  final ValueChanged<bool>? onExpansionChanged;

  /// 容器底色（默认 AColors.surfaceAlt）。
  final Color? cardColor;

  @override
  State<ChainOfThought> createState() => _ChainOfThoughtState();
}

class _ChainOfThoughtState extends State<ChainOfThought> {
  bool _expanded = false;

  bool get _canCollapse => widget.steps.length > widget.collapsedVisibleCount;

  void _toggle() {
    setState(() => _expanded = !_expanded);
    widget.onExpansionChanged?.call(_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final cardColor = widget.cardColor ?? AColors.surfaceAlt;
    final lineColor = AColors.line;

    final visible = (_expanded || !_canCollapse)
        ? widget.steps
        : widget.steps
            .sublist(widget.steps.length - widget.collapsedVisibleCount);

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: AnimatedSize(
        // ⑤ 弹性动画：一代用 spring(stiffness = 400)，这里用 easeOutBack 近似
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // ④ 顶部统一折叠条
            if (_canCollapse)
              InkWell(
                onTap: _toggle,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 24,
                        child: Center(
                          child: Icon(
                            _expanded ? Icons.expand_less : Icons.expand_more,
                            size: 16,
                            color: AColors.accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _expanded
                            ? '收起步骤'
                            : '展开其余 ${widget.steps.length - widget.collapsedVisibleCount} 步',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: AColors.accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // ② 竖线时间线
            Stack(
              children: [
                Positioned(
                  left: 11.5, // 12dp 中心，线宽 1
                  top: 18,
                  bottom: 18,
                  child: Container(width: 1, color: lineColor),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final s in visible)
                      _StepTile(
                        key: ValueKey(s),
                        step: s,
                        cardColor: s.tintCardColor ?? cardColor,
                        adaptiveWidth: widget.collapsedAdaptiveWidth,
                      ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 单个步骤（对应一代 ChainOfThoughtStepContent）。
class _StepTile extends StatefulWidget {
  const _StepTile({
    super.key,
    required this.step,
    required this.cardColor,
    required this.adaptiveWidth,
  });

  final CotStep step;
  final Color cardColor;
  final bool adaptiveWidth;

  @override
  State<_StepTile> createState() => _StepTileState();
}

class _StepTileState extends State<_StepTile> {
  late bool _open = widget.step.initiallyExpanded;
  bool _userTouched = false;

  bool get _hasContent => widget.step.content != null;

  @override
  void didUpdateWidget(covariant _StepTile old) {
    super.didUpdateWidget(old);
    if (!_userTouched &&
        widget.step.initiallyExpanded != old.step.initiallyExpanded) {
      _open = widget.step.initiallyExpanded;
    }
  }

  void _toggle() {
    _userTouched = true;
    setState(() => _open = !_open);
  }

  @override
  Widget build(BuildContext context) {
    final fillMax = !widget.adaptiveWidth || _open;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // ---------- Label 行 ----------
        InkWell(
          onTap: widget.step.onTap ?? (_hasContent ? _toggle : null),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisSize: fillMax ? MainAxisSize.max : MainAxisSize.min,
              children: [
                // ③ 图标遮线：24 宽居中 → 20dp 底色块盖住竖线 → 14dp 图标
                SizedBox(
                  width: 24,
                  child: Center(
                    child: Container(
                      width: 20,
                      height: 20,
                      color: widget.cardColor, // ← 关键：遮住背后的竖线
                      alignment: Alignment.center,
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: widget.step.icon ??
                            Center(
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: AColors.muted,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),

                // Label
                if (fillMax)
                  Expanded(child: widget.step.label)
                else
                  Flexible(fit: FlexFit.loose, child: widget.step.label),

                // Extra
                if (widget.step.extra != null) ...[
                  const SizedBox(width: 6),
                  widget.step.extra!,
                ],

                // 指示器
                if (widget.step.onTap != null)
                  Icon(Icons.chevron_right, size: 16, color: AColors.faint)
                else if (_hasContent)
                  Icon(
                    _open ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: AColors.faint,
                  ),
              ],
            ),
          ),
        ),

        // ---------- 展开内容（⑥ 缩进对齐 label）----------
        if (_open && _hasContent)
          Padding(
            padding: const EdgeInsets.only(left: 32, top: 4, bottom: 8),
            child: widget.step.content,
          ),
      ],
    );
  }
}