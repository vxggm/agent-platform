// 加号工具面板 —— 照一代 ChatToolsSheet.kt + AgentChatSidebar 重做。
//
// 【一代真值（ChatToolsSheet.kt）】
//   加号 → ModalBottomSheet（85% 屏高，Surface 底，skipPartiallyExpanded）
//   内容两段：
//     1. 顶部 OutlinedButton 横排：「选择图片」「选择文件」
//     2. AgentChatSidebar 功能列表：
//        任务规划 / 对话小窗 / 终端控制 / 浏览 AI 操作 /
//        本会话提示词 / 重新生成标题 / 清除聊天记录
//
// 【二代落地范围（2026-12-02）】
//   · 选择图片   ✅（image_picker 已通）
//   · 选择文件   ✅（file_selector 已通，走 forum multipart 同款 UI）
//   · 终端控制   ✅（proot/共享终端已落地，有环境则进，无环境提示去下载）
//   · 任务规划   ✅（ToolRegistry.plan 状态驱动）
//   · 清除聊天记录 ✅
//   · 其余（小窗/文件历史/提示词/重命名标题）一代功能，
//     二代尚未实装的**不放假按钮**，如实缺位。
//
// 【为什么 85% 屏高而不是内容自适应】
//   一代 skipPartiallyExpanded + fillMaxHeight(.85f)：功能列表项多，
//   自适应高度会让 sheet 在「选项少时太矮、选项多时盖屏」之间跳动；
//   固定 85% 保证永远是「面板」的观感而不是「弹窗」。
//
// 【2026-12-07 Q 弹还原】主人「加号也要改成那样」——
//   照搬 49 版 InputMenuPopupTransition 弹簧容器形变入场
//   （openSpring 420/23，scale 0.9→1.06→1.0）+ 功能行按压缩放 0.96
//   + HapticFeedback 震动 + 顶部双按钮 Q 弹。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/services.dart' show HapticFeedback;

import '../../theme/theme_store.dart';
import '../design/q_design.dart';
import 'composer_popup.dart';

/// 面板动作集合（照一代 SidebarActions 的最小子集）。
class ChatToolsActions {
  const ChatToolsActions({
    this.onPickImages,
    this.onPickFiles,
    this.onOpenTerminal,
    this.onOpenPlan,
    this.onBindWorkspace,
    this.workspaceLabel,
    this.onClearChat,
    this.onSearchMessages,
    this.showTimestamp,
    this.onShowTimestampChanged,
  });

  final VoidCallback? onPickImages;
  final VoidCallback? onPickFiles;
  final VoidCallback? onOpenTerminal;
  final VoidCallback? onOpenPlan;

  /// 【2026-12-07】绑定自定义工作区（替代死磕内置工作区）。
  final VoidCallback? onBindWorkspace;

  /// 当前工作区描述（显示用，如「/sdcard/项目」或「默认会话工作区」）。
  final String? workspaceLabel;

  /// 搜索本会话的消息（手机端侧边跳转轨道隐藏后的入口）。
  final VoidCallback? onSearchMessages;

  /// 【时间戳开关】候选项与回调。
  ///   为 null 时面板不显示该开关（保持向后兼容）。
  final bool? showTimestamp;
  final ValueChanged<bool>? onShowTimestampChanged;
  // 对话小窗已移除（2026-12-03 主人定案：二代悬浮窗体验不达标，砍掉）
  final VoidCallback? onClearChat;
}

