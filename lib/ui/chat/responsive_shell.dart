// 响应式布局壳。同一份对话页代码，按窗口宽度切换外壳。
//
// 【断点】（对齐 Material 3 的 window size class）
//   compact   < 600dp   手机竖屏      → 抽屉式侧栏 + 全宽聊天
//   medium    600–839   折叠屏/平板竖 → 窄常驻侧栏（可折叠）
//   expanded  ≥ 840dp   平板横屏/桌面  → 常驻侧栏 280dp + 聊天区
//
// 【桌面适配的 5 个要点】——不是「放大手机 UI」，是重新排布：
//   1. 侧栏常驻，不用点按钮打开（主人明确要求）
//   2. 聊天内容区限宽 900dp 居中 —— 否则 27 寸屏一行 200 字没法读
//   3. 消息气泡最大宽按内容区算，不按全屏算
//   4. 输入框跟随内容区宽度，不铺满整屏
//   5. 顶栏按钮密度降低（桌面有鼠标，不需要 48dp 触摸靶）
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import 'sidebar.dart';

/// 窗口尺寸档。
enum SizeClass {
  compact, // < 600
  medium, // 600–839
  expanded, // >= 840
}

SizeClass sizeClassOf(double width) {
  if (width < 600) return SizeClass.compact;
  if (width < 840) return SizeClass.medium;
  return SizeClass.expanded;
}

/// 聊天内容区最大宽度。桌面上一行字太多没法读，所以限宽居中。
const double kChatContentMaxWidth = 900;

/// 侧栏宽度。常驻模式固定 280。
const double kSidebarWidth = 280;

/// 响应式对话壳。
///
/// 用法：把原来的 ChatPage 整个塞进这里，其余参数原样透传。
class ResponsiveChatShell extends StatefulWidget {
  const ResponsiveChatShell({
    super.key,
    required this.chatPageBuilder,
    required this.sessions,
    required this.currentId,
    required this.onOpenSession,
    this.onNewChat,
    this.onDeleteSession,
    this.onOpenProfile,
    this.onOpenFiles,
    this.onOpenForum,
    this.onOpenMarket,
    this.onOpenSettings,
    this.userName,
    this.loggedIn = false,
  });

  /// 用 builder 而不是直接传 ChatPage，是为了让壳决定内容区多宽，
  /// 并且把「打开侧栏」这个动作交给壳来处理（手机开抽屉 / 桌面无操作）。
  ///
  /// [openSidebar] 在 compact 档会打开抽屉；在宽屏档是空实现，
  /// 因为侧栏本来就常驻，点顶栏按钮不应该有任何反应。
  final Widget Function(BuildContext context, VoidCallback openSidebar)
      chatPageBuilder;

  final List<SessionItem> sessions;
  final String currentId;
  final ValueChanged<SessionItem> onOpenSession;
  final VoidCallback? onNewChat;

  /// 删除会话（透传到底层 SessionSidebar 的长按菜单）。
  final ValueChanged<String>? onDeleteSession;
  final VoidCallback? onOpenProfile;
  final VoidCallback? onOpenFiles;
  final VoidCallback? onOpenForum;
  final VoidCallback? onOpenMarket;
  final VoidCallback? onOpenSettings;
  final String? userName;
  final bool loggedIn;

  @override
  State<ResponsiveChatShell> createState() => _ResponsiveChatShellState();
}

class _ResponsiveChatShellState extends State<ResponsiveChatShell> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// medium 档侧栏可折叠（用户手动收起，给聊天更多空间）。
  bool _mediumSidebarOpen = true;

  void _openDrawer() => _scaffoldKey.currentState?.openDrawer();

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final sc = sizeClassOf(width);

    switch (sc) {
      case SizeClass.compact:
        return _compact();
      case SizeClass.medium:
        return _medium(sc);
      case SizeClass.expanded:
        return _expanded();
    }
  }

  // ============================================================
  // 手机：抽屉式
  // ============================================================
  Widget _compact() {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AColors.paper,
      drawer: Drawer(
        width: 300,
        backgroundColor: AColors.surface,
        child: _sidebar(isPersistent: false),
      ),
      body: _content(openSidebar: _openDrawer),
    );
  }

  // ============================================================
  // 折叠屏 / 平板竖：窄侧栏可折叠
  // ============================================================
  Widget _medium(SizeClass sc) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AColors.paper,
      body: Row(
        children: [
          if (_mediumSidebarOpen) ...[
            SizedBox(
              width: 240,
              child: _sidebar(isPersistent: true),
            ),
            Container(width: 1, color: AColors.lineSoft),
          ],
          Expanded(
            child: Stack(
              children: [
                // 宽屏档侧栏常驻，顶栏的「开会话列表」按钮不做事。
                _content(openSidebar: () {}),
                // 折叠 / 展开侧栏的小按钮，贴在左上角
                Positioned(
                  left: 4,
                  top: 4,
                  child: IconButton(
                    onPressed: () => setState(
                      () => _mediumSidebarOpen = !_mediumSidebarOpen,
                    ),
                    icon: Icon(
                      _mediumSidebarOpen ? Icons.menu_open : Icons.menu,
                      size: 18,
                    ),
                    color: AColors.muted,
                    tooltip: _mediumSidebarOpen ? '收起会话列表' : '展开会话列表',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // 桌面横屏：侧栏常驻
  // ============================================================
  Widget _expanded() {
    return Scaffold(
      backgroundColor: AColors.paper,
      body: Row(
        children: [
          SizedBox(
            width: kSidebarWidth,
            child: _sidebar(isPersistent: true),
          ),
          // 侧栏与内容区之间的 1px 分隔线
          Container(width: 1, color: AColors.lineSoft),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: kChatContentMaxWidth,
                ),
                // 桌面侧栏已常驻，顶栏按钮不做事。
                child: _content(openSidebar: () {}),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // 公共
  // ============================================================
  Widget _sidebar({required bool isPersistent}) {
    return SessionSidebar(
      sessions: widget.sessions,
      currentId: widget.currentId,
      onOpen: widget.onOpenSession,
      onClose: isPersistent
          ? null
          : () => Navigator.of(context).maybePop(),
      onNewChat: widget.onNewChat,
      onDelete: widget.onDeleteSession,
      onOpenProfile: widget.onOpenProfile,
      onOpenFiles: widget.onOpenFiles,
      onOpenForum: widget.onOpenForum,
      onOpenMarket: widget.onOpenMarket,
      onOpenSettings: widget.onOpenSettings,
      userName: widget.userName,
      loggedIn: widget.loggedIn,
      isPersistent: isPersistent,
    );
  }

  /// 内容区。把开侧栏的动作交给调用方的 ChatPage。
  Widget _content({required VoidCallback openSidebar}) {
    return widget.chatPageBuilder(context, openSidebar);
  }
}