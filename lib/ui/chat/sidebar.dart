// 会话侧栏。手机上是抽屉内容，桌面上是常驻栏。
//
// 【平移来源】Android 侧 ui/SessionDrawer.kt 的 SessionDrawerContent：
//   顶栏：50dp 圆形头像（accentSoft 底 + accent 图标）+ 名字/副标题 + 关闭按钮
//   列表：会话项，当前项高亮
//   底栏：分隔线 + 四宫格（22dp 图标 + 10sp 文字）
//
// 【桌面与手机的唯一区别】
//   手机：宽 ≤ 300dp（widthIn(max = 300.dp)），有「关闭」按钮
//   桌面：固定 280dp 常驻，**没有关闭按钮**（关不掉，它就是布局的一部分）
//   这个差异通过 [isPersistent] 控制，其余像素值完全一致。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import 'top_bar.dart';

/// 一条会话摘要（UI 层模型）。
class SessionItem {
  const SessionItem({
    required this.id,
    required this.title,
    this.subtitle,
    this.mode = SessionMode.chat,
    this.unread = false,
  });

  final String id;
  final String title;
  final String? subtitle;
  final SessionMode mode;
  final bool unread;
}

/// 会话侧栏内容。手机塞进 Drawer，桌面直接放在 Row 左侧。
class SessionSidebar extends StatelessWidget {
  const SessionSidebar({
    super.key,
    required this.sessions,
    required this.currentId,
    required this.onOpen,
    this.onClose,
    this.onNewChat,
    this.onDelete,
    this.onRename,
    this.onOpenProfile,
    this.onOpenFiles,
    this.onOpenForum,
    this.onOpenMarket,
    this.onOpenSettings,
    this.userName,
    this.loggedIn = false,
    this.avatarUrl = '',
    this.isPersistent = false,
  });

  final List<SessionItem> sessions;
  final String currentId;
  final ValueChanged<SessionItem> onOpen;

  /// 仅手机抽屉模式需要；桌面常驻时传 null。
  final VoidCallback? onClose;

  final VoidCallback? onNewChat;

  /// 删除会话（传 sessionId）。
  ///
  /// 【为什么用长按而不是常驻删除按钮】
  ///   侧栏条目只有 280dp 宽，每条挂一个删除图标会把标题挤没。
  ///   原版也是长按/右键出菜单。桌面端另加鼠标右键。
  final ValueChanged<String>? onDelete;

  /// 重命名会话（传 sessionId，新标题由调用方弹框拿）。
  ///
  /// 【为什么和删除合并进同一个长按菜单】
  ///   侧栏条目空间有限，挂两个图标会挤压标题。
  ///   一代也是长按出菜单再选「重命名 / 删除」。
  final ValueChanged<String>? onRename;
  final VoidCallback? onOpenProfile;
  final VoidCallback? onOpenFiles;
  final VoidCallback? onOpenForum;
  final VoidCallback? onOpenMarket;
  final VoidCallback? onOpenSettings;
  final String? userName;
  final bool loggedIn;

  /// 用户头像 URL（支持 gif/webp 动图，Flutter Image.network 原生逐帧）。
  final String avatarUrl;

