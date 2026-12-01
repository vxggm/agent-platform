// 消息下方的小号操作按钮行 —— 照一代 ui/RikkaMessageActions.kt 移植。
//
// 【一代的规格（逐条对照 RikkaMessageActions.kt）】
//   · 按钮顺序：复制 → 重新生成 → 更多 → 分支选择器 → 时间
//   · 图标 18dp、容器 32dp、间距 4dp、颜色 ChatMuted
//   · 分支选择器只在 count > 1 时显示：左箭头 + "n/m" + 右箭头，
//     到头的那侧箭头半透明不可点
//   · 「更多」弹出动作面板：编辑 / 删除（破坏性项红字）
//
// 【为什么按钮这么小（32dp 而不是 48dp）】
//   一代注释写得很清楚：48dp 最小触控会把整行间距撑开，
//   视觉上按钮之间出现大空洞。32dp + 18dp 图标紧凑且仍可点。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

/// 消息操作栏。顺序与一代一致：复制 → 重新生成 → 更多 → 分支。
class MessageActionRow extends StatelessWidget {
  const MessageActionRow({
    super.key,
    this.onCopy,
    this.onRegenerate,
    this.onEdit,
    this.onDelete,
    this.branchIndex = 0,
    this.branchCount = 1,
    this.onBranchChange,
  });

  final VoidCallback? onCopy;
  final VoidCallback? onRegenerate;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final int branchIndex;
  final int branchCount;
  final ValueChanged<int>? onBranchChange;

  @override
  Widget build(BuildContext context) {
    final hasMore = onEdit != null || onDelete != null;
    return Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (onCopy != null)
          _ActionBtn(
            icon: Icons.copy_outlined,
            tooltip: '复制',
            onTap: onCopy!,
          ),
        if (onRegenerate != null)
          _ActionBtn(
            icon: Icons.refresh,
            tooltip: '重新生成',
            onTap: onRegenerate!,
          ),
        if (hasMore)
          _ActionBtn(
            icon: Icons.more_vert,
            tooltip: '更多',
            onTap: () => _showSheet(context),
          ),
        if (branchCount > 1 && onBranchChange != null)
          _BranchSelector(
            index: branchIndex,
            count: branchCount,
            onChange: onBranchChange!,
          ),
      ],
    );
  }

  /// 「更多」动作面板（对应一代 ChatMessageActionsSheet）。
  void _showSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        child: Container(
          margin: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AColors.surface,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (onEdit != null)
                _sheetItem(
                  ctx,
                  icon: Icons.edit_outlined,
                  label: '编辑消息',
                  first: true,
                  onTap: onEdit!,
                ),
              if (onDelete != null)
                _sheetItem(
                  ctx,
                  icon: Icons.delete_outline,
                  label: '删除消息',
                  destructive: true,
                  last: onEdit == null,
                  onTap: onDelete!,
                ),
              const SizedBox(height: 2),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheetItem(
    BuildContext ctx, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool destructive = false,
    bool first = false,
    bool last = false,
  }) {
    final fg = destructive ? AColors.danger : AColors.inkSoft;
    final bg = destructive ? AColors.dangerSoft : AColors.surfaceAlt;
    final radius = BorderRadius.vertical(
      top: first ? const Radius.circular(16) : Radius.zero,
      bottom: last ? const Radius.circular(16) : Radius.zero,
    );
    return Material(
      color: bg,
      borderRadius: radius,
      child: InkWell(
        onTap: () {
          Navigator.of(ctx).pop();
          onTap();
        },
        borderRadius: radius,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon, size: 20, color: fg),
              const SizedBox(width: 14),
              Text(
                label,
                style: TextStyle(fontSize: 14, color: fg),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 小号圆形图标按钮（对应一代 ChatMessageActionButton）。
class _ActionBtn extends StatelessWidget {
  const _ActionBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          child: Icon(icon, size: 18, color: ChatMuted),
        ),
      ),
    );
  }
}

/// 分支选择器（对应一代 ChatMessageBranchSelector）。
///
/// 【为什么只有 count > 1 才显示】
///   只有一条回复时「1/1」没有信息量，还占一行。
///   一代 ChatMessageBranch.kt:37 的条件就是 messages.size > 1。
class _BranchSelector extends StatelessWidget {
  const _BranchSelector({
    required this.index,
    required this.count,
    required this.onChange,
  });

  final int index;
  final int count;
  final ValueChanged<int> onChange;

  @override
  Widget build(BuildContext context) {
    if (count <= 1) return const SizedBox.shrink();
    final atStart = index <= 0;
    final atEnd = index >= count - 1;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _arrow(
          Icons.keyboard_arrow_left,
          enabled: !atStart,
          onTap: () => onChange(index - 1),
        ),
        Text(
          '${index + 1}/$count',
          style: TextStyle(fontSize: 11, color: ChatMuted),
        ),
        _arrow(
          Icons.keyboard_arrow_right,
          enabled: !atEnd,
          onTap: () => onChange(index + 1),
        ),
      ],
    );
  }

  Widget _arrow(IconData icon, {required bool enabled, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(
          icon,
          size: 16,
          color: enabled ? ChatMuted : ChatMuted.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}