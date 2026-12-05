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
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

/// 面板动作集合（照一代 SidebarActions 的最小子集）。
class ChatToolsActions {
  const ChatToolsActions({
    this.onPickImages,
    this.onPickFiles,
    this.onOpenTerminal,
    this.onOpenPlan,
    this.onClearChat,
    this.onSearchMessages,
  });

  final VoidCallback? onPickImages;
  final VoidCallback? onPickFiles;
  final VoidCallback? onOpenTerminal;
  final VoidCallback? onOpenPlan;

  /// 搜索本会话的消息（手机端侧边跳转轨道隐藏后的入口）。
  final VoidCallback? onSearchMessages;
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
}) {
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

class _ToolsSheet extends StatelessWidget {
  const _ToolsSheet({
    required this.actions,
    required this.terminalAvailable,
    required this.plan,
  });

  final ChatToolsActions actions;
  final bool terminalAvailable;
  final List<(String, String)> plan;

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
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
                      onPressed: actions.onPickImages,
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
                      onPressed: actions.onPickFiles,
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

            // 功能列表（照一代 AgentChatSidebar 的行样式）
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                children: [
                  _Row(
                    icon: Icons.search,
                    label: '搜索消息',
                    subtitle: '按关键词查找历史消息并跳转',
                    onTap: actions.onSearchMessages,
                  ),
                  _Row(
                    icon: Icons.checklist_outlined,
                    label: '任务规划',
                    subtitle: plan.isEmpty
                        ? 'AI 多步任务时会自动创建'
                        : '${plan.length} 项进行中',
                    onTap: actions.onOpenPlan,
                  ),
                  _Row(
                    icon: Icons.terminal_outlined,
                    label: '终端控制',
                    subtitle: terminalAvailable
                        ? '打开 proot 终端（与 AI 共享）'
                        : '未安装 proot 环境，去「下载环境」安装',
                    enabled: terminalAvailable,
                    onTap: actions.onOpenTerminal,
                  ),
                  _Row(
                    icon: Icons.delete_outline,
                    label: '清除聊天记录',
                    subtitle: '删除本会话全部消息',
                    danger: true,
                    onTap: actions.onClearChat,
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

/// 功能行（一代 SidebarRow 等价物：图标 + 标题 + 副标题）。
class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.label,
    this.subtitle,
    this.enabled = true,
    this.danger = false,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final bool enabled;
  final bool danger;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final color = danger ? AColors.danger : AColors.ink;
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(
            children: [
              Icon(icon,
                  size: 20,
                  color: danger ? AColors.danger : AColors.muted),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: color,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 11,
                          color: AColors.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}