/// 打开加号工具面板。
Future<void> showChatToolsSheet(
  BuildContext context, {
  required ChatToolsActions actions,
  /// 终端是否可用（proot 环境已装）。false 时终端项显示「未安装」。
  required bool terminalAvailable,
  /// 当前任务规划（plan 工具的内存态），空 = 没有计划。
  List<(String, String)> plan = const [],
  /// 【2026-12-07】加号锚点矩形。传了就弹锚定浮层（二代 tune 那样），
  /// 不传则退回底部 sheet（兼容旧调用）。
  Rect? anchor,
}) {
  if (anchor != null) {
    return showAnchoredPopup<void>(
      context: context,
      anchorRect: anchor,
      alignment: Alignment.bottomLeft,
      maxWidth: 300,
      maxHeight: 420,
      builder: (ctx, anim, dismiss) => _ToolsSheet(
        actions: actions,
        terminalAvailable: terminalAvailable,
        plan: plan,
        dismiss: dismiss,
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => _ToolsSheet(
      actions: actions,
      terminalAvailable: terminalAvailable,
      plan: plan,
    ),
  );
}

class _ToolsSheet extends StatefulWidget {
  const _ToolsSheet({
    required this.actions,
    required this.terminalAvailable,
    required this.plan,
    this.dismiss,
  });

  final ChatToolsActions actions;
  final bool terminalAvailable;
  final List<(String, String)> plan;

  /// 锚定弹窗的关闭信号（底部 sheet 模式为 null）。
  final ValueNotifier<bool>? dismiss;

  @override
  State<_ToolsSheet> createState() => _ToolsSheetState();
}

class _ToolsSheetState extends State<_ToolsSheet>
    with SingleTickerProviderStateMixin {
  /// 弹簧容器形变入场（真源 InputMenuPopupTransition:120-278）。
  static const SpringDescription _openSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 23.0,
  );
  static const Tolerance _openTolerance = Tolerance(
    distance: 0.0005,
    velocity: 0.005,
  );

  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
  );

  @override
  void initState() {
    super.initState();
    // 入场：0→1 过冲（scale 会到 1.06 再回落，弹簧自然产生 Q 弹）。
    unawaited(_controller.animateWith(SpringSimulation(
      _openSpring,
      0.0,
      1.0,
      2.2,
      tolerance: _openTolerance,
    )));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        // 真源 259-265：scale = 0.90 + 0.10*t，clamp 到 1.06（过冲回弹）；
        // dy = 10*(1-t)，从下滑入。
        final s = (0.90 + 0.10 * t).clamp(0.20, 1.06);
        return Transform.translate(
          offset: Offset(0, 10.0 * (1.0 - t)),
          child: Transform.scale(
            scale: s,
            alignment: Alignment.bottomCenter,
            child: Opacity(
              opacity: (t / 0.22).clamp(0.0, 1.0),
              child: _buildSheet(h),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSheet(double h) {
    return Container(
      // 【85% 屏高】照一代 fillMaxHeight(.85f)
      height: h * 0.85,
      margin: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶把手
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 6),
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: AColors.line,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            // 顶部双按钮（照一代 OutlinedButton 横排）
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                         HapticFeedback.selectionClick();
                         widget.actions.onPickImages?.call();
                       },
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: AColors.line),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        '选择图片',
                        style: TextStyle(
                            fontSize: 13.5, color: AColors.ink),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                         HapticFeedback.selectionClick();
                         widget.actions.onPickFiles?.call();
                       },
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: AColors.line),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        '选择文件',
                        style: TextStyle(
                            fontSize: 13.5, color: AColors.ink),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Divider(height: 1, color: AColors.lineSoft),

            // 功能列表（照一代 AgentChatSidebar 的行样式 + 49 版逐项错峰揭示）
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                children: [
                  // 【2026-12-07】自定义工作区入口（放最前，最常用）
                  _StaggerRow(
                    index: 0,
                    child: _Row(
                      icon: Icons.folder_open_outlined,
                      label: '绑定工作区',
                      subtitle: widget.actions.workspaceLabel ?? '点此选择自定义工作目录',
                      onTap: widget.actions.onBindWorkspace,
                    ),
                  ),
                  _StaggerRow(
                    index: 1,
                    child: _Row(
                      icon: Icons.search,
                      label: '搜索消息',
                      subtitle: '按关键词查找历史消息并跳转',
                      onTap: widget.actions.onSearchMessages,
                    ),
                  ),
                  _StaggerRow(
                    index: 1,
                    child: _Row(
                      icon: Icons.checklist_outlined,
                      label: '任务规划',
                      subtitle: widget.plan.isEmpty
                          ? 'AI 多步任务时会自动创建'
                          : '${widget.plan.length} 项进行中',
                      onTap: widget.actions.onOpenPlan,
                    ),
                  ),
                  _StaggerRow(
                    index: 2,
                    child: _Row(
                      icon: Icons.terminal_outlined,
                      label: '终端控制',
                      subtitle: widget.terminalAvailable
                          ? '打开 proot 终端（与 AI 共享）'
                          : '未安装 proot 环境，去「下载环境」安装',
                      enabled: widget.terminalAvailable,
                      onTap: widget.actions.onOpenTerminal,
                    ),
                  ),
                  if (widget.actions.showTimestamp != null)
                    _StaggerRow(
                      index: 3,
                      child: _Row(
                        icon: Icons.schedule,
                        label: '显示消息时间戳',
                        subtitle: widget.actions.showTimestamp! ? '已开启' : '已关闭',
                        onTap: () => widget.actions.onShowTimestampChanged
                            ?.call(!widget.actions.showTimestamp!),
                        trailing: Switch(
                          value: widget.actions.showTimestamp!,
                          onChanged: (v) =>
                              widget.actions.onShowTimestampChanged?.call(v),
                        ),
                      ),
                    ),
                  _StaggerRow(
                    index: 4,
                    child: _Row(
                      icon: Icons.delete_outline,
                      label: '清除聊天记录',
                      subtitle: '删除本会话全部消息',
                      danger: true,
                      onTap: widget.actions.onClearChat,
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
}

/// 逐项错峰揭示（真源 _StaggerReveal：index*0.055 + easeOutCubic + 上移 10px）。
class _StaggerRow extends StatefulWidget {
  const _StaggerRow({required this.index, required this.child});
  final int index;
  final Widget child;

  @override
  State<_StaggerRow> createState() => _StaggerRowState();
}

class _StaggerRowState extends State<_StaggerRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(
      Duration(milliseconds: widget.index * 55),
      () {
        if (mounted) _c.forward();
      },
    );
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final start = (widget.index * 0.055).clamp(0.0, 1.0);
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, built) {
        final p = Curves.easeOutCubic.transform(
          ((_c.value - start) / 0.52).clamp(0.0, 1.0),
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

/// 功能行（SidebarRow 等价物：图标 + 标题 + 副标题 + 可选尾部控件）。
///
/// 【为什么支持 trailing】
///   加号面板里既有「点了就执行」的动作行（搜索消息/任务规划/终端控制），
///   也有「就地切换状态」的设置行（显示消息时间戳）。
///   后者不需要跳转，只需要右侧一个 Switch —— trailing 就是给它用的。
class _Row extends StatefulWidget {
  const _Row({
    required this.icon,
    required this.label,
    this.subtitle,
    this.enabled = true,
    this.danger = false,
    this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final bool enabled;
  final bool danger;
  final VoidCallback? onTap;

  /// 右侧尾部（开关 / 值 / 箭头）。
  ///
  /// 【注意】有 trailing 时整行的 onTap 仍然可用（点整行也能切换），
  /// 但 Switch 自己的点击不会被行吞掉 —— Switch 是独立手势识别器，
  /// 会优先拿到点击。
  final Widget? trailing;

  @override
  State<_Row> createState() => _RowState();
}

/// 功能行的按压态（49 版 ThemeComposerTactilePress：scale 0.96 + 震动）。
class _RowState extends State<_Row> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.danger ? AColors.danger : AColors.ink;
    return Opacity(
      opacity: widget.enabled ? 1.0 : 0.45,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: widget.enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: widget.enabled ? () => setState(() => _pressed = false) : null,
        onTap: widget.enabled && widget.onTap != null
            ? () {
                HapticFeedback.selectionClick();
                widget.onTap!();
              }
            : null,
        child: AnimatedScale(
          scale: _pressed ? 0.96 : 1.0,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutBack,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Row(
              children: [
                Icon(
                  widget.icon,
                  size: 20,
                  color: widget.danger ? AColors.danger : AColors.muted,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.label,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: color,
                        ),
                      ),
                      if (widget.subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          widget.subtitle!,
                          style: TextStyle(
                            fontSize: 11,
                            color: AColors.muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (widget.trailing != null) ...[
                  const SizedBox(width: 12),
                  widget.trailing!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