  /// true = 桌面常驻（280dp 固定，无关闭按钮，无遮罩）。
  final bool isPersistent;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: isPersistent ? 280 : null,
      constraints: isPersistent
          ? const BoxConstraints.expand(width: 280)
          : const BoxConstraints(maxWidth: 300),
      color: AColors.surface,
      child: SafeArea(
        right: false,
        child: Column(
          children: [
            _header(context),
            _newChatButton(),
            const SizedBox(height: 4),
            Expanded(child: _sessionList(context)),
            _footer(context),
          ],
        ),
      ),
    );
  }

  // ---------------- 顶部：头像 + 名字 ----------------
  Widget _header(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 16),
      child: Row(
        children: [
          GestureDetector(
            onTap: onOpenProfile,
            child: Container(
              width: 50,
              height: 50,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
              ),
              child: ClipOval(
                  child: (loggedIn && avatarUrl.isNotEmpty)
                      ? Image.network(
                          avatarUrl,
                          width: 50,
                          height: 50,
                          fit: BoxFit.cover,
                          // gif/webp 动图由 Flutter 原生逐帧播放，无需特殊处理
                          errorBuilder: (_, __, ___) => Container(
                            color: AColors.accentSoft,
                            child: Icon(Icons.person_outline,
                                color: AColors.accent, size: 26),
                          ),
                        )
                      : Container(
                          color: AColors.accentSoft,
                          child: Icon(
                            Icons.person_outline,
                            color: AColors.accent,
                            size: 26,
                          ),
                        ),
                ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: GestureDetector(
              onTap: onOpenProfile,
              behavior: HitTestBehavior.opaque,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    loggedIn ? (userName ?? '已登录') : '登录 / 注册',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AColors.ink,
                    ),
                  ),
                  Text(
                    loggedIn ? '个人信息与钱包' : '开始你的创作',
                    style: TextStyle(fontSize: 12, color: AColors.muted),
                  ),
                ],
              ),
            ),
          ),
          // 关闭按钮只有抽屉模式才有（桌面常驻关不掉）
          if (!isPersistent && onClose != null)
            IconButton(
              onPressed: onClose,
              icon: const Icon(Icons.close, size: 20),
              color: AColors.muted,
              tooltip: '关闭会话列表',
            ),
        ],
      ),
    );
  }

  // ---------------- 新建会话 ----------------
  Widget _newChatButton() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Material(
        color: AColors.accentSoft,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onNewChat,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.add, size: 18, color: AColors.accent),
                const SizedBox(width: 8),
                Text(
                  '新建会话',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AColors.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------- 会话列表 ----------------
  Widget _sessionList(BuildContext context) {
    if (sessions.isEmpty) {
      return Center(
        child: Text(
          '还没有会话',
          style: TextStyle(fontSize: 13, color: AColors.faint),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      itemCount: sessions.length,
      itemBuilder: (_, i) {
        final s = sessions[i];
        final selected = s.id == currentId;
        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Material(
            color: selected ? AColors.accentGhost : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              onTap: () => onOpen(s),
              onLongPress: () => _showMenu(context, s),
              onSecondaryTap: () => _showMenu(context, s),
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Icon(
                      s.mode.icon,
                      size: 16,
                      color: selected ? AColors.accent : AColors.muted,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight:
                                  selected ? FontWeight.w600 : FontWeight.w400,
                              color: AColors.ink,
                            ),
                          ),
                          if (s.subtitle != null &&
                              s.subtitle!.trim().isNotEmpty)
                            Text(
                              s.subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                color: AColors.muted,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (s.unread)
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: AColors.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ---------------- 底部四宫格 ----------------
  Widget _footer(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(height: 1, color: AColors.lineSoft),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _FooterAction(
                icon: Icons.folder_open_outlined,
                label: '文件',
                onTap: onOpenFiles,
              ),
              _FooterAction(
                icon: Icons.forum_outlined,
                label: '论坛',
                onTap: onOpenForum,
              ),
              _FooterAction(
                // 【2026-12-10】入口指向二代 MCP 市场，名字保持两字与其它一致。
                icon: Icons.cable_outlined,
                label: '市场',
                onTap: onOpenMarket,
              ),
              _FooterAction(
                icon: Icons.settings_outlined,
                label: '设置',
                onTap: onOpenSettings,
              ),
            ],
          ),
        ),
      ],
    );
  }
  /// 删除确认。
  ///
  /// 【为什么一定要二次确认】
  ///   会话是不可撤销的删除（文件直接删）。长按很容易误触，
  ///   没有确认框的话用户一不小心就丢一整段对话。
  /// 长按菜单：重命名 / 删除。
  ///
  /// 【为什么不直接长按即删】
  ///   删除不可逆，长按直接删太容易误触。先出菜单让用户明确选。
  void _showMenu(BuildContext context, SessionItem s) {
    if (onDelete == null && onRename == null) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        child: Container(
          margin: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AColors.surface,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text(
                  s.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AColors.ink,
                  ),
                ),
              ),
              if (onRename != null)
                ListTile(
                  leading: Icon(Icons.edit_outlined,
                      size: 20, color: AColors.inkSoft),
                  title: Text(
                    '重命名',
                    style: TextStyle(fontSize: 14, color: AColors.ink),
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    onRename!(s.id);
                  },
                ),
              if (onDelete != null)
                ListTile(
                  leading: Icon(Icons.delete_outline,
                      size: 20, color: AColors.danger),
                  title: Text(
                    '删除',
                    style: TextStyle(fontSize: 14, color: AColors.danger),
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _confirmDelete(context, s);
                  },
                ),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, SessionItem s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除会话'),
        content: Text('「${s.title}」将被永久删除，无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: AColors.danger),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) onDelete?.call(s.id);
  }
}

/// 底部四宫格按钮：22dp 图标 + 10sp 文字 + 12dp 圆角。
/// 像素值照搬 Kotlin DrawerFooterAction。
class _FooterAction extends StatelessWidget {
  const _FooterAction({
    required this.icon,
    required this.label,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22, color: AColors.inkSoft),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(color: AColors.muted, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }


}