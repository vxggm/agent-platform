// 应用外壳：统一管理页面切换、侧栏常驻、导航历史。
//
// 【为什么需要这一层】
//   前面每个页面都是「独立组件」，自己不关心从哪来、往哪去。
//   但侧栏要在所有页面都存在（桌面常驻），所以必须有一个外层壳统一放置。
//
// 【布局】
//   桌面（≥840）：
//     ┌──────┬────────────────────────┐
//     │ 侧栏  │  当前页面（Home/设置/…）  │
//     └──────┴────────────────────────┘
//   手机（<600）：
//     单页 + Drawer，顶栏按钮打开
//
// 【页面栈】
//   用一个简单的 List<AppRoute> 做前进/后退，不引第三方路由库。
//   理由：全项目只有 8 个页面，引 go_router 属于过度设计。
import 'package:flutter/material.dart';

import '../theme/theme_store.dart';
import 'chat/responsive_shell.dart';
import 'chat/sidebar.dart';
import 'chat/top_bar.dart';
import 'pages/files_page.dart';
import 'pages/forum_page.dart';
import 'pages/home_page.dart';
import 'pages/market_page.dart';
import 'pages/profile_page.dart';
import 'pages/settings_page.dart';

/// 可到达的页面。
enum AppRoute {
  home('首页'),
  chat('对话'),
  terminal('终端'),
  files('文件'),
  forum('论坛'),
  market('市场'),
  profile('个人'),
  settings('设置'),
  aiConfig('AI 渠道');

  const AppRoute(this.label);
  final String label;
}

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.builder,
    this.userName = '创作者',
    this.loggedIn = false,
    this.sessions = const [],
    this.currentSessionId = '',
    this.onOpenSession,
    this.onNewChat,
  });

  /// 页面构建器：由 main 注入具体内容，壳只管布局与导航。
  final Widget Function(BuildContext context, AppRoute route, VoidCallback openSidebar)
      builder;

  final String userName;
  final bool loggedIn;
  final List<SessionItem> sessions;
  final String currentSessionId;
  final ValueChanged<SessionItem>? onOpenSession;
  final VoidCallback? onNewChat;

  @override
  State<AppShell> createState() => AppShellState();
}

/// 公开的 State（供父层通过 GlobalKey 触发跳转）。
class AppShellState extends State<AppShell> {
  /// 【默认页 = 对话】
  /// 新版没有「首页」这个概念：打开就是一条空白新对话，跟一代的行为一致。
  /// 首页那套卡片是给 web/桌面用的可选入口，不进默认栈。
  final _navStack = <AppRoute>[AppRoute.chat];
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  AppRoute get _current => _navStack.last;

  /// 公开：跳转到指定页面。
  void push(AppRoute r) => _push(r);

  /// 公开：回到根页面（对话），清空中间栈。
  /// 侧栏点「新对话」时用这个，避免栈越堆越深。
  void resetTo(AppRoute r) {
    setState(() {
      _navStack
        ..clear()
        ..add(r);
    });
  }

  /// 公开：返回上一页。
  void pop() => _back();

  void _push(AppRoute r) {
    if (_current == r) return;
    setState(() => _navStack.add(r));
  }

  void _back() {
    if (_navStack.length <= 1) return;
    setState(() => _navStack.removeLast());
  }

  void _openSidebar() {
    if (sizeClassOf(MediaQuery.of(context).size.width) == SizeClass.compact) {
      _scaffoldKey.currentState?.openDrawer();
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final sc = sizeClassOf(width);

    final page = widget.builder(context, _current, _openSidebar);

    if (sc == SizeClass.compact) {
      return Scaffold(
        key: _scaffoldKey,
        backgroundColor: AColors.paper,
        drawer: Drawer(
          width: 300,
          backgroundColor: AColors.surface,
          child: _sidebar(false),
        ),
        body: page,
      );
    }

    // 宽屏：侧栏常驻
    final sidebarWidth = sc == SizeClass.medium ? 240.0 : kSidebarWidth;
    return Scaffold(
      backgroundColor: AColors.paper,
      body: Row(
        children: [
          SizedBox(width: sidebarWidth, child: _sidebar(true)),
          Container(width: 1, color: AColors.lineSoft),
          Expanded(
            child: Center(
              // 内容区宽屏下也不铺满：超过 1100 就居中留白
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1100),
                child: page,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sidebar(bool persistent) {
    return SessionSidebar(
      sessions: widget.sessions,
      currentId: widget.currentSessionId,
      isPersistent: persistent,
      loggedIn: widget.loggedIn,
      userName: widget.userName,
      onOpen: (s) {
        widget.onOpenSession?.call(s);
        // 同理：当前已经在 chat 页时 push 无效，直接 resetTo 保证一定能看到对话
        resetTo(AppRoute.chat);
      },
      onClose: persistent ? null : () => Navigator.of(context).maybePop(),
      onNewChat: () {
        widget.onNewChat?.call();
        // 【为什么用 resetTo 而不是 push】
        // push 会先把 chat 压到栈顶，但栈里可能已经有 chat（默认页就是 chat），
        // _push 里 `if (_current == r) return;` 会直接返回，看起来「没反应」。
        resetTo(AppRoute.chat);
      },
      onOpenProfile: () => _push(AppRoute.profile),
      onOpenFiles: () => _push(AppRoute.files),
      onOpenForum: () => _push(AppRoute.forum),
      onOpenMarket: () => _push(AppRoute.market),
      onOpenSettings: () => _push(AppRoute.settings),
    );
  }
}