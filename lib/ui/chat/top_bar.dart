// 对话页顶部栏，平移自 Android 侧 ui/RikkaChatTopBar.kt
// （源头 RikkaHub 3.1.1 ChatPage.kt:560-643 的 private fun TopBar）。
//
// 【必须保持的三个特征】——这是它区别于"普通 App 顶栏"的地方：
//   1. 标题**左对齐**，不是居中。
//   2. 标题字号 = bodyMedium（正文大小，约 14sp），不是 21sp 加粗。
//   3. 标题下方第二行副标题：labelSmall + **8sp** + 65% 透明度。
//   外加：背景**完全透明**（containerColor = Color.Transparent），
//   让聊天背景图透上来。
//
// 【legacyUi 两种形态】照 Kotlin 原文：
//   legacyUi = true  （旧款）→ 左：返回箭头；右：菜单（开侧栏）
//   legacyUi = false （新款）→ 左：会话列表按钮；右：新建会话
//
// 【会话类型图标】Kotlin 用 SessionModeIcon 按 mode 出图标，24dp，
//   与标题之间 10dp。这里保留同一尺寸与间距。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

/// 会话类型。对应 Kotlin 侧 SessionModeIcon 支持的 mode 字符串。
enum SessionMode {
  chat('chat', Icons.forum_outlined),
  terminal('terminal', Icons.terminal_outlined),
  reverse('reverse', Icons.build_outlined),
  web('web', Icons.public_outlined),
  video('video', Icons.movie_outlined);

  const SessionMode(this.id, this.icon);

  final String id;
  final IconData icon;

  static SessionMode fromId(String? id) => SessionMode.values.firstWhere(
        (e) => e.id == (id ?? 'chat').toLowerCase(),
        orElse: () => SessionMode.chat,
      );
}

class RikkaChatTopBar extends StatelessWidget implements PreferredSizeWidget {
  const RikkaChatTopBar({
    super.key,
    required this.title,
    required this.subtitle,
    required this.mode,
    required this.legacyUi,
    required this.onBack,
    required this.onClickTitle,
    required this.onOpenMenu,
    this.onNewChat,
    this.onOpenTerminal,
  });

  final String title;
  final String subtitle;
  final SessionMode mode;
  final bool legacyUi;
  final VoidCallback onBack;
  final VoidCallback onClickTitle;
  final VoidCallback onOpenMenu;
  final VoidCallback? onNewChat;

  /// 【2026-12-06 主人定案】顶栏新对话加号旁的终端图标：一键切终端。
  final VoidCallback? onOpenTerminal;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AppBar(
      // 背景完全透明，让聊天背景透上来（Kotlin: containerColor = Color.Transparent）
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      automaticallyImplyLeading: false,
      leadingWidth: 56,
      leading: legacyUi
          // 旧款：返回箭头
          ? IconButton(
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back),
              color: AColors.inkSoft,
              tooltip: '返回',
            )
          // 新款：会话列表（开抽屉）
          : IconButton(
              onPressed: onBack,
              icon: const Icon(Icons.menu),
              color: AColors.inkSoft,
              tooltip: '会话列表',
            ),
      titleSpacing: 0,
      title: InkWell(
        onTap: onClickTitle,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 类型图标 24dp，与标题间距 10dp（Kotlin: padding(end = 10.dp), size = 24.dp）
              Icon(mode.icon, size: 24, color: AColors.inkSoft),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 标题：bodyMedium（约 14sp），左对齐，单行省略
                    Text(
                      title.trim().isEmpty ? '新对话' : title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14, // bodyMedium
                        fontWeight: FontWeight.w500,
                        color: AColors.ink,
                      ),
                    ),
                    // 副标题：8sp + 65% 透明度（Kotlin: labelSmall.copy(fontSize = 8.sp)，alpha 0.65）
                    if (subtitle.trim().isNotEmpty)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 8,
                          color: AColors.ink.withValues(alpha: 0.65),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        // 【2026-12-06 主人定案】新对话加号旁的终端图标：一键切终端。
        // 字形用 Operit AI 顶栏同款 —— Material Icons 的 filled Terminal
        // （Operit 是 Compose 应用，Icons.Default.Terminal 即此字形，
        //  APK 内无独立图标资源，视觉等价 = filled 版）。
        if (onOpenTerminal != null)
          IconButton(
            onPressed: onOpenTerminal,
            // 【高度对齐】size 24 与相邻图标一致（24dp 是 AppBar 图标标准，
            //  之前 20dp 反而造成基线错位）；filled 字形与 Operit 同款。
            icon: const Icon(Icons.terminal, size: 24),
            // 【黑白配】inkSoft 与相邻按钮同色调（浅色=深灰黑、深色=浅灰白）
            color: AColors.inkSoft,
            tooltip: '终端',
          ),
        if (legacyUi)
          IconButton(
            onPressed: onOpenMenu,
            icon: const Icon(Icons.menu),
            color: AColors.inkSoft,
            tooltip: '会话工具',
          )
        else
          IconButton(
            onPressed: onNewChat ?? onOpenMenu,
            icon: const Icon(Icons.add_comment_outlined),
            color: AColors.inkSoft,
            tooltip: '新建会话',
          ),
      ],
    );
  }
}