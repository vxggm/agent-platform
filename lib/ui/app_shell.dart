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
import 'package:flutter/services.dart';

import '../theme/theme_store.dart';
import 'chat/responsive_shell.dart';
import 'chat/sidebar.dart';
import 'chat/top_bar.dart';
import 'design/q_design.dart';
import 'pages/files_page.dart';
import 'pages/forum_page.dart';
import 'pages/home_page.dart';
import 'pages/market_page.dart';
import 'pages/profile_page.dart';
import 'pages/settings_page.dart';
import 'pages/download_env_page.dart';

/// 可到达的页面。
enum AppRoute {
  home('首页'),
  chat('对话'),
  terminal('终端'),
  files('文件'),
  forum('论坛'),
  market('市场'),
  marketHub('市场中心'),
  mcpMarket('MCP市场'),
  profile('个人'),
  settings('设置'),
  aiConfig('AI 渠道'),
  auth('登录'),
  createPost('发帖'),
  postDetail('帖子详情'),
  profileManage('方案管理'),
  mcpSettings('MCP 服务'),
  systemManage('系统管理'),
  characterCards('角色卡'),
  buildProfiles('编译方案'),
  myApps('我的应用'),
  memory('记忆'),
  wallet('钱包与卡密'),
  officialModels('官方模型'),
  downloadEnv('下载环境'),
  builtinService('内置服务'),
  deviceLink('设备互联'),
  dshDeploy('部署服务'),
  remoteWorkspace('远程工作区'),
  browser('浏览器'),
  sharedBrowser('AI 浏览中'),
  migration('数据迁移'),
  log('运行日志'),
  update('检查更新'),
  about('关于');

  const AppRoute(this.label);
  final String label;
}

/// 页面转场（设置页进出那种 Q 弹手感）。
///
/// 【为什么必须自己写】
///   AppShell 的 body 是 `child: page` 直接塞进去的：
///   换页只是 setState 换了一个 Widget，**没有任何动画层**。
///   所以前进/返回都是瞬间切换 —— 主人说的「返回非常生硬」。
///
///   QDur.page / QCurves.page 这两个常量早就定义好了，一直没人用。
///
/// 【为什么不用 AnimatedSwitcher】
///   AnimatedSwitcher 做不到「反向播放」：它只会对新 child 播入场动画，
///   旧 child 直接消失。而「返回」需要的是「上一页从左边滑回来」，
///   方向必须由栈深度决定。所以用自己的 AnimationController +
///   记录上一次的栈深度来判断方向。
class _PageTransition extends StatefulWidget {
  const _PageTransition({
    required this.route,
    required this.child,
    required this.depth,
  });

  /// 当前页面标识。变了就播一次转场。
  final AppRoute route;
  final Widget child;

  /// 当前导航栈深度。用来判断是前进还是返回。
  final int depth;

  @override
  State<_PageTransition> createState() => _PageTransitionState();
}

class _PageTransitionState extends State<_PageTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: QDur.page,
    value: 1,
  );
  late final Animation<double> _t =
      CurvedAnimation(parent: _c, curve: QCurves.page);

  /// 上一次的栈深度：变深 = 前进，变浅 = 返回。
  late int _lastDepth = widget.depth;

  /// 上一次的页面。
  late AppRoute _lastRoute = widget.route;

  /// 转场方向：true = 前进（从右滑入），false = 返回（从左滑回）。
  bool _forward = true;

  @override
  void didUpdateWidget(covariant _PageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);

    final routeChanged = widget.route != oldWidget.route;
    if (!routeChanged) {
      // 同一页内部 setState（如流式刷新）不播转场，否则会一直闪
      _lastDepth = widget.depth;
      return;
    }

    // 【方向判定为什么要看 _lastRoute 而不是只看深度】
    //   resetTo(chat) 会把栈从 [settings] 变成 [chat]：深度可能不变甚至变深，
    //   但语义上是「回根」，必须播返回方向（从左滑回）。
    //   所以除了深度，还要看目标是不是导航栈的根页面。
    const roots = {AppRoute.chat, AppRoute.home};
    if (roots.contains(widget.route) && !roots.contains(_lastRoute)) {
      _forward = false; // 回到根 = 返回方向
    } else if (widget.depth != _lastDepth) {
      _forward = widget.depth > _lastDepth;
    } else {
      _forward = true;
    }

    _lastDepth = widget.depth;
    _lastRoute = widget.route;
    _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _t,
      builder: (context, child) {
        final v = _t.value;
        // 前进：内容从右侧 8% 处滑入 + 轻微放大 + 淡入
        // 返回：从左侧滑回
        //
        // 【为什么位移只给 0.08 屏宽】
        //   整屏位移会让人觉得「翻页太重」；8% 的轻微推拉配合淡入，
        //   观感接近 iOS 的轻推，不喧宾夺主。
        final dx = (1 - v) * (_forward ? 0.08 : -0.08);
        return Opacity(
          opacity: v.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(dx * MediaQuery.of(context).size.width, 0),
            child: Transform.scale(
              scale: 0.985 + 0.015 * v,
              child: child,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.builder,
    this.userName = '创作者',
    this.loggedIn = false,
    this.avatarUrl = '',
    this.sessions = const [],
    this.currentSessionId = '',
    this.onOpenSession,
    this.onNewChat,
    this.onDeleteSession,
    this.onRenameSession,
  });

  /// 页面构建器：由 main 注入具体内容，壳只管布局与导航。
  final Widget Function(BuildContext context, AppRoute route, VoidCallback openSidebar)
      builder;

  final String userName;
  final bool loggedIn;

  /// 当前用户头像 URL（支持 gif/webp 动图）。
  final String avatarUrl;
  final List<SessionItem> sessions;
  final String currentSessionId;
  final ValueChanged<SessionItem>? onOpenSession;
  final VoidCallback? onNewChat;
  final ValueChanged<String>? onDeleteSession;

  /// 重命名会话（传 sessionId）。
  final ValueChanged<String>? onRenameSession;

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

  /// 上一次按返回键的时间。用于「再按一次退出」的二次确认。
  DateTime? _lastBackAt;

  /// 系统返回键处理。
  ///
  /// 【为什么必须有】
  ///   6.0.0 里 AppShell 只是个 Scaffold，没有 PopScope，
  ///   安卓返回键事件没人接，直接交给系统 → 退到桌面。
  ///   主人反馈「点一下系统返回键，apk 就直接跑路了」就是它。
  ///
  /// 【规则】
  ///   · 栈深 > 1：拦截，回上一页。
  ///   · 栈深 == 1：第一次拦下并提示「再按一次退出」，2 秒内再按才真的退出。
  void _handleSystemBack() {
    // 当前有 dialog / drawer 打开时，先让它们关
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      _scaffoldKey.currentState?.closeDrawer();
      return;
    }

    if (_navStack.length > 1) {
      _back();
      return;
    }

    final now = DateTime.now();
    if (_lastBackAt != null &&
        now.difference(_lastBackAt!) < const Duration(seconds: 2)) {
      // 真的退出
      SystemNavigator.pop();
      return;
    }
    _lastBackAt = now;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('再按一次返回键退出'),
        duration: Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _openSidebar() {
    if (sizeClassOf(MediaQuery.of(context).size.width) == SizeClass.compact) {
      _scaffoldKey.currentState?.openDrawer();
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    // 【桌面预览覆盖】手机上强制 expanded 布局（调试用，见 responsive_shell）
    final sc = kForceDesktopPreview
        ? SizeClass.expanded
        : sizeClassOf(width);

    final rawPage = widget.builder(context, _current, _openSidebar);

    // 把页面包进转场层：换页/返回都有 Q 弹推拉，不再瞬间切换。
    //
    // 【为什么要传 depth】
    //   转场方向由栈深度决定：depth 变大 = 前进（从右滑入），
    //   变小 = 返回（从左滑回）。只靠 route 变化无法区分方向。
    final page = _PageTransition(
      route: _current,
      depth: _navStack.length,
      child: rawPage,
    );

    // 【PopScope 的作用】
    //   canPop:false 表示「别让系统自己 pop」，所有返回键事件都走 onPopInvoked。
    //   注意：Flutter 3.27 用 onPopInvokedWithResult，旧名已废弃。
    Widget wrap(Widget child) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (didPop) return;
          _handleSystemBack();
        },
        child: child,
      );
    }

    if (sc == SizeClass.compact) {
      return wrap(Scaffold(
        key: _scaffoldKey,
        backgroundColor: AColors.paper,
        drawer: Drawer(
          width: 300,
          backgroundColor: AColors.surface,
          child: _sidebar(false),
        ),
        body: page,
      ));
    }

    // 宽屏：侧栏常驻
    final sidebarWidth = sc == SizeClass.medium ? 240.0 : kSidebarWidth;
    return wrap(Scaffold(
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
    ));
  }

  Widget _sidebar(bool persistent) {
    // 【跳转后自动关抽屉 —— 仅手机抽屉档生效】
    //   桌面/宽屏(persistent=true)侧栏是常驻布局的一部分，
    //   点会话/跳页面后绝不能收 —— 主人明确要求。
    //   只有 compact 档的 Drawer 才在动作落地后自动 closeDrawer()
    //   （走 Scaffold 抽屉动画，不是瞬间消失）。
    final isDrawer = !persistent;
    VoidCallback? withAutoClose(VoidCallback? action) {
      if (!isDrawer || action == null) return action;
      return () {
        action();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _scaffoldKey.currentState?.closeDrawer();
        });
      };
    }

    return SessionSidebar(
      sessions: widget.sessions,
      currentId: widget.currentSessionId,
      isPersistent: persistent,
      onDelete: widget.onDeleteSession,
      onRename: widget.onRenameSession,
      loggedIn: widget.loggedIn,
      userName: widget.userName,
      avatarUrl: widget.avatarUrl,
      onOpen: (s) {
        widget.onOpenSession?.call(s);
        // 同理：当前已经在 chat 页时 push 无效，直接 resetTo 保证一定能看到对话
        resetTo(AppRoute.chat);
        // 手机抽屉：切完会话自动收（桌面常驻栏不受影响）
        if (isDrawer) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _scaffoldKey.currentState?.closeDrawer();
          });
        }
      },
      onClose: persistent ? null : () => _scaffoldKey.currentState?.closeDrawer(),
      onNewChat: withAutoClose(() {
        widget.onNewChat?.call();
        // 【为什么用 resetTo 而不是 push】
        // push 会先把 chat 压到栈顶，但栈里可能已经有 chat（默认页就是 chat），
        // _push 里 `if (_current == r) return;` 会直接返回，看起来「没反应」。
        resetTo(AppRoute.chat);
      }),
      onOpenProfile: withAutoClose(() => _push(AppRoute.profile)),
      onOpenFiles: withAutoClose(() => _push(AppRoute.files)),
      onOpenForum: withAutoClose(() => _push(AppRoute.forum)),
      onOpenMarket: withAutoClose(() => _push(AppRoute.marketHub)),
      onOpenSettings: withAutoClose(() => _push(AppRoute.settings)),
    );
  }
}