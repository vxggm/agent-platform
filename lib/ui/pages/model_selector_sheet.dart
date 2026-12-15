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

import 'dart:math' as math;

import '../../data/config_store.dart';
import '../../data/context_budget.dart';
import '../../theme/theme_store.dart';
import '../auto_model_logo.dart';
import '../chat/composer_popup.dart' show showAnchoredPopup;
import '../chat/reasoning_picker.dart';
import '../chat/thinking_slider.dart';
import '../design/q_design.dart';

/// 弹出 Q 弹模型选择器（思考深度也在这里调，输入区不再放思考按钮）。
/// 【2026-12-07 照真源】从输入区模型胶囊上方"长出来"的锚定浮层，不是底部大 sheet。
/// 返回 (方案名, 选中的模型 id)；取消返回 null。
Future<({String profileName, String modelId})?> showModelSelectorSheet(
  BuildContext context, {
  required List<ProviderProfile> profiles,
  required String? activeName,
  required ReasoningLevel currentReasoning,
  required ValueChanged<ReasoningLevel> onReasoningChanged,
  VoidCallback? onManage,
  Rect? anchor,

  /// 【2026-12-12】立即压缩当前会话：返回省下的 token（0=没压）。
  /// 由 main.dart 注入 _chat.compressNow，弹层只负责按钮与提示。
  Future<int> Function()? onCompress,

  /// 上下文圆环数据（二代 _ChatSessionSummarySection）。
  int contextTokens = 0,
  int contextMax = 0,
}) {
  final result = ValueNotifier<({String profileName, String modelId})?>(null);
  final dismiss = ValueNotifier<bool>(false);
  // 真源 AgentChatInputSection._showModelSettingsPopup:
  //   alignEnd=false / alignment=Alignment.bottomLeft / maxWidth=300。
  return showAnchoredPopup<({String profileName, String modelId})>(
    context: context,
    anchorRect: anchor,
    dismissOut: dismiss,
    resultOut: result,
    alignment: Alignment.bottomLeft,
    maxWidth: 300,
    maxHeight: 420,
    builder: (ctx, anim, dismissNotifier) => _ModelSelectorSheet(
      profiles: profiles,
      activeName: activeName,
      currentReasoning: currentReasoning,
      onReasoningChanged: onReasoningChanged,
      onManage: onManage,
      onCompress: onCompress,
      transition: anim,
      dismiss: dismissNotifier,
      result: result,
      contextTokens: contextTokens,
      contextMax: contextMax,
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
    this.onCompress,
    this.transition,
    this.dismiss,
    this.result,
    required this.contextTokens,
    required this.contextMax,
  });

  final List<ProviderProfile> profiles;
  final String? activeName;
  final ReasoningLevel currentReasoning;
  final ValueChanged<ReasoningLevel> onReasoningChanged;
  final VoidCallback? onManage;
  final Future<int> Function()? onCompress;

  /// 当前会话上下文占用（最近一次请求的 promptTokens）与模型上下文上限。
  final int contextTokens;
  final int contextMax;

  /// 锚定浮层的形变动画（真源 transitionAnimation，驱动逐项错峰揭示）。
  final Animation<double>? transition;

  /// 外部关闭信号（锚定浮层不是路由，不能 Navigator.pop）。
  final ValueNotifier<bool>? dismiss;

  /// 选中结果回传（写好后触发 dismiss，showAnchoredPopup 读它当返回值）。
  final ValueNotifier<({String profileName, String modelId})?>? result;

  @override
  State<_ModelSelectorSheet> createState() => _ModelSelectorSheetState();
}

