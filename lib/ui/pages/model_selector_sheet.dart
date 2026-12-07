// Q 弹模型选择弹层 —— 1:1 还原 Operit2 preview.49 的 AgentModelSelectorPopup 交互。
//
// 【真源】reference/Operit2-2.0.0-preview.49/apps/flutter/app/lib/ui/features/
//   chat/components/style/input/agent/AgentModelSelectorPopup.dart
//     _StaggeredReveal       :2329-2362  逐项错峰揭示（index*0.055 + easeOutCubic）
//     _SmoothExpandCollapse  :2364-2493  弹簧展开（展开 460/26，折叠 640/50）
//     _AnimatedChevron       :2495-2515  箭头旋转 260ms easeOutBack
//     _ModelNameRow          :1867-1934  按压缩放 + 震动 + 选中底色渐变
//     AgentModelProviderRow  :1372-1647  两级树 + 家族分组
//
// 【为什么要重写】主人原话「他那个选择模型列表真的好 Q 弹呀」——
//   旧 showProfilePicker 是普通 bottom sheet + 静态卡片，点一下就 pop，
//   没有按压缩放、没有震动、没有弹簧展开、没有逐项揭示。这里全部还原。
//
// 【数据适配】49 版绑死 Kotlin CoreProxy（provider→model 两级）；
//   我们用 ConfigStore 的 ProviderProfile（一条方案 = 一个 provider，
//   models = 该渠道可选模型，家族按 id 前缀分组）。存储层已加 models 字段。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/services.dart' show HapticFeedback;

import '../../data/config_store.dart';
import '../../theme/theme_store.dart';
import '../auto_model_logo.dart';
import '../chat/reasoning_picker.dart';
import '../chat/thinking_slider.dart';
import '../design/q_design.dart';

/// 弹出 Q 弹模型选择器（思考深度也在这里调，输入区不再放思考按钮）。
/// 返回 (方案名, 选中的模型 id)；取消返回 null。
Future<({String profileName, String modelId})?> showModelSelectorSheet(
  BuildContext context, {
  required List<ProviderProfile> profiles,
  required String? activeName,
  required ReasoningLevel currentReasoning,
  required ValueChanged<ReasoningLevel> onReasoningChanged,
  VoidCallback? onManage,
}) {
  return showModalBottomSheet<({String profileName, String modelId})?>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _ModelSelectorSheet(
      profiles: profiles,
      activeName: activeName,
      currentReasoning: currentReasoning,
      onReasoningChanged: onReasoningChanged,
      onManage: onManage,
    ),
  );
}

class _ModelSelectorSheet extends StatefulWidget {
  const _ModelSelectorSheet({
    required this.profiles,
    required this.activeName,
    required this.currentReasoning,
    required this.onReasoningChanged,
    this.onManage,
  });

  final List<ProviderProfile> profiles;
  final String? activeName;
  final ReasoningLevel currentReasoning;
  final ValueChanged<ReasoningLevel> onReasoningChanged;
  final VoidCallback? onManage;

  @override
  State<_ModelSelectorSheet> createState() => _ModelSelectorSheetState();
}

class _ModelSelectorSheetState extends State<_ModelSelectorSheet>
    with SingleTickerProviderStateMixin {
  /// 弹层入场动画（驱动逐项错峰揭示，真源 transitionAnimation）。
  late final AnimationController _entry = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  )..forward();

  /// 当前展开的 provider（方案名），null = 全折叠。
  String? _expandedProvider;

  /// 当前展开的家族 key：'方案名||家族名'。
  String? _expandedFamily;

  /// 思考档位（本地镜像，点选即时回调 main 持久化）。
  late ReasoningLevel _reasoning = widget.currentReasoning;

  @override
  void dispose() {
    _entry.dispose();
    super.dispose();
  }

  void _pick(ProviderProfile p, String modelId) {
    HapticFeedback.mediumImpact();
    Navigator.of(context).pop((profileName: p.name, modelId: modelId));
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).padding.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: AnimatedBuilder(
        animation: _entry,
        builder: (context, _) => Container(
          margin: const EdgeInsets.fromLTRB(10, 10, 10, 10),
          decoration: BoxDecoration(
            color: AColors.surface,
            borderRadius: BorderRadius.circular(QRadius.sheet),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.18 * _entry.value),
                blurRadius: 28,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.72,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 拖拽手柄
                Center(
                  child: Container(
                    margin: const EdgeInsets.only(top: 10, bottom: 4),
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AColors.line,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                // ---- 思考程度滑块（截图2：最顶部，无大标题）----
                _StaggeredReveal(
                  animation: _entry,
                  index: 0,
                  child: _ThinkingLevelRow(
                    current: _reasoning,
                    onChanged: (level) {
                      HapticFeedback.selectionClick();
                      setState(() => _reasoning = level);
                      widget.onReasoningChanged(level);
                    },
                  ),
                ),
                if (widget.profiles.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    child: Text(
                      '还没有渠道方案。点下方「管理方案」新建一条。',
                      style: TextStyle(fontSize: 12, color: AColors.muted),
                    ),
                  )
                else ...[
                  // 【1:1 照源码 _CurrentModelLine:1763-1865】
                  // 「模型 <模型名> · <provider>  [配置管理]」
                  _StaggeredReveal(
                    animation: _entry,
                    index: 1,
                    child: _CurrentModelLine(
                      modelName: () {
                        final cur = widget.profiles.where(
                            (p) => p.name == widget.activeName);
                        if (cur.isEmpty) return '';
                        final m = cur.first.config.model;
                        return m.isEmpty ? '未选模型' : m;
                      }(),
                      providerName: widget.activeName ?? '',
                      onManageClick: () {
                        Navigator.of(context).pop();
                        widget.onManage?.call();
                      },
                    ),
                  ),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: widget.profiles.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 2),
                      itemBuilder: (_, i) {
                        final p = widget.profiles[i];
                        return _StaggeredReveal(
                          animation: _entry,
                          index: 2 + i,
                          child: _ProviderRow(
                            profile: p,
                            active: p.name == widget.activeName,
                            expanded: _expandedProvider == p.name,
                            expandedFamily: _expandedFamily,
                            animation: _entry,
                            onToggle: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                _expandedProvider =
                                    _expandedProvider == p.name ? null : p.name;
                                if (_expandedProvider == null) {
                                  _expandedFamily = null;
                                }
                              });
                            },
                            onFamilyToggle: (key) {
                              HapticFeedback.selectionClick();
                              setState(() =>
                                  _expandedFamily = _expandedFamily == key
                                      ? null
                                      : key);
                            },
                            onPick: (modelId) => _pick(p, modelId),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: QButton(
                          label: '管理方案',
                          style: QButtonStyle.outline,
                          pill: true,
                          expand: true,
                          onTap: () {
                            Navigator.of(context).pop();
                            widget.onManage?.call();
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================
// Q 弹机制组件（照搬真源）
// ============================================================

/// 按压缩放 + 可选震动（真源 ThemeComposerTactilePress）。
class _TactilePress extends StatefulWidget {
  const _TactilePress({
    required this.child,
    this.scale = 0.96,
    this.haptic = false,
    this.onTap,
  });

  final Widget child;
  final double scale;
  final bool haptic;
  final VoidCallback? onTap;

  @override
  State<_TactilePress> createState() => _TactilePressState();
}

class _TactilePressState extends State<_TactilePress> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap != null
          ? () {
              if (widget.haptic) HapticFeedback.selectionClick();
              widget.onTap!();
            }
          : null,
      child: AnimatedScale(
        scale: _pressed ? widget.scale : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}

/// 逐项错峰揭示（真源 _StaggeredReveal:2329-2362）。
class _StaggeredReveal extends StatelessWidget {
  const _StaggeredReveal({
    required this.animation,
    required this.index,
    required this.child,
  });

  final Animation<double> animation;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final start = (index.clamp(0, 16) * 0.055).toDouble();
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, built) {
        final p = Curves.easeOutCubic.transform(
          ((animation.value - start) / 0.52).clamp(0.0, 1.0),
        );
        return Opacity(
          opacity: p,
          child: Transform.translate(
            offset: Offset(0, (1.0 - p) * 10.0),
            child: built,
          ),
        );
      },
    );
  }
}

/// 弹簧展开/折叠（真源 _SmoothExpandCollapse:2364-2493，弹簧参数原样）。
class _SmoothExpandCollapse extends StatefulWidget {
  const _SmoothExpandCollapse({
    required this.expanded,
    required this.child,
  });

  final bool expanded;
  final Widget child;

  @override
  State<_SmoothExpandCollapse> createState() => _SmoothExpandCollapseState();
}

class _SmoothExpandCollapseState extends State<_SmoothExpandCollapse>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _expandSpring = SpringDescription(
    mass: 1.0,
    stiffness: 460.0,
    damping: 26.0,
  );
  static const SpringDescription _collapseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 640.0,
    damping: 50.0,
  );
  static const Tolerance _tol = Tolerance(distance: 0.001, velocity: 0.01);

  late final AnimationController _controller;
  bool _keepMounted = false;

  @override
  void initState() {
    super.initState();
    _keepMounted = widget.expanded;
    _controller = AnimationController.unbounded(
      vsync: this,
      value: widget.expanded ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant _SmoothExpandCollapse old) {
    super.didUpdateWidget(old);
    if (old.expanded == widget.expanded) return;
    if (widget.expanded) {
      _keepMounted = true;
      unawaited(_controller.animateWith(SpringSimulation(
        _expandSpring,
        _controller.value,
        1.0,
        1.6,
        tolerance: _tol,
      )));
    } else {
      unawaited(_controller
          .animateWith(SpringSimulation(
            _collapseSpring,
            _controller.value,
            0.0,
            -1.2,
            tolerance: _tol,
          ))
          .whenComplete(() {
        if (mounted && !widget.expanded && _keepMounted) {
          setState(() => _keepMounted = false);
        }
      }));
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_keepMounted && !widget.expanded) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, built) {
        final t = _controller.value;
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: t.clamp(0.0, 1.0),
            child: Opacity(
              opacity: (t / 0.55).clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(0, (1.0 - t) * -10.0),
                child: built,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 箭头旋转（真源 _AnimatedChevron:2495-2515，260ms easeOutBack）。
class _AnimatedChevron extends StatelessWidget {
  const _AnimatedChevron({
    required this.expanded,
    this.size = 16,
    this.color,
  });
  final bool expanded;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
        turns: expanded ? 0.5 : 0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutBack,
        child: Icon(
          Icons.keyboard_arrow_down,
          size: size,
          color: color ?? AColors.muted,
        ),
      );
}

// ============================================================
// provider（方案）行 + 模型家族
// ============================================================

/// 1:1 照源码 AgentModelProviderRow:1372-1640。
/// horizontal:8 / vertical:3 / minHeight 22 / 圆角6 / Logo 16dp /
/// bodySmall w600 / 展开时 onSurface .06 底 + outlineVariant 描边。
class _ProviderRow extends StatelessWidget {
  const _ProviderRow({
    required this.profile,
    required this.active,
    required this.expanded,
    required this.expandedFamily,
    required this.animation,
    required this.onToggle,
    required this.onFamilyToggle,
    required this.onPick,
  });

  final ProviderProfile profile;
  final bool active;
  final bool expanded;
  final String? expandedFamily;
  final Animation<double> animation;
  final VoidCallback onToggle;
  final ValueChanged<String> onFamilyToggle;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final models = profile.effectiveModels;
    final families = _groupFamilies(models);
    final hasMultiple = models.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _TactilePress(
          scale: 0.96,
          haptic: true,
          onTap: hasMultiple
              ? onToggle
              : () {
                  if (models.isNotEmpty) {
                    onPick(profile.config.model.isEmpty
                        ? models.first
                        : profile.config.model);
                  } else {
                    onToggle();
                  }
                },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: active
                  ? AColors.accent.withValues(alpha: 0.10)
                  : expanded
                      ? AColors.ink.withValues(alpha: 0.06)
                      : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: expanded && !active
                    ? AColors.line.withValues(alpha: 0.35)
                    : Colors.transparent,
              ),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 22),
              child: Row(
                children: [
                  // 源码用 ProviderLogo(16dp)，我们用 AutoModelLogo 同尺寸
                  AutoModelLogo(name: profile.config.model, size: 16),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      profile.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: active ? AColors.accent : AColors.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (hasMultiple) ...[
                    Text(
                      '${models.length}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight:
                            expanded ? FontWeight.w600 : FontWeight.normal,
                        color: expanded ? AColors.accent : AColors.muted,
                      ),
                    ),
                    const SizedBox(width: 2),
                    _AnimatedChevron(
                      expanded: expanded,
                      size: 14,
                      color: expanded ? AColors.accent : AColors.muted,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (hasMultiple)
          _SmoothExpandCollapse(
            expanded: expanded,
            child: Padding(
              padding: const EdgeInsets.only(left: 12, top: 1, bottom: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var fi = 0; fi < families.length; fi++)
                    _FamilySection(
                      profile: profile,
                      family: families[fi].$1,
                      modelIds: families[fi].$2,
                      familyKey: '${profile.name}||${families[fi].$1}',
                      expandedFamily: expandedFamily,
                      animation: animation,
                      index: fi,
                      onFamilyToggle: onFamilyToggle,
                      onPick: onPick,
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// 照源码 _modelFamilies:1751-1760：按 id 前缀分组，未匹配归「其他」。
  static List<(String, List<String>)> _groupFamilies(List<String> models) {
    final out = <String, List<String>>{};
    for (final m in models) {
      final family = _modelFamilyOf(m) ?? '其他';
      out.putIfAbsent(family, () => []).add(m);
    }
    return out.entries.map((e) => (e.key, e.value)).toList();
  }
}

/// 照源码 _modelFamilyOf:1728-1748（规则一字不差）。
String? _modelFamilyOf(String modelId) {
  const rules = <(String, String)>[
    (r'^(gpt|o[134])', 'GPT'),
    (r'^claude', 'Claude'),
    (r'^gemini', 'Gemini'),
    (r'^deepseek', 'DeepSeek'),
    (r'^llama', 'Llama'),
    (r'^qwen', 'Qwen'),
    (r'^glm', 'GLM'),
    (r'^kimi', 'Kimi'),
    (r'^doubao', 'Doubao'),
    (r'^minimax', 'MiniMax'),
  ];
  final lower = modelId.toLowerCase();
  for (final (pattern, label) in rules) {
    if (RegExp(pattern).hasMatch(lower)) return label;
  }
  return null;
}

/// 1:1 照源码 _CurrentModelLine:1763-1865：
/// 「模型」小标签 + 模型名(primary w600) + · + provider名 + [配置管理] 胶囊。
class _CurrentModelLine extends StatelessWidget {
  const _CurrentModelLine({
    required this.modelName,
    required this.providerName,
    required this.onManageClick,
  });

  final String modelName;
  final String providerName;
  final VoidCallback onManageClick;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 30),
        child: Row(
          children: [
            Text(
              '模型',
              style: TextStyle(fontSize: 10.5, color: AColors.muted),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    flex: 3,
                    child: Text(
                      modelName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AColors.accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '·',
                    style: TextStyle(fontSize: 10.5, color: AColors.muted),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    flex: 1,
                    child: Text(
                      providerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: AColors.muted),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            _TactilePress(
              scale: 0.94,
              haptic: true,
              onTap: onManageClick,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AColors.accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '配置管理',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: AColors.accent,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 1:1 照源码 _ModelFamilyRow:1650-1725。
/// horizontal:8 / vertical:2 / minHeight 20 / 圆角5 / labelSmall /
/// 展开 primary .08 底，chevron 12dp。
class _FamilySection extends StatelessWidget {
  const _FamilySection({
    required this.profile,
    required this.family,
    required this.modelIds,
    required this.familyKey,
    required this.expandedFamily,
    required this.animation,
    required this.index,
    required this.onFamilyToggle,
    required this.onPick,
  });

  final ProviderProfile profile;
  final String family;
  final List<String> modelIds;
  final String familyKey;
  final String? expandedFamily;
  final Animation<double> animation;
  final int index;
  final ValueChanged<String> onFamilyToggle;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final open = expandedFamily == familyKey;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _StaggeredReveal(
          animation: animation,
          index: index,
          child: _TactilePress(
            scale: 0.96,
            haptic: true,
            onTap: () => onFamilyToggle(familyKey),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: open
                    ? AColors.accent.withValues(alpha: 0.08)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(5),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 20),
                child: Row(
                  children: [
                    Text(
                      family,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: open ? AColors.accent : AColors.ink,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${modelIds.length}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: open ? FontWeight.w600 : FontWeight.normal,
                        color: open ? AColors.accent : AColors.muted,
                      ),
                    ),
                    const SizedBox(width: 2),
                    _AnimatedChevron(
                      expanded: open,
                      size: 12,
                      color: open ? AColors.accent : AColors.muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        _SmoothExpandCollapse(
          expanded: open,
          child: Padding(
            padding: const EdgeInsets.only(left: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < modelIds.length; i++)
                  _StaggeredReveal(
                    animation: animation,
                    index: index + i + 1,
                    child: _ModelNameRow(
                      modelId: modelIds[i],
                      selected: profile.config.model == modelIds[i],
                      onTap: () => onPick(modelIds[i]),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 思考强度进度条（一代 ThinkingQualitySlider 样式 + 连续拖动 + 补动画）。
/// 不再是横向胶囊——改成一代那种渐变进度条 + 圆点刻度 + 可拖动 thumb。
class _ThinkingLevelRow extends StatelessWidget {
  const _ThinkingLevelRow({required this.current, required this.onChanged});

  final ReasoningLevel current;
  final ValueChanged<ReasoningLevel> onChanged;

  @override
  Widget build(BuildContext context) {
    final levels = ReasoningLevel.values;
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 2, 14, 8),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
      ),
      child: ThinkingQualitySlider(
        labels: [for (final l in levels) l.label],
        value: current.index,
        offStop: true, // 第一档「关闭」时进度条收起
        onChanged: (i) => onChanged(levels[i.clamp(0, levels.length - 1)]),
      ),
    );
  }
}

/// 单个模型行（真源 _ModelNameRow:1867-1934）。
class _ModelNameRow extends StatelessWidget {
  const _ModelNameRow({
    required this.modelId,
    required this.selected,
    required this.onTap,
  });

  final String modelId;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 1:1 照源码 _ModelNameRow:1867-1934：
    // horizontal:8 / vertical:1 / minHeight 20 / 圆角5 / labelSmall / check 11dp
    return _TactilePress(
      scale: 0.96,
      haptic: true,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 20),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        decoration: BoxDecoration(
          color: selected
              ? AColors.accent.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                modelId,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  color: selected ? AColors.accent : AColors.ink,
                ),
              ),
            ),
            if (selected) ...[
              const SizedBox(width: 4),
              Icon(Icons.check, size: 11, color: AColors.accent),
            ],
          ],
        ),
      ),
    );
  }
}