class _ModelSelectorSheetState extends State<_ModelSelectorSheet>
    with SingleTickerProviderStateMixin {
  /// 底部 sheet 兜底动画（无外部 transition 时自己造，驱动逐项错峰）。
  late final AnimationController _selfEntry = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  )..forward();

  Animation<double> get _entryAnim => widget.transition ?? _selfEntry;

  void _close() {
    final d = widget.dismiss;
    if (d != null) {
      d.value = true;
    } else if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  /// 当前展开的 provider（方案名），null = 全折叠。
  String? _expandedProvider;

  /// 当前展开的家族 key：'方案名||家族名'。
  String? _expandedFamily;

  /// 思考档位（本地镜像，点选即时回调 main 持久化）。
  late ReasoningLevel _reasoning = widget.currentReasoning;

  /// 上下文阈值配置（照二代 resolveContextBudget）。
  int _maxTokens = ContextPrefs.defaultMaxTokens;
  double? _ratio = ContextPrefs.defaultRatio;
  bool _revertible = true;
  bool _showContextEditor = false;
  bool _compressing = false;
  final _maxCtrl = TextEditingController();

  /// 上限输入的显示单位：token / K / M（小白友好，默认 K）。
  String _maxUnit = 'K';
  static const _units = ['token', 'K', 'M'];
  final _unitKey = GlobalKey(); // 单位切换锚定浮层的锚点

  /// 把 token 数按单位转成输入框里的显示值。
  String _displayMax(int tokens) {
    switch (_maxUnit) {
      case 'K':
        final v = tokens / 1000;
        return v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
      case 'M':
        final v = tokens / 1000000;
        return v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2);
      default:
        return '$tokens';
    }
  }

  /// 解析输入框：既认 "128K"/"1M" 带单位，也认裸数字（按当前单位算）。
  int _parseMax(String raw) {
    final s = raw.trim().toUpperCase();
    final m = RegExp(r'^([0-9]*\.?[0-9]+)\s*([KM])?$').firstMatch(s);
    if (m == null) return ContextPrefs.defaultMaxTokens;
    final num = double.tryParse(m.group(1) ?? '') ?? 0;
    final unit = m.group(2);
    final factor = unit == 'K'
        ? 1000
        : unit == 'M'
            ? 1000000
            : (_maxUnit == 'K' ? 1000 : _maxUnit == 'M' ? 1000000 : 1);
    return (num * factor).round();
  }

  @override
  void initState() {
    super.initState();
    _loadContextPrefs();
  }

  Future<void> _loadContextPrefs() async {
    final max = await ContextPrefs.loadMaxTokens();
    final ratio = await ContextPrefs.loadRatio();
    final rev = await ContextPrefs.loadRevertible();
    if (!mounted) return;
    setState(() {
      _maxTokens = max;
      _ratio = ratio;
      _revertible = rev;
      _maxCtrl.text = _displayMax(max);
    });
  }

  @override
  void dispose() {
    _maxCtrl.dispose();
    _selfEntry.dispose();
    super.dispose();
  }

  void _pick(ProviderProfile p, String modelId) {
    HapticFeedback.mediumImpact();
    // 锚定浮层不是路由，不能 Navigator.pop；写结果 + 触发外部 dismiss。
    final r = widget.result;
    if (r != null) {
      r.value = (profileName: p.name, modelId: modelId);
      _close();
    } else if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop((profileName: p.name, modelId: modelId));
    }
  }

  @override
  Widget build(BuildContext context) {
    // 【照真源】锚定浮层由外层 PopupSurface 画底色/圆角/阴影/形变，
    //   这里只出内容 Column（去掉底部 sheet 的 margin + padding + 拖拽手柄）。
    return AnimatedBuilder(
      animation: _entryAnim,
      builder: (context, _) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ---- 【2026-12-10】顶部新区域：会话概览 + 上下文圆环 + 压缩阈值 ----
            // 照二代 _ChatSessionSummarySection：圆环显示上下文占用，展开可调度上限/阈值。
            _StaggeredReveal(
              animation: _entryAnim,
              index: 0,
              child: _buildContextSection(),
            ),
            // ---- 思考程度滑块（截图2：紧接其上）----
            _StaggeredReveal(
              animation: _entryAnim,
              index: 1,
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
                animation: _entryAnim,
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
                    _close();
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
                      animation: _entryAnim,
                      index: 2 + i,
                      child: _ProviderRow(
                        profile: p,
                        active: p.name == widget.activeName,
                        expanded: _expandedProvider == p.name,
                        expandedFamily: _expandedFamily,
                        animation: _entryAnim,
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
                        _close();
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
    );
  }

  // ============================================================
  // 顶部会话概览 + 上下文圆环 + 压缩阈值（照二代 _ChatSessionSummarySection）
  // ============================================================

/// 上下文圆环 row：圆形进度条 + 占用百分比 + 上限 label，点一下展开阈值编辑。
Widget _buildContextSection() {
  final cs = Theme.of(context).colorScheme;
  // 上限优先用「当前模型的 contextWindow」，没有就用全局配置值。
  final modelMax = () {
    final cur = widget.profiles.where((p) => p.name == widget.activeName);
    if (cur.isEmpty) return 0;
    final m = cur.first.effectiveModels
        .where((x) => x.id == cur.first.config.model);
    if (m.isNotEmpty && m.first.contextWindow != null) {
      return m.first.contextWindow!;
    }
    return 0;
  }();
  final rawMax = modelMax > 0 ? modelMax : _maxTokens;
  final budget = resolveBudget(rawMax, _ratio);
  final used = widget.contextTokens;
  final fraction = budget.hasLimit && used > 0
      ? (used / budget.effectiveLimit).clamp(0.0, 1.0)
      : 0.0;
  final pct = budget.hasLimit && used > 0
      ? (used / budget.effectiveLimit * 100).toStringAsFixed(0)
      : '0';
  final tone = fraction >= 0.9
      ? cs.error
      : fraction >= 0.7
          ? cs.tertiary
          : cs.primary;

  return Padding(
    padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _showContextEditor = !_showContextEditor),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                SizedBox(
                  width: 34,
                  height: 34,
                  child: CustomPaint(
                    painter: _ContextRingPainter(
                      fraction: fraction,
                      color: tone,
                      track: cs.surfaceContainerHighest,
                    ),
                    child: Center(
                      child: Text(
                        budget.hasLimit ? '$pct%' : '—',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: tone,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('上下文占用',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AColors.ink)),
                      const SizedBox(height: 2),
                      Text(
                        budget.hasLimit
                            ? '${formatCompactTokenCount(used)} / ${formatCompactTokenCount(budget.effectiveLimit)}'
                                  '${budget.hasCompressionSupplement ? '（阈值 ${formatCompactTokenCount(budget.effectiveLimit)}）' : ''}'
                            : '未配置上下文上限',
                        style: TextStyle(fontSize: 10.5, color: AColors.muted)),
                    ],
                  ),
                ),
                Icon(
                  _showContextEditor
                      ? Icons.expand_less
                      : Icons.tune,
                  size: 16,
                  color: AColors.muted,
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          clipBehavior: Clip.antiAlias,
          child: _showContextEditor
              ? Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLowest,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _maxCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                style: TextStyle(fontSize: 12, color: AColors.ink),
                                decoration: InputDecoration(
                                  labelText: '上下文上限',
                                  hintText: _displayMax(rawMax),
                                  isDense: true,
                                ),
                                onSubmitted: (_) => _saveMax(),
                              ),
                            ),
                            const SizedBox(width: 8),
                            // 【2026-12-11】单位切换：用加号那套锚定浮层，不用系统原生下拉
                            // （原生 DropdownMenu 会被 popup 表面盖在下面 + 视觉不统一）。
                            GestureDetector(
                              key: _unitKey,
                              onTap: _showUnitMenu,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 7),
                                decoration: BoxDecoration(
                                  color: AColors.surfaceAlt,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: AColors.line.withValues(alpha: 0.7)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(_maxUnit,
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: AColors.accent,
                                            fontWeight: FontWeight.w600)),
                                    const SizedBox(width: 2),
                                    Icon(Icons.arrow_drop_down,
                                        size: 14, color: AColors.muted),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _saveMax,
                              icon: const Icon(Icons.check, size: 14),
                              label: const Text('保存上限'),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: widget.onCompress == null || _compressing
                                  ? null
                                  : _compressNow,
                              icon: _compressing
                                  ? const SizedBox(
                                      width: 14, height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2))
                                  : const Icon(Icons.compress, size: 14),
                              label: Text(_compressing ? '压缩中…' : '立即压缩'),
                            ),
                          ),
                        ]),
                        const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text('压缩阈值（占用比例触发总结）',
                          style: TextStyle(fontSize: 11, color: AColors.inkSoft)),
                    ),
                    Switch(
                      value: _ratio != null,
                      onChanged: (on) async {
                        final next = on ? ContextPrefs.defaultRatio : null;
                        setState(() => _ratio = next);
                        await ContextPrefs.saveRatio(next);
                      },
                    ),
                  ],
                ),
                if (_ratio != null)
                  Slider(
                    value: _ratio!.clamp(0.1, 0.95),
                    min: 0.1,
                    max: 0.95,
                    divisions: 17,
                    label: '${(_ratio! * 100).round()}%',
                    onChanged: (v) => setState(() => _ratio = v),
                    onChangeEnd: (v) => ContextPrefs.saveRatio(v),
                  ),
                        Row(
                          children: [
                            Expanded(
                              child: Text('可退回的压缩（保留最近原文）',
                                  style: TextStyle(fontSize: 11, color: AColors.inkSoft)),
                            ),
                            Switch(
                              value: _revertible,
                              onChanged: (v) async {
                                setState(() => _revertible = v);
                                await ContextPrefs.saveRevertible(v);
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    ),
  );
}

/// 【2026-12-11】单位选择：加号那套锚定浮层（不用系统原生下拉，
/// 原生下拉的菜单会被本弹窗的 Overlay 表面盖在下面）。
void _showUnitMenu() {
  showAnchoredPopup<String>(
    context: context,
    anchorKey: _unitKey,
    alignment: Alignment.bottomRight,
    maxWidth: 120,
    maxHeight: 180,
    builder: (ctx, anim, dismiss) {
      final reveal = Curves.easeOutCubic
          .transform(((anim.value - 0.05) / 0.5).clamp(0.0, 1.0));
      return Opacity(
        opacity: (reveal * 1.4).clamp(0.0, 1.0).toDouble(),
        child: Container(
          padding: const EdgeInsets.all(5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final u in _units)
                InkWell(
                  onTap: () {
                    if (u != _maxUnit) {
                      final tokens = _parseMax(_maxCtrl.text);
                      setState(() {
                        _maxUnit = u;
                        _maxCtrl.text = _displayMax(tokens);
                      });
                    }
                    dismiss.value = true;
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: u == _maxUnit
                          ? AColors.accentSoft
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Text(u,
                            style: TextStyle(
                              fontSize: 12,
                              color: u == _maxUnit
                                  ? AColors.accent
                                  : AColors.ink,
                              fontWeight: u == _maxUnit
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            )),
                        const Spacer(),
                        if (u == _maxUnit)
                          Icon(Icons.check, size: 13, color: AColors.accent),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// 【2026-12-12】立即压缩：调注入的 compressNow，压缩完关弹层。
Future<void> _compressNow() async {
  final fn = widget.onCompress;
  if (fn == null || _compressing) return;
  setState(() => _compressing = true);
  try {
    final saved = await fn();
    if (!mounted) return;
    _close(); // 压缩改了消息列表，弹层关掉让对话页重建
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(saved > 0
          ? '已压缩上下文：合并 $saved 条历史消息'
          : '当前会话没有可压缩的历史（至少需要 2 条消息）'),
      duration: const Duration(seconds: 3),
    ));
  } catch (e) {
    if (!mounted) return;
    _close();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('压缩失败：$e')),
    );
  } finally {
    if (mounted) setState(() => _compressing = false);
  }
}

Future<void> _saveMax() async {
  // 认 "128K"/"1M"/裸数字（按当前单位换算）。
  final v = _parseMax(_maxCtrl.text);
  await ContextPrefs.saveMaxTokens(v);
  if (!mounted) return;
  setState(() {
    _maxTokens = v;
    _maxCtrl.text = _displayMax(v); // 规范化显示（如 128000 → 128K）
  });
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('上下文上限已保存')),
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
                        ? models.first.id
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
                  ] else ...[
                    // 【照真源 AgentModelProviderRow:1503-1520】
                    //   单模型 provider 不展开，右侧直接显示模型名 + 选中勾。
                    //   之前这里什么都没有，单模型方案看上去像个死行。
                    Flexible(
                      child: Text(
                        models.isEmpty ? profile.config.kind.label : models.first.id,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: TextStyle(fontSize: 10.5, color: AColors.muted),
                      ),
                    ),
                    if (active) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.check, size: 12, color: AColors.accent),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
        if (hasMultiple)
          _SmoothExpandCollapse(
            expanded: expanded,
            child: Container(
              // 【照真源 :1527-1545】展开体左侧 1.5dp 竖线 + margin left 15。
              //   没有这条线，家族/模型层级全靠缩进，看不出从属关系。
              margin: const EdgeInsets.only(left: 15, top: 2, bottom: 2),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: AColors.accent.withValues(alpha: 0.24),
                    width: 1.5,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _familySections(families, animation),
              ),
            ),
          ),
      ],
    );
  }

  /// 展开后的家族/模型区（真源 _familySections:1561-1646）。
  ///
  /// 【关键分支】只有 **一个** 家族时不显示家族行，直接把模型平铺 ——
  ///   真源 `if (families.length <= 1)`。以前我们无脑显示家族行，
  ///   一个 3 模型方案会看到「GPT 3」这种没意义的中间层。
  List<Widget> _familySections(
    List<(String, List<ModelProfile>)> families,
    Animation<double> anim,
  ) {
    if (families.length <= 1) {
      final models = families.isEmpty ? const <ModelProfile>[] : families.first.$2;
      return <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < models.length; i++)
                _StaggeredReveal(
                  animation: anim,
                  index: i,
                  child: _ModelNameRow(
                    model: models[i],
                    selected: profile.config.model == models[i].id,
                    onTap: () => onPick(models[i].id),
                  ),
                ),
            ],
          ),
        ),
      ];
    }
    return <Widget>[
      for (var fi = 0; fi < families.length; fi++) ...[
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
    ];
  }

  /// 照源码 _modelFamilies:1751-1760：按 id 前缀分组，未匹配归「其他」。
  static List<(String, List<ModelProfile>)> _groupFamilies(
      List<ModelProfile> models) {
    final out = <String, List<ModelProfile>>{};
    for (final m in models) {
      final family = _modelFamilyOf(m.id) ?? '其他';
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
  final List<ModelProfile> modelIds;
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
          child: Container(
            // 【照真源 :1611-1623】家族展开体再套一层 1.2dp 竖线 +
            //   margin left 14 / padding left 8，形成「provider → 家族 → 模型」
            //   三级视觉层次。我们之前只有一层缩进，层级看不出来。
            margin: const EdgeInsets.only(left: 14, top: 1, bottom: 2),
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: AColors.accent.withValues(alpha: 0.22),
                  width: 1.2,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < modelIds.length; i++)
                  _StaggeredReveal(
                    animation: animation,
                    index: index + i + 1,
                    child: _ModelNameRow(
                      model: modelIds[i],
                      selected: profile.config.model == modelIds[i].id,
                      onTap: () => onPick(modelIds[i].id),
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
        // 【2026-12-11】档位名直接用小写 API 名（none/auto/low/medium/high/xhigh/max），
        // 与二代 thinkingLevelName 一致；不再在轨道上方另起一排字母。
        labels: [for (final l in levels) l.effort],
        value: current.index,
        offStop: true, // 第一档「关闭」时进度条收起
        onChanged: (i) => onChanged(levels[i.clamp(0, levels.length - 1)]),
      ),
    );
  }
}

/// 单个模型行（真源 _ModelNameRow:1867-1934）。
/// horizontal:8 / vertical:1 / minHeight 20 / 圆角5 / labelSmall / check 11dp
/// 【12-07 二改】按二代 _modelMetaChips 补上下文胶囊，显示名取 listedName。
class _ModelNameRow extends StatelessWidget {
  const _ModelNameRow({
    required this.model,
    required this.selected,
    required this.onTap,
  });

  final ModelProfile model;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ctx = model.contextLabel;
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
                model.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                  color: selected ? AColors.accent : AColors.ink,
                ),
              ),
            ),
            if (ctx != null) ...[
              const SizedBox(width: 4),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: AColors.lineSoft.withValues(alpha: 0.7),
                  ),
                ),
                child: Text(
                  ctx,
                  style: TextStyle(fontSize: 9, color: AColors.muted),
                ),
              ),
            ],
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

/// 上下文占用圆环（二代 telemetry radial arc 的极简版）。
/// 底轨道 + 从顶部顺时针的进度弧，颜色按占用档位（primary/tertiary/error）。
class _ContextRingPainter extends CustomPainter {
  const _ContextRingPainter({
    required this.fraction,
    required this.color,
    required this.track,
  });

  final double fraction;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (size.width < size.height ? size.width : size.height) / 2 - 2.5;
    if (radius <= 0) return;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final sweep = 2 * math.pi;
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = track;
    canvas.drawArc(rect, 0, sweep, false, base);
    if (fraction > 0) {
      final arc = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = color;
      canvas.drawArc(rect, -math.pi / 2, sweep * fraction.clamp(0.0, 1.0),
          false, arc);
    }
  }

  @override
  bool shouldRepaint(covariant _ContextRingPainter old) =>
      old.fraction != fraction || old.color != color || old.track != track;
}