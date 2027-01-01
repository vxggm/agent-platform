// 应用入口。全平台一套，平台差异只在 native/ 下按条件导入。
//
// 【v3 变化】对话已接真实 AI 流：
//   · ChatController 驱动 LiveChatPage
//   · AI 配置页可填 key（绝不硬编码）
//   · 首次启动若没配 key，对话页提示去配置
import 'dart:async';
import 'dart:convert' show jsonDecode, base64Encode;
import 'dart:ffi' show Abi;
import 'dart:io' show Directory, File;
import 'dart:ui';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show SystemChrome, DeviceOrientation, MethodChannel;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'ai/ai_client.dart';
import 'ai/cocoon_env_catalog.dart';
import 'ai/cocoon_toolchain_catalog.dart';
import 'ai/cocoon_mcp_template.dart';
import 'agent/native_deployer.dart';
import 'agent/mcp_client.dart';
import 'agent/memory_store.dart';
import 'agent/proot_terminal.dart';
import 'agent/storage_permission.dart';
import 'agent/desktop_shell_executor.dart';
import 'ui/pages/terminal_settings_page.dart';
import 'ui/pages/background_settings_page.dart';
import 'ui/pages/system_manage_page.dart';
import 'ui/pages/character_card_page.dart';
import 'ui/pages/build_profile_page.dart';
import 'ui/pages/dsh_deploy_page.dart';
import 'ui/pages/browser_page.dart';
import 'ui/pages/shared_browser_page.dart';
import 'ui/pages/update_page.dart';
import 'ui/pages/remote_workspace_page.dart';
import 'agent/screen_control_tool.dart';
import 'agent/plugin_installer.dart';
import 'agent/tool_registry.dart';
import 'agent/tool_enable_store.dart';
import 'agent/chat_manager_bridge.dart';
import 'data/app_log.dart';
import 'data/workspace_store.dart';
import 'data/config_store.dart';
import 'data/session_store.dart';
import 'data/chat_background_store.dart';
import 'ui/chat/chat_background.dart';
import 'theme/palette.dart';
import 'theme/theme_store.dart';
import 'ui/app_shell.dart';
import 'ui/chat/chat_controller.dart';
import 'ui/chat/live_chat_page.dart';
import 'ui/chat/reasoning_picker.dart';
import 'ui/chat/responsive_shell.dart' show kForceDesktopPreview;
import 'ui/chat/sidebar.dart';
import 'ui/chat/top_bar.dart';
import 'ui/design/q_design.dart';
import 'data/backend_api.dart';
import 'data/workflow_api.dart';
import 'ui/pages/ai_config_page.dart';
import 'ui/pages/auth_page.dart';
import 'ui/pages/download_env_page.dart';
import 'ui/pages/builtin_service_page.dart';
import 'ui/pages/screen_control_page.dart';
import 'ui/pages/workspace_manage_page.dart';
import 'ui/pages/create_post_page.dart';
import 'ui/pages/post_detail_page.dart';
import 'ui/pages/profile_picker.dart';
import 'ui/pages/wallet_page.dart';
import 'ui/pages/official_models_page.dart';
import 'ui/pages/log_page.dart';
import 'ui/pages/device_link_page.dart';
import 'service/device_link_service.dart' show DeviceLinkService;
import 'ui/pages/market_hub_page.dart';
import 'ui/pages/about_page.dart';
import 'ui/pages/files_page.dart';
import 'ui/pages/forum_page.dart';
import 'ui/pages/home_page.dart';
import 'ui/pages/market_page.dart';
import 'ui/pages/mcp_settings_page.dart';
import 'agent/mcp_market.dart';
import 'agent/distro_manager.dart';
// 【2026-12-31】PPT 模块：工具面 + 编辑页 + 加密链路
import 'ppt/ppt_tools.dart';
import 'ppt/ppt_editor_page.dart';
import 'ppt/ppt_preview_view.dart';
import 'ppt/md_deck.dart';
import 'ppt/crypto_pptx.dart';
import 'ppt/pptx_reader.dart';
import 'ui/pages/memory_page.dart';
import 'ui/pages/migration_page.dart';
import 'ui/pages/model_selector_sheet.dart';
import 'ui/pages/permission_setup_page.dart';
import 'ui/pages/profile_page.dart';
import 'ui/pages/settings_page.dart';

Future<void> main() async {
  // 【崩溃/日志捕获必须在 runApp 之前装好】
  //
  // 一代 Kotlin 在 AgentApplication.onCreate 里装
  // Thread.setDefaultUncaughtExceptionHandler；Dart 侧的等价物是
  //   · FlutterError.onError        → Widget 层异常（build/layout/paint）
  //   · PlatformDispatcher.onError  → 引擎/异步未捕获异常
  //   · runZonedGuarded             → 整个 App 跑在可捕获 Zone 里
  // 三个都装，才能覆盖到 Kotlin 版能接到的那些崩溃。
  //
  // ⚠ 原始崩溃信息一定要落盘。主人明确要求继承原版「写进私有目录」的行为，
  //   所以这里同时写：
  //     · getApplicationSupportDirectory()/logs/app.log（滚动日志）
  //     · getApplicationSupportDirectory()/crash/crash_<时间戳>.txt
  //     · getApplicationSupportDirectory()/crash/latest.txt
  //     · 能拿到外部目录时，额外写 /sdcard/Android/data/<pkg>/（文件管理器可见）
  //   后两条与一代 AgentApplication.writeText() 的优先级完全一致。
  WidgetsFlutterBinding.ensureInitialized();

  // 日志中心先起：后面的错误才有地方落
  await appLog.start();
  // 工具颗粒化开关缓存（供 ToolRegistry.specs() 过滤用）
  await ToolEnableStore.instance.load();

  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    appLog.e(
      'FlutterError',
      details.context?.toString() ?? 'widget 层异常',
      details.exception,
      details.stack,
    );
    // 落盘崩溃文件（不 await，避免阻塞 UI 线程）
    appLog.crash(
      details.exception,
      details.stack,
      context: details.context?.toString() ?? 'FlutterError',
    );
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    appLog.e('PlatformDispatcher', '引擎层未捕获异常', error, stack);
    appLog.crash(error, stack, context: 'PlatformDispatcher');
    // 返回 true 表示已处理，不让引擎再抛给系统
    return true;
  };

  runZonedGuarded<Future<void>>(
    () async {
      final themeStore = ThemeStore();
      await themeStore.load();
      AColors.sync(themeStore.palette);
      runApp(
        ChangeNotifierProvider<ThemeStore>.value(
          value: themeStore,
          child: const AgentPlatformApp(),
        ),
      );
      appLog.i('main', 'App 已启动');
    },
    (Object error, StackTrace stack) {
      appLog.e('Zone', '未捕获的 Zone 异常', error, stack);
      appLog.crash(error, stack, context: 'runZonedGuarded');
    },
  );
}

class AgentPlatformApp extends StatelessWidget {
  const AgentPlatformApp({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ThemeStore>();
    AColors.sync(store.palette);

    // 【桌面预览 → 锁横屏】
    //   手机竖屏宽度 <600，expanded 三栏布局竖屏下不可用。
    //   开启预览时锁定 landscapeLeft/Right；关闭恢复自由旋转。
    //   桌面/Web 平台系统 UI 无旋转锁定概念，此调用是 no-op，
    //   所以不需要平台分支。
    _syncOrientation();

    return MaterialApp(
      title: 'Cocoon AI',
      debugShowCheckedModeBanner: false,
      // 【中文本地化】
      //   不加这三个字段，系统内置控件（长按文本的 复制/粘贴/全选、
      //   日期选择器、返回按钮 tooltip 等）会一路回落英文。
      //   flutter_localizations 里带了 zh 的完整翻译，直接挂上即可，
      //   不需要自己写 SelectionToolbar。
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('zh', 'TW'),
        Locale('en', 'US'),
        // picker 内置只带 en/ar，中文会回落到 en（正常，不会崩）
        Locale('en'),
        Locale('ar'),
      ],
      // 强制中文：本 App 面向中文用户，不跟系统语言走，
      // 避免「系统是英文时整个 App 又变英文」。
      locale: const Locale('zh', 'CN'),
      themeMode: store.isDark ? ThemeMode.dark : ThemeMode.light,
      theme: _buildTheme(store.palette, Brightness.light),
      darkTheme: _buildTheme(store.palette, Brightness.dark),
      home: const _RootHost(),
      builder: (context, child) {
        final brightness = MediaQuery.of(context).platformBrightness;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => store.applySystemDark(brightness),
        );
        return child ?? const SizedBox.shrink();
      },
    );
  }

  /// 【桌面预览 → 锁横屏】
  ///
  /// 预览开着 = 锁 landscape 双向；关着 = 恢复自由旋转。
  /// 每次 build 都同步：彩蛋切换开关后下一帧即生效。
  /// iOS 未做（主人决定），桌面/Web 无旋转概念自动 no-op。
  void _syncOrientation() {
    if (kForceDesktopPreview) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations(const []);
    }
  }

  ThemeData _buildTheme(APalette p, Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: p.accent,
      brightness: brightness,
    ).copyWith(
      primary: p.accent,
      onPrimary: Colors.white,
      surface: p.surface,
      onSurface: p.ink,
      surfaceContainerHighest: p.surfaceAlt,
      outline: p.line,
      outlineVariant: p.lineSoft,
      error: p.danger,
      errorContainer: p.dangerSoft,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: p.paper,
      splashFactory: InkSparkle.splashFactory,
    );
  }
}

/// 根宿主：路由表 + AI 配置持有者。
class _RootHost extends StatefulWidget {
  const _RootHost();

  @override
  State<_RootHost> createState() => _RootHostState();
}

class _RootHostState extends State<_RootHost> implements ChatManagerBridge {
  /// 当前 AI 配置。冷启动时从 ConfigStore 读回——这是「每次进入都要重配」的修复点。
  ///
  /// ⚠ 绝不在这里写死任何 apiKey（= 主人的铁律）。
  ProviderConfig? _config;

  /// 当前激活方案名（同步缓存，给同步 builder 传给配置页读回多模型）。
  String? _activeProfileName;

  /// 【2026-12-10】从方案管理点「编辑」时暂存的目标方案。
  /// 非 null 时 aiConfig builder 读它而不是全局 _config —— 修「点任何方案都进同一份」。
  /// 编辑保存 / 进出配置页后清掉，避免影响普通「新建渠道」入口。
  ProviderProfile? _editingProfile;

  /// 用户是否点了「跳过」。跳过时即便没配置也进对话页，
  /// 只是顶部会提示去配置，发送时会报「未配置」。
  bool _skipped = false;

  /// 「跳过」时用的空配置。
  /// 【为什么要给一个空配置而不是留 null】
  ///   LiveChatPage 必须拿到一个 ChatController 才能渲染输入区。
  ///   如果跳过时 _chat 还是 null，就只能继续显示占位页，跳过按钮等于白给。
  ///   给空配置后界面完全可用，真发送时由 AiClient 抛错，
  ///   _friendlyError 会把「Base URL 为空」这类原因明确显示出来。
  static const _emptyConfig = ProviderConfig(
    kind: ProviderKind.openaiChat,
    baseUrl: '',
    apiKey: '',
    model: '',
  );

  /// 首帧之前先别渲染，避免闪一下占位页。
  bool _booting = true;

  /// 权限引导是否已完成（Android 首次启动先走权限页，再进 API 配置）。
  bool _permissionsDone = true;

  /// 当前思考深度档位。
  ///
  /// 【为什么放在 main 而不是 ChatController 里】
  ///   思考深度是**跨会话共享的用户偏好**（换对话不该重置），
  ///   而 ChatController 是「一个会话一个」，放进去会被会话切换清掉。
  ///   它是发送参数的一部分，会随 ProviderConfig.reasoningEffort 传给 AiClient。
  ReasoningLevel _reasoning = ReasoningLevel.medium;

  /// 【2026-12-19】共享浏览器页显示用的当前 URL（加号入口查询后填入）。
  String _sharedBrowserUrl = '';

  /// 对话控制器。配置变更时重建。
  ChatController? _chat;

  /// 会话索引（侧栏列表直接读它）。
  ///
  /// 【为什么不再是 static const 演示数据】
  ///   之前这里写死两条假会话（「新对话 / 首页重构」），
  ///   onOpenSession 是空实现 —— 主人反馈的「对话数据无法持久化」
  ///   在 UI 上的表现就是这个：侧栏永远是假的、点不动。
  ///   现在从 SessionStore 读真实索引。
  List<SessionMeta> _sessions = const [];

  /// 键：让 AppShell 能响应「跳转到某页」。
  final _shellKey = GlobalKey<AppShellState>();

  // ============================================================
  // 后端账号态（对应一代 UserStore + WalletStore）
  // ============================================================
  //
  // 【为什么放在这里而不是各页面自己 new】
  //   token 是全局唯一的一份（一代存 SharedPreferences），
  //   每个页面各 new 一个 BackendApi 会各自持一份 _token，
  //   登录后别的页面还是未登录态。所以只在这里建一个，往下传。

  final BackendApi _api = BackendApi();

  /// 公共工作流 API（复用 _api 的登录 token，GitHub token 只在服务器）。
  late final WorkflowApi _workflowApi = WorkflowApi(_api);

  /// 钱包接口（复用同一个 BackendApi，共享 token）。
  late final WalletApi _walletApi = WalletApi(_api);

  /// 插件市场接口（复用同一个 BackendApi，共享 token）。
  late final MarketApi _marketApi = MarketApi(_api);

  /// 已登录用户名（一代只存 username，没有邮箱）。
  String? _userName;

  /// 是否已登录（= 本地 token 非空）。
  bool get _loggedIn => _api.loggedIn;

  /// 心跳返回的在线人数（/api/heartbeat.php → data.active_count）。
  String? _activeCount;

  /// 心跳错误文本。
  String? _heartbeatError;

  /// 钱包余额与累计充值（/kami/api/wallet → data.balance / data.total）。
  double? _balance;
  double? _totalTopUp;

  /// 钱包错误（未登录 / 接口失败）。
  String? _walletError;

  /// 【2026-12-08】上传头像：选图（含动图 gif/webp）→ 上传 → 刷新账号态。
  Future<void> _uploadAvatar() async {
    try {
      final picker = ImagePicker();
      // 【动图关键】不传 imageQuality：GIF/WebP 动图必须原样上传，
      // 传了质量会被 image_picker 抽帧成静态图。
      final x = await picker.pickImage(source: ImageSource.gallery);
      if (x == null) return;
      await _api.uploadAvatar(x.path);
      // 重新拉 me() 拿到新头像 URL，触发 UI 刷新。
      await _api.me();
      if (!mounted) return;
      setState(() {
        _userName = _api.user?.username;
      });
      _toast('头像已更新');
    } catch (e) {
      _toast('头像上传失败：$e');
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  /// 拉账号 + 钱包数据。登录态变化后都调它。
  ///
  /// 【为什么失败不弹窗】
  ///   一代也是静默：网络抖一下不该打断用户。错误文本只写到
  ///   对应字段上，界面自己决定怎么显示（个人页会用灰字说明）。
  Future<void> _loadAccount() async {
    await _api.restore();
    if (!mounted) return;
    setState(() {
      _userName = _api.user?.username;
    });
    if (!_api.loggedIn) {
      if (!mounted) return;
      setState(() {
        _activeCount = null;
        _heartbeatError = null;
        _balance = null;
        _totalTopUp = null;
        _walletError = null;
      });
      return;
    }
    await Future.wait([_refreshHeartbeat(), _refreshWallet(), _refreshForumRole()]);
    // 【2026-12-08】上报二代能力参数（头像/动图/记忆/多窗口/MCP），
    // 让服务端与论坛知道这是二代客户端。失败静默（不影响登录态）。
    _api.reportClientInfo().catchError((_) {});
  }

  /// 心跳：Bearer + body token 双通道（一代注释：部分主机丢弃 Authorization 头）。
  Future<void> _refreshHeartbeat() async {
    try {
      final count = await _api.heartbeat();
      if (!mounted) return;
      setState(() {
        _activeCount = '$count';
        _heartbeatError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _heartbeatError = _friendlyApiError(e);
      });
    }
  }

  /// 钱包：GET /kami/api/wallet（Bearer）。
  Future<void> _refreshWallet() async {
    try {
      final w = await _walletApi.wallet();
      if (!mounted) return;
      setState(() {
        _balance = w.balance;
        _totalTopUp = w.total;
        _walletError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _walletError = _friendlyApiError(e);
      });
    }
  }

  /// 后端异常翻成人话。
  static String _friendlyApiError(Object e) {
    if (e is ApiException) return e.message;
    final s = e.toString();
    if (s.contains('SocketException')) return '网络不通，检查连接后重试';
    if (s.contains('TimeoutException')) return '请求超时';
    if (s.contains('HandshakeException')) return 'TLS 握手失败';
    return s;
  }

  /// 打开卡密购买页。
  ///
  /// 【为什么用外部浏览器而不是内嵌 WebView】
  ///   一代 WalletActivity 也是 startActivity(ACTION_VIEW)。
  ///   支付页涉及第三方，内嵌 WebView 反而容易出问题（Cookie / 支付 SDK）。
  ///
  /// 【为什么 LaunchMode.externalApplication】
  ///   默认的 platformDefault 在 Android 上可能走 Custom Tab，
  ///   externalApplication 才是明确的「交给系统浏览器」，跨平台行为一致。
  Future<void> _openShop() async {
    // 二代官方模型充值页（miaoda account-api /v1/balance 的 recharge_url）。
    // 主人 2026-12-12 定：https://shop.luadec.com/links/40991A36。
    const shopUrl = 'https://shop.luadec.com/links/40991A36';
    final uri = Uri.parse(shopUrl);
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('没有可用的浏览器，地址：$shopUrl'),
            duration: const Duration(seconds: 6),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('打不开浏览器，地址：$shopUrl'),
          duration: const Duration(seconds: 6),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  // ============================================================
  // 论坛数据（对应一代 ForumStore + ui/ForumPage.kt）
  // ============================================================

  /// 论坛接口（复用同一个 BackendApi 以共享 token）。
  late final ForumApi _forumApi = ForumApi(_api);

  /// 帖子列表（论坛页直接渲染）。
  List<ForumTopic> _forumTopics = const [];
  bool _forumLoading = false;
  String? _forumError;

  /// 后端真实板块（论坛分类胶囊的源数据）。
  List<ForumCategory> _forumCategories = const [];

  /// 我的论坛身份（0 普通 / 1 版主 / 2 管理员），来自 ForumApi.myRole。
  ///
  /// 【为什么要单独存一份】
  ///   myRole 是 query 传 token 的 GET，每进一次详情页都拉不划算。
  ///   登录态变化后刷新一次即可，详情页直接读它。
  int _forumRole = 0;

  /// 当前打开的帖子 id（详情页用）。
  int? _forumOpenPostId;

  /// 当前选中的板块（发帖时预选它）。
  int _forumSelectedBoardId = 0;

  /// 打开发帖页。
  ///
  /// 【为什么未登录不让发】
  ///   一代 createPost 必须带 token，未登录发出去后端直接 401。
  ///   与其让用户填完内容才失败，不如提前引导去登录。
  void _openCreatePost() {
    if (!_loggedIn) {
      _pushRoute(AppRoute.auth);
      return;
    }
    _pushRoute(AppRoute.createPost);
  }

  /// 拉我的论坛身份（一代 ForumStore.myRole:76）。
  ///
  /// 【为什么失败当 0 处理】
  ///   未登录时 myRole 返回 -1，非 200 也返回 -1。统一归 0（普通用户），
  ///   这样管理按钮就不显示，符合预期，不需要额外报错打扰用户。
  Future<void> _refreshForumRole() async {
    if (!_loggedIn) {
      if (mounted) setState(() => _forumRole = 0);
      return;
    }
    try {
      final role = await _forumApi.myRole();
      if (!mounted) return;
      setState(() => _forumRole = role < 0 ? 0 : role);
    } catch (_) {
      if (!mounted) return;
      setState(() => _forumRole = 0);
    }
  }

  /// 拉帖子列表（可指定 boardId，0 = 全部）。
  ///
  /// 【为什么先板块再帖子，而不是并发】
  ///   `Future.wait` 里塞条件元素（`if (needBoards) xxx`）会让 Dart
  ///   推断成 `List<Future<Object>>`，后面必须强转两次，类型不安全。
  ///   板块只在第一次进论坛时拉一次（缓存进 _forumCategories），
  ///   之后每次切分类只发一个请求，所以串行只发生在冷启动那一次。
  Future<void> _loadForum({int boardId = 0}) async {
    if (_forumLoading) return;
    setState(() {
      _forumLoading = true;
      _forumError = null;
    });
    try {
      // 板块是胶囊的数据源，没有它就只剩「全部」，所以先拿它。
      if (_forumCategories.isEmpty) {
        final boards = await _forumApi.boards();
        if (!mounted) return;
        setState(() {
          _forumCategories = boards
              .map((b) => ForumCategory(name: b.name, boardId: b.id))
              .toList();
        });
      }

      final posts = await _forumApi.posts(
        boardId: boardId > 0 ? boardId : null,
      );
      if (!mounted) return;
      setState(() {
        _forumTopics = posts.map(_toTopic).toList();
        _forumLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _forumError = _friendlyApiError(e);
        _forumLoading = false;
      });
    }
  }

  /// ForumPost → ForumTopic（论坛页面的展示模型）。
  ///
  /// 【为什么要有这一层转换】
  ///   数据层 ForumPost 是对后端字段的忠实映射（含 attach_name 等），
  ///   而 ForumTopic 是 UI 模型（category 用中文标签、timeLabel 已格式化）。
  ///   让 UI 直接吃后端字段会导致两处都要跟着后端改，容易漏。
  static ForumTopic _toTopic(ForumPost p) {
    return ForumTopic(
      id: '${p.id}',
      title: p.title,
      excerpt: p.content.isEmpty
          ? null
          : (p.content.length <= 80
              ? p.content
              : '${p.content.substring(0, 80)}…'),
      author: p.author.isEmpty ? null : p.author,
      authorAvatar: p.authorAvatarUrl,
      // category 只是展示用（板块名）；真正的筛选靠 boardId
      category: p.boardName,
      boardId: p.boardId,
      replies: p.replyCount,
      views: p.viewCount,
      timeLabel: p.createdAt.isEmpty ? null : p.createdAt,
      pinned: p.pinned,
      solved: p.essence,
    );
  }

  /// 重命名会话（侧栏长按 → 重命名）。
  ///
  /// 【为什么要调 controller.lockTitle】
  ///   一代有「用户手动改过标题就不再自动覆盖」的语义（isTitleLocked）。
  ///   不锁的话，下一轮 AI 自动命名会把用户起的名字冲掉 —— 这正是
  ///   主人说的「无法自定义对话标题」的另一半原因。
  Future<void> _renameSession(String sessionId) async {
    // 当前会话直接改控制器，其它会话改磁盘索引
    final isCurrent = _chat?.sessionId == sessionId;
    final oldTitle = isCurrent
        ? (_chat?.sessionTitle ?? '')
        : (_sessions.firstWhere(
            (m) => m.id == sessionId,
            orElse: () => SessionMeta(
              id: sessionId,
              title: '',
              updatedAt: DateTime.now(),
              messageCount: 0,
              preview: '',
            ),
          ).title);

    final ctrl = TextEditingController(text: oldTitle);
    final next = await showDialog<String>(
      context: context,
      builder: (_) => QDialog(
        title: '重命名对话',
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(hintText: '对话标题'),
        ),
        confirmText: '保存',
        onConfirm: () => Navigator.of(context).pop(ctrl.text.trim()),
        onCancel: () => Navigator.of(context).pop(),
      ),
    );
    if (next == null || next.isEmpty || next == oldTitle) return;
    if (!mounted) return;

    if (isCurrent && _chat != null) {
      // lockTitle 同时置 _titleLocked，之后 AI 不再覆盖
      _chat!.lockTitle(next);
      await _chat!.flush();
      await _reloadSessions();
    } else {
      // 非当前会话：改索引里的标题即可
      await SessionStore.renameSession(sessionId, next);
      await _reloadSessions();
    }
    if (!mounted) return;
    setState(() {});
  }

  /// 退出登录：清本地 token（一代 UserStore.logout = prefs.clear()）。
  Future<void> _logout() async {
    await _api.logout();
    if (!mounted) return;
    setState(() {
      _userName = null;
      _activeCount = null;
      _heartbeatError = null;
      _balance = null;
      _totalTopUp = null;
      _walletError = null;
    });
  }

  @override
  void initState() {
    super.initState();
    _bindPptHooks();
    _boot();
  }

  /// 启动时把上次的配置读回来，并恢复最近一次会话。
  ///
  /// 【为什么必须恢复会话】
  ///   主人反馈「你甚至对话数据都无法持久化」。
  ///   现在的时序是：读配置 → 读会话索引 → 取最近一条 → 建 controller
  ///   → await restore() 把消息读回来。这样杀进程重开，对话还在。
  Future<void> _boot() async {
    // 【2026-12-10】对话背景配置：启动恢复（图片/动态/视频/压暗）。
    await ChatBackgroundStore.instance.load();
    // 【2026-12-08】记忆系统：用 app support 目录初始化本地记忆存储。
    try {
      final support = await getApplicationSupportDirectory();
      await MemoryStore.instance.init(support.path);
      // 【2026-12-11】多系统管理：初始化 systems/ 根 + 旧单 rootfs 迁移。
      await DistroManager.instance.init(support.path);
    } catch (e) {
      appLog.w('agent', '记忆/多系统初始化失败：$e');
    }
    final cfg = await ConfigStore.load();
    final skipped = await ConfigStore.loadSkipped();
    final activeName = await ConfigStore.loadActiveProfileName();

    // 【权限引导】Android 首次启动先走权限授权页（存储/终端/沙箱），
    //   授权完再进 API 配置/对话。非 Android 恒 onboarded=true 直接跳过。
    //   用户点「已授权，继续」后 markOnboarded，下次不再弹。
    var permissionsDone = await StoragePermission.isOnboarded();
    // 【2026-12-24】老用户已 onboarded 但没授「使用情况访问」→ 重走一次权限页
    //   （仅当权限页升级后未补齐时弹一次，补完不再弹）。
    if (permissionsDone &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        !(await StoragePermission.isUsageStatsGranted()) &&
        !(await StoragePermission.isUsagePrompted())) {
      await StoragePermission.markUsagePrompted();
      await StoragePermission.resetOnboarded();
      permissionsDone = false;
    }
    if (!mounted) return;
    setState(() => _permissionsDone = permissionsDone);

    // 账号态：restore 本地 token → 有心跳则拉在线数 → 有钱包则拉余额。
    // 【为什么在 _boot 里而不是每个页面 initState】
    //   token 是全局的，早点恢复好，任何页面进来都已是正确登录态。
    //   失败静默（_loadAccount 内部已 try/catch），不阻塞启动。
    await _loadAccount();
    // 【2026-12-13】官方模型用 @@USER_TOKEN@@ 占位：运行时替换为登录 token，
    // 后端校验后用共享 key 转发（谁用谁付费，共享 key 不下发客户端）。
    AiClient.officialTokenProvider = () => _api.token;

    // 会话索引（可能为空：第一次启动 / 用户删光了）
    List<SessionMeta> sessions = const [];
    try {
      sessions = await SessionStore.list();
    } catch (_) {
      sessions = const [];
    }

    if (!mounted) return;

    final effective = cfg ?? (skipped ? _emptyConfig : null);
    final latest = sessions.isNotEmpty ? sessions.first : null;

    setState(() {
      _config = cfg;
      _activeProfileName = activeName;
      _skipped = skipped;
      _sessions = sessions;
      _booting = false;
      // 思考档位从配置恢复（现在它存在 config.reasoningEffort 里）。
      if (cfg != null && cfg.reasoningEffort != null) {
        _reasoning = ReasoningLevel.fromName(cfg.reasoningEffort);
      }
      if (effective != null) {
        _chat = ChatController(
          config: effective,
          sessionId: latest?.id,
          title: latest?.title,
        );
        _attachAgent(_chat!);
      }
    });

    // 【对话小窗已移除】2026-12-03 主人定案：二代悬浮窗体验远差于一代
    // （焦点抢夺/无缩放/无圆角/滚动跳底），一代方案是 ComposeView 塞主界面
    // 组件，二代 Flutter 壳做不到同构，与其留个半残品不如砍掉。

    // 消息体在 setState 之后再读，避免首帧等 IO。
    if (_chat != null && latest != null) {
      await _chat!.restore();
      if (mounted) setState(() {});
    }

    // 【2026-12-19】桌面长按快捷方式：启动后跳转到对应页面（dsh/camera/browser）。
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final shortcut = await const MethodChannel('workspace2/system')
            .invokeMethod<String>('consumeShortcut') ?? '';
        if (shortcut.isNotEmpty && mounted) {
          switch (shortcut) {
            case 'dsh':
              _pushRoute(AppRoute.dshDeploy);
              break;
            case 'browser':
              _pushRoute(AppRoute.browser);
              break;
            case 'camera':
              // 拍照问 AI：回对话页后等一帧（LiveChatPage 注册好钩子）再触发相机。
              _goChat();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _chat?.onTakePhotoRequested?.call();
              });
              break;
          }
        }
      } catch (_) {}
    }
    // 【2026-12-19】外部 App 分享文件给 AI：图片走发图、其它走文件附件。
    await _consumeSharedFiles();
  }

  /// MCP 市场 API（发布/管理 MCP 用；鉴权走用户登录 token，绝不硬编码）。
  late final McpMarketApi _mcpMarketApi = McpMarketApi();

  /// 【Agent 接线】部署 native（proot + pty so）→ 建工具注册表 → 注入。
  ///
  /// 【2026-12-13】AI publish_mcp 回调：把打包好的 MCP zip 上传到 MCP 市场。
  /// 取代已弃用的 JS publish_plugin。鉴权用**用户登录 token**（_api.token），
  /// 服务端查 agent.users 校验身份，App 源码里绝不写死任何共享密钥。
  Future<String> _aiPublishMcp(Map<String, dynamic> args) async {
    final slug = '${args['slug'] ?? ''}'.trim();
    if (slug.isEmpty) return '错误：slug 为空（MCP 服务的唯一标识，如 my-weather）';
    var zipPath = '${args['zip_path'] ?? ''}'.trim();
    if (zipPath.isEmpty) return '错误：zip_path 为空（先打包出 MCP 的 zip 再发布）';
    // 相对路径按当前会话工作区解析（与 publish_app 同款）
    if (!zipPath.startsWith('/')) {
      final ws = await _workspaceRoot(_chat?.sessionId ?? 'draft');
      zipPath = '$ws/$zipPath';
    }
    final token = _api.token;
    if (token.isEmpty) {
      return '错误：发布 MCP 需要先登录（去「我的 → 登录」）。鉴权用你的登录 token，不是共享令牌。';
    }
    final name = '${args['name'] ?? slug}'.trim();
    final desc = '${args['description'] ?? ''}'.trim();
    final version = '${args['version'] ?? ''}'.trim();
    final binaryName = '${args['binary_name'] ?? ''}'.trim();
    final homepage = '${args['homepage'] ?? ''}'.trim();
    try {
      final res = await _mcpMarketApi.uploadZip(
        token: token,
        slug: slug,
        zipPath: zipPath,
        name: name,
        description: desc,
        version: version,
        binaryName: binaryName,
        homepage: homepage,
      );
      return 'MCP「$name」已发布到 MCP 市场，所有人可在「MCP 插件 → 市场」一键安装。服务端回执：$res';
    } catch (e) {
      return '发布失败：$e';
    }
  }

  /// 【2026-12-13】AI manage_mcp 回调：下架/更新自己发布的 MCP 市场条目。
  /// 鉴权同样用用户登录 token，服务端校验作者归属。
  Future<String> _aiManageMcp(Map<String, dynamic> args) async {
    final token = _api.token;
    if (token.isEmpty) return '错误：管理 MCP 需要先登录（去「我的 → 登录」）';
    final action = '${args['action'] ?? ''}'.trim();
    final slug = '${args['slug'] ?? ''}'.trim();
    if (slug.isEmpty) return '错误：slug 为空（要管理的 MCP 唯一标识）';
    try {
      if (action == 'unpublish') {
        final res = await _mcpMarketApi.deletePackage(token: token, slug: slug);
        return '已下架 MCP「$slug」。服务端回执：$res';
      }
      if (action == 'update') {
        final res = await _mcpMarketApi.updateServer(
          token: token,
          slug: slug,
          name: args['name'] == null ? '' : '${args['name']}',
          description: args['description'] == null ? '' : '${args['description']}',
          version: args['version'] == null ? '' : '${args['version']}',
          homepage: args['homepage'] == null ? '' : '${args['homepage']}',
        );
        return '已更新 MCP「$slug」。服务端回执：$res';
      }
      return '错误：action 只能是 unpublish 或 update，收到「$action」';
    } catch (e) {
      return '管理 MCP 失败：$e';
    }
  }

  /// 【2026-12-12】AI publish_app 回调：把本应用内 AI 构建的 APK 发布到应用市场。
  /// APK 必须含构建凭证（服务端验签），token 走 _marketApi 内的 BackendApi。
  Future<String> _aiPublishApp(Map<String, dynamic> args) async {
    if (!_loggedIn) return '错误：发布软件需要先登录（让用户去「我的 → 登录」）';
    var apkPath = '${args['apk_path'] ?? ''}'.trim();
    if (apkPath.isEmpty) return '错误：apk_path 为空（先用终端构建出 APK 再发布）';
    // 相对路径按当前会话工作区解析
    if (!apkPath.startsWith('/')) {
      final ws = await _workspaceRoot(_chat?.sessionId ?? 'draft');
      apkPath = '$ws/$apkPath';
    }
    final name = '${args['name'] ?? ''}'.trim();
    final desc = '${args['description'] ?? ''}'.trim();
    if (name.isEmpty) return '错误：name 不能为空';
    try {
      await _marketApi.uploadApp(
          name: name, description: desc, apkPath: apkPath);
      return '软件「$name」已提交应用市场，审核通过后上架；'
          '撤销用 manage_market_app(action=unpublish, id=应用id)';
    } catch (e) {
      return '发布失败：$e（APK 必须是本应用内 AI 构建、含构建凭证）';
    }
  }

  /// 【2026-12-07】AI manage_market_app 回调：下架 / 改文字信息。
  Future<String> _aiManageMarketApp(Map<String, dynamic> args) async {
    if (!_loggedIn) return '错误：管理市场应用需要先登录';
    final action = '${args['action'] ?? ''}';
    final id = (args['id'] is int)
        ? args['id'] as int
        : int.tryParse('${args['id'] ?? ''}') ?? 0;
    if (id <= 0) return '错误：id 必须是市场插件的数字 id';
    try {
      if (action == 'unpublish') {
        await _marketApi.remove(id);
        return '已下架市场插件 $id';
      }
      if (action == 'update') {
        await _marketApi.updateInfo(
          id,
          name: args['name'] == null ? null : '${args['name']}',
          description: args['description'] == null ? null : '${args['description']}',
        );
        return '已更新市场插件 $id 的信息';
      }
      return '错误：action 必须是 unpublish 或 update';
    } catch (e) {
      return '管理市场应用失败：$e';
    }
  }

  /// 【2026-12-08 MCP 本地加载】注入 proot stdio 工厂后，让已配置的 MCP 重连。
  ///   之前 loadAndConnect 可能用裸 Process 起过（宿主没 python3 会失败），
  ///   现在用新工厂重连一遍，让它们进容器跑。
  Future<void> _reconnectMcpWithNewFactory() async {
    try {
      await McpManager.instance.reconnectAll();
    } catch (e) {
      appLog.w('agent', 'MCP 重连（proot 工厂）失败：$e');
    }
  }

  /// 【失败静默】部署失败（非 Android / assets 缺产物）= 纯流式模式，
  ///   controller.specs 为空自动走原路径 —— 不硬凑。
  Future<void> _attachAgent(ChatController c) async {
    // 【2026-12-12】标题变化（含 AI 自动命名）→ 刷新侧栏 + 顶栏。
    // 之前 controller 只 notifyListeners（只通知 LiveChatPage），
    // main 的 build 不重跑 → 侧栏 _sessions / 顶栏 title 都是旧值，
    // 主人以为"标题没生成"。挂上回调后生成即刷新。
    c.onTitleChanged = () {
      if (!mounted) return;
      _reloadSessions();
      setState(() {});
    };
    try {
      final support = await getApplicationSupportDirectory();

      // ---- 三件不同的事，别混 ----
      //   ① rootfs：多系统并存，新建会话用 DistroManager 默认系统；
      //      没有默认/未安装时回退到「下载环境」那份老 rootfs。
      //   ② toolchain：第二全局共享目录（编译工具，所有对话共用）
      //   ③ workspace：每个对话一个（项目文件，彼此隔离）
      String rootfs = CocoonEnvCatalog.globalRootfsDir(support.path);
      try {
        final dm = DistroManager.instance;
        if (dm.isReady && await dm.defaultInstalled()) {
          rootfs = await dm.defaultRootfsPath();
        }
      } catch (_) {}
      // Android 工具链固定 appSupport；桌面探测可写持久目录（不放 temp）
      final isAndroid =
          !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
      String toolchainBase = support.path;
      if (!isAndroid) {
        final probed = await CocoonToolchainCatalog.probeWritableBase(
            CocoonToolchainCatalog.desktopBaseCandidates(support.path));
        if (probed != null) toolchainBase = probed;
      }
      final toolchainDir =
          CocoonToolchainCatalog.globalToolchainDir(toolchainBase);
      // 【2026-12-12】补部署 MCP 原生模板（老用户已装工具链但没 mcp/ 目录时）。
      // 幂等，只在没部署过时写，不覆盖 AI 改过的源码。
      if (!CocoonMcpTemplate.isDeployed(toolchainDir)) {
        CocoonMcpTemplate.deploy(toolchainDir); // 不 await，后台写盘
      }
      final workspaceRoot = await _workspaceRoot(c.sessionId);

      final wsDir = Directory(workspaceRoot);
      if (!wsDir.existsSync()) await wsDir.create(recursive: true);

      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        // ---- Android：proot + 全局 rootfs + 会话工作区 ----
        final d = await NativeDeployer.deploy();
        if (d == null) return;

        // 诊断用：把 rootfs 的真实路径与备选位置交给 ToolRegistry。
        //   这样 terminal 不可用时，AI 能拿到一份现场扫描报告，
        //   而不是只看到一句「没环境」。
        String cacheDir = '';
        try {
          cacheDir = (await getTemporaryDirectory()).path;
        } catch (_) {}

        final proot = ProotTerminal(
          prootPath: d.prootPath,
          rootfsPath: rootfs,       // ← 全局共享
          ptySoPath: d.ptySoPath,
          // 【会话工作区】终端一进来 cwd 就在这里，
          //   与写进提示词的工作区路径保持一致。
          projectDir: workspaceRoot,
          // 【2026-12-09】工具链目录：终端脚本 bind 到 /toolchain，
          //   并自动给 java 设 LD_LIBRARY_PATH（修 libjli.so 找不到）。
          toolchainDir: toolchainDir,
        );

        // 【2026-12-14 设备互联】把本机终端暴露成 RPC，供已配对设备远程执行。
        DeviceLinkService.instance.attachTerminal(proot);

        // 【2026-12-08 MCP 本地加载】让 stdio MCP 在 proot 容器里起
        //   （宿主没有 python3/uvx/npx）。已配置的 MCP 用新工厂重连。
        McpManager.instance.stdioFactory = proot.mcpStdioFactory();
        _reconnectMcpWithNewFactory();

        c.attachAgentRegistry(ToolRegistry(
          workspaceDir: workspaceRoot,
          rootfsHint: rootfs,
          rootfsAlternatives: [
            '$support.path/workspace/rootfs',
            '$support.path/workspaces/rootfs',
          ],
          cacheDirHint: cacheDir.isEmpty ? null : cacheDir,
          toolchainDir: toolchainDir,
          onPublishMcp: _aiPublishMcp,
          onManageMcp: _aiManageMcp,
          onManageMarketApp: _aiManageMarketApp,
          onPublishApp: _aiPublishApp,
          workflowApi: _workflowApi,
          chatManager: this,
          terminal: proot,
        )..registerScreenControl(ScreenControlTool.create()));
        appLog.i('agent',
            'Agent 已接入（Android proot, rootfs=$rootfs, toolchain=$toolchainDir, ws=$workspaceRoot）');
      } else if (!kIsWeb) {
        // ---- 桌面：本机 shell（Linux/macOS/Windows）----
        c.attachAgentRegistry(ToolRegistry(
          workspaceDir: workspaceRoot,
          toolchainDir: toolchainDir,
          onPublishMcp: _aiPublishMcp,
          onManageMcp: _aiManageMcp,
          onManageMarketApp: _aiManageMarketApp,
          onPublishApp: _aiPublishApp,
          workflowApi: _workflowApi,
          chatManager: this,
          terminal: DesktopShellExecutor(workingDirectory: workspaceRoot),
        ));
        appLog.i('agent', 'Agent 已接入（桌面 shell, ws=$workspaceRoot）');
      } else {
        // ---- Web：纯对话，主人铁律 ----
        return;
      }
    } catch (e) {
      appLog.w('agent', 'Agent 接线失败（纯流式模式）：$e');
    }
  }

  /// 取该会话的工作区根。注意 ChatController.sessionId 是**非空** String
  ///   （构造时已兜底生成），所以这里形参也用非空 String。
  Future<String> _workspaceRoot(String sessionId) async {
    final support = await getApplicationSupportDirectory();
    try {
      await WorkspaceStore.instance.initBase(support.path);
      await WorkspaceStore.instance.ensureLoaded();
      final ws = await WorkspaceStore.instance
          .forSession(sessionId.isEmpty ? 'draft' : sessionId);
      return ws.path;
    } catch (_) {
      // 兜底：旧的全局单目录，绝不因此让 Agent 起不来
      final d = Directory('${support.path}/workspace');
      if (!d.existsSync()) d.createSync(recursive: true);
      return d.path;
    }
  }

  /// 【已废弃】原「全局当前工作区」取法。
  ///   2026-12-04 主人定案：每个对话一个独立工作区，
  ///   改用 _workspaceRoot(sessionId)。此函数已无人调用，保留说明防回退。
  ///
  ///   [_workspaceRootLegacy] 保留仅为参照：旧版所有对话共享一个 workspace，
  ///   导致「对话 A 的项目文件出现在对话 B 里」（主人明确反对）。
  // ignore: unused_element
  Future<String> _workspaceRootLegacy() async {
    try {
      final support = await getApplicationSupportDirectory();
      await WorkspaceStore.instance.initBase(support.path);
      await WorkspaceStore.instance.ensureLoaded();
      final cur = WorkspaceStore.instance.current;
      if (cur != null) return cur.path;
    } catch (_) {}
    // 兜底：旧的单 workspace 目录
    final d = await getApplicationSupportDirectory();
    return '${d.path}/workspace';
  }

  /// 刷新侧栏用的会话索引。
  Future<void> _reloadSessions() async {
    final next = await SessionStore.list();
    if (!mounted) return;
    setState(() => _sessions = next);
  }

  /// 切到某个会话：先 flush 当前会话，再建新 controller 并恢复。
  Future<void> _openSession(String id, String title) async {
    if (_chat?.sessionId == id) {
      _goChat();
      return;
    }
    await _chat?.flush();
    final cfg = _config ?? _emptyConfig;
    final next = ChatController(config: cfg, sessionId: id, title: title);
    _attachAgent(next);
    setState(() => _chat = next);
    await next.restore();
    if (!mounted) return;
    setState(() {});
    _goChat();
    _reloadSessions();
    // 【2026-12-18 照一代 ChatActivity:792】打开已有会话时，若它还没被 AI 命名过，
    // 立即补一次自动命名（"Existing conversations can obtain a subject title on open"）。
    // 一代靠这个让老会话也能拿到标题；二代之前只在 send 收尾触发，老会话永远没标题。
    if (!next.isBusy) unawaited(next.maybeAutoTitle());
  }

  /// 新建会话：当前会话先落盘，再开一个全新 id 的。
  Future<void> _newSession() async {
    await _chat?.flush();
    final cfg = _config ?? _emptyConfig;
    final next = ChatController(config: cfg);
    _attachAgent(next);
    setState(() => _chat = next);
    _goChat();
    _reloadSessions();
  }

  /// 删除一个会话。
  Future<void> _deleteSession(String id) async {
    await SessionStore.removeMeta(id);
    if (_chat?.sessionId == id) {
      await _newSession();
    } else {
      await _reloadSessions();
    }
  }

  // ============================================================
  // ChatManagerBridge 实现（2026-12-09，给 AI 的 chat_* 工具用）
  // ============================================================

  /// 待切会话 id：AI 调 chat_switch 时只记录，本轮收尾后再真正切换，
  /// 避免流式输出中被换掉导致 UI 错乱。
  String? _pendingSwitchSessionId;

  /// 按 id 或标题解析会话（精确 id 优先，再精确标题，再模糊标题）。
  SessionMeta? _resolveChat(String idOrTitle) {
    final q = idOrTitle.trim();
    if (q.isEmpty) return null;
    for (final s in _sessions) {
      if (s.id == q) return s;
    }
    for (final s in _sessions) {
      if (s.title == q) return s;
    }
    for (final s in _sessions) {
      if (s.title.contains(q)) return s;
    }
    return null;
  }

  @override
  Future<String> newChat({String? title}) async {
    await _chat?.flush();
    final cfg = _config ?? _emptyConfig;
    final next = ChatController(
      config: cfg,
      title: (title == null || title.trim().isEmpty) ? null : title.trim(),
    );
    if (title != null && title.trim().isNotEmpty) {
      next.lockTitle(title.trim());
    }
    _attachAgent(next);
    if (!mounted) return '已新建会话，但界面已销毁';
    setState(() => _chat = next);
    await _reloadSessions();
    return '已新建会话：${next.sessionId}（${next.sessionTitle}）';
  }

  @override
  Future<String> switchChat(String idOrTitle) async {
    final target = _resolveChat(idOrTitle);
    if (target == null) return '错误：找不到会话「$idOrTitle」';
    if (_chat?.sessionId == target.id) return '当前已经是会话「${target.title}」';
    // 延后提交：本轮 Agent 收尾后再切。
    _pendingSwitchSessionId = target.id;
    return '已安排切换到会话「${target.title}」（${target.id}），本轮回复结束后生效。';
  }

  /// 本轮收尾后执行挂起的切换（由 ChatController 收尾回调无法直接拿到，
  /// 退而求其次：在 UI 下一次 build 时检查。见 [_maybeApplyPendingSwitch]）。
  void _maybeApplyPendingSwitch() {
    final id = _pendingSwitchSessionId;
    if (id == null || !mounted) return;
    if (_chat?.isBusy ?? false) return; // 还在流式，等下一帧
    _pendingSwitchSessionId = null;
    final target = _sessions.firstWhere(
      (s) => s.id == id,
      orElse: () => SessionMeta(
        id: id, title: id, updatedAt: DateTime.now(),
        messageCount: 0, preview: '',
      ),
    );
    unawaited(_openSession(target.id, target.title));
  }

  @override
  Future<String> deleteChat(String idOrTitle) async {
    final target = _resolveChat(idOrTitle);
    if (target == null) return '错误：找不到会话「$idOrTitle」';
    await _deleteSession(target.id);
    return '已删除会话「${target.title}」（${target.id}）';
  }

  @override
  Future<String> renameChat(String idOrTitle, String newTitle) async {
    final target = _resolveChat(idOrTitle);
    if (target == null) return '错误：找不到会话「$idOrTitle」';
    final t = newTitle.trim();
    if (t.isEmpty) return '错误：new_title 为空';
    if (_chat?.sessionId == target.id && _chat != null) {
      _chat!.lockTitle(t);
      await _chat!.flush();
    } else {
      await SessionStore.renameSession(target.id, t);
    }
    await _reloadSessions();
    return '已把会话「${target.title}」改名为「$t」';
  }

  @override
  Future<List<ChatSummary>> listChats() async {
    final metas = await SessionStore.list();
    return metas
        .map((m) => ChatSummary(
              id: m.id,
              title: m.title,
              updatedAt: m.updatedAt,
              messageCount: m.messageCount,
              preview: m.preview,
              isCurrent: m.id == _chat?.sessionId,
            ))
        .toList();
  }

  @override
  Future<List<ChatSummary>> findChat(String query) async {
    final all = await listChats();
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return all;
    return all
        .where((s) =>
            s.id.toLowerCase().contains(q) || s.title.toLowerCase().contains(q))
        .toList();
  }

  @override
  Future<List<ChatMessageView>> getMessages(String idOrTitle) async {
    final target = _resolveChat(idOrTitle) ??
        (_chat != null
            ? SessionMeta(
                id: _chat!.sessionId,
                title: _chat!.sessionTitle,
                updatedAt: DateTime.now())
            : null);
    if (target == null) return const [];
    final stored = await SessionStore.loadMessages(target.id);
    return stored
        .map((m) => ChatMessageView(
              id: m.id,
              role: m.message.role.value,
              content: m.content,
              createdAt: m.message.createdAt,
            ))
        .toList();
  }

  @override
  Future<List<ChatMessageView>> getMessagesRange(
    String idOrTitle,
    int start,
    int end,
  ) async {
    final all = await getMessages(idOrTitle);
    final s = start < 0 ? 0 : start;
    final e = end > all.length ? all.length : end;
    if (s >= e) return const [];
    return all.sublist(s, e);
  }

  @override
  Future<String> sendMessage(String idOrTitle, String text) async {
    final target = _resolveChat(idOrTitle);
    final content = text.trim();
    if (content.isEmpty) return '错误：text 为空';
    if (target == null || target.id == _chat?.sessionId) {
      if (_chat == null) return '错误：当前没有活动会话';
      await _chat!.send(content);
      return '已发送消息并触发 AI 回复';
    }
    // 其它会话：先切过去再发（延后切换无法立刻发，直接同步切）。
    await _openSession(target.id, target.title);
    await _chat?.send(content);
    return '已切换到会话「${target.title}」并发送消息';
  }

  @override
  Future<String> agentStatus() async {
    final busy = _chat?.isBusy ?? false;
    final id = _chat?.sessionId ?? '（无）';
    final title = _chat?.sessionTitle ?? '（无）';
    return 'Agent 状态：${busy ? '正在生成' : '空闲'}；当前会话：$id（$title）；'
        '会话总数：${_sessions.length}';
  }

  /// 弹出思考深度选择器，并把结果写进当前渠道配置（会持久化）。
  ///
  /// 【为什么要写进 ProviderConfig 而不是只存本地变量】
  ///   AiClient 发请求时读的是 config.reasoningEffort：
  ///     OpenAI 系 → reasoning_effort 字段
  ///     Claude  → thinking.budget_tokens
  ///     Gemini  → thinkingBudget
  ///   所以必须把档位换算成 wire 值塞进 config，否则设了也不生效。
  ///   同时 ConfigStore.save 落盘，重启后保持。
  /// 点输入区的模型名 → 弹方案选择器（不再直接跳配置页）。
  ///
  /// 【为什么这是关键修复】
  ///   原来 onPickModel 直接 _pushRoute(aiConfig)，用户只是想换个模型，
  ///   却被扔进配置页重填一遍 key。一代的做法是「点一条即切换」，
  ///   只有点「编辑」才进配置页。这里照一代语义实现。
  ///
  /// 【为什么切完要 _applyConfig】
  ///   ChatController 持有 config 的副本，不重建就不会用新渠道。
  ///   _applyConfig 会保留 sessionId / 标题 / 已有消息，只换 config，
  ///   所以对话内容不会因为换模型而丢失。
  Future<void> _pickProfile({Rect? anchor}) async {
    final profiles = await ConfigStore.loadProfiles();
    final activeName = await ConfigStore.loadActiveProfileName();
    if (!mounted) return;

    // 一个方案都没有：直接进配置页新建，没有可选项可展示
    if (profiles.isEmpty) {
      _pushRoute(AppRoute.aiConfig);
      return;
    }

final picked = await showModelSelectorSheet(
       context,
       profiles: profiles,
       activeName: activeName,
       currentReasoning: _reasoning,
onReasoningChanged: _applyReasoning,
        onManage: () => _pushRoute(AppRoute.aiConfig),
        // 【2026-12-12】立即压缩：把当前会话的 compressNow 注入弹层。
        onCompress: _chat == null ? null : () => _chat!.compressNow(),
        anchor: anchor,
        contextTokens: _chat?.lastUsage?.promptTokens ?? 0,
       contextMax: _currentContextMax(profiles, activeName),
     );
    if (picked == null || !mounted) return;

    // 49 版语义：切到目标方案 + 该方案下的目标模型。
    final target = profiles.firstWhere(
      (p) => p.name == picked.profileName,
      orElse: () => profiles.first,
    );
    final updated = target.withCurrentModel(picked.modelId);
    // 记住选中的方案与模型，重启后仍是这条
    await ConfigStore.setActiveProfile(updated.name);
    await ConfigStore.upsertProfile(updated);
    if (!mounted) return;
    setState(() => _activeProfileName = updated.name);
    _applyConfig(updated.config);
  }

  /// 当前方案的上下文上限：优先取当前模型的 contextWindow，退而用全局配置。
  /// 用于模型选择弹层顶部的上下文圆环。
  int _currentContextMax(List<ProviderProfile> profiles, String? activeName) {
    if (activeName != null) {
      for (final p in profiles) {
        if (p.name != activeName) continue;
        for (final m in p.effectiveModels) {
          if (m.id == p.config.model && m.contextWindow != null) {
            return m.contextWindow!;
          }
        }
      }
    }
    // 异步读全局配置，读不到就用默认值（弹层内部会再读一次真实值）。
    return 128000;
  }

  /// 应用思考档位（弹层内点选即时调用；也供旧入口复用）。
  /// 同步进当前配置并持久化：AiClient 发请求时读 config.reasoningEffort。
  Future<void> _applyReasoning(ReasoningLevel picked) async {
    if (!mounted) return;
    setState(() => _reasoning = picked);

    final base = _config;
    if (base != null) {
      final next = base.copyWith(
        // OFF 时传 null，这样 AiClient 完全不发思考参数
        reasoningEffort:
            picked == ReasoningLevel.off ? null : picked.wireEffort,
      );
      setState(() => _config = next);
      await ConfigStore.save(next);
      _chat?.updateConfig(next);
    }
  }

  /// 【已废弃入口】思考深度已移入模型选择弹层，输入区不再有独立思考按钮。
  /// 保留仅为兼容其它潜在调用；正常路径走 _applyReasoning。
  // ignore: unused_element
  Future<void> _pickReasoning() async {
    final picked = await showReasoningPicker(context, current: _reasoning);
    if (picked != null) await _applyReasoning(picked);
  }

  @override
  void dispose() {
    _chat?.dispose();
    super.dispose();
  }

  void _applyConfig(ProviderConfig cfg) {
    // 换渠道/换模型不能把当前会话丢掉：
    // 原实现是直接 new 一个 controller，消息全清空 —— 用户改个 key
    // 就丢了整段对话，这也是「无法持久化」的一种表现。
    final keepId = _chat?.sessionId;
    final keepTitle = _chat?.sessionTitle;
    final keepMsgs = _chat == null
        ? const <ChatMessage>[]
        : List<ChatMessage>.from(_chat!.messages);
    setState(() {
      _config = cfg;
      _skipped = false;
      _chat?.dispose();
      final next = ChatController(
        config: cfg,
        sessionId: keepId,
        title: keepTitle,
      );
      for (final m in keepMsgs) {
        next.adoptMessage(m);
      }
      _attachAgent(next);
      _chat = next;
    });
  }

  bool get _hasConfig => _config != null;

  /// 是否可以直接进对话页：有配置，或用户主动跳过。
  bool get _canEnterChat => _hasConfig || _skipped;

  /// 跳到指定页面（通过 AppShell 的公开方法）。
  void _go(AppRoute r) => _shellKey.currentState?.push(r);

  /// 未配置时的占位页。
  Widget _needConfig() {
    return Scaffold(
      backgroundColor: AColors.paper,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: AColors.accentSoft,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Icon(
                    Icons.key_outlined,
                    size: 32,
                    color: AColors.accent,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  '先配置 AI 渠道',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AColors.ink,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '填入你自己的 API Key\n密钥只保存在本机',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: AColors.muted,
                  ),
                ),
                const SizedBox(height: 24),
                GestureDetector(
                  onTap: () => _pushRoute(AppRoute.aiConfig),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: AColors.accent,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Text(
                      '去配置',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _pushRoute(AppRoute r) {
    // 通过 GlobalKey 调 AppShell 的公开 push 方法。
    _shellKey.currentState?.push(r);
  }

  /// 【2026-12-19】加号「AI 浏览中」：查询原生离屏 WebView 的当前 URL，
  /// 存进 State 后推共享浏览器页（原生 PlatformView reparent 同一实例，不重载）。
  Future<void> _openSharedBrowser() async {
    try {
      const ch = MethodChannel('workspace2/browser');
      final url = await ch.invokeMethod<String>('currentUrl') ?? '';
      if (mounted) setState(() => _sharedBrowserUrl = url);
    } catch (_) {
      if (mounted) setState(() => _sharedBrowserUrl = '');
    }
    _pushRoute(AppRoute.sharedBrowser);
  }

  /// 【2026-12-31】PPT 编辑页（加号入口）。
  /// 【2027-01-01 修】不再依赖 _chat.workspacePath —— 它只有发过消息、
  ///   ensureWorkspace() 被调过之后才有值；新对话一创建工作区就已存在
  ///   （WorkspaceStore.forSession 幂等新建），这里直接走 _workspaceRoot(sessionId) 取。
  Future<void> _openPptEditor() async {
    final sid = _chat?.sessionId ?? 'draft';
    var ws = _chat?.workspacePath ?? '';
    if (ws.isEmpty) {
      try {
        ws = await _workspaceRoot(sid);
      } catch (_) {
        ws = '';
      }
    }
    if (!mounted || ws.isEmpty) return;
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
      builder: (_) => PptEditorPage(workspaceDir: ws),
    ));
  }

  /// 【2026-12-31】AI 工具的 UI 钩子：ppt_preview / ppt_open_editor 落到界面。
  void _bindPptHooks() {
    PptUiHooks.onPreviewFile = (absPath) async {
      if (!mounted) return;
      _goChat();
      var ws = _chat?.workspacePath ?? '';
      if (ws.isEmpty) {
        try {
          ws = await _workspaceRoot(_chat?.sessionId ?? 'draft');
        } catch (_) {}
      }
      String resolve(String p) => p.startsWith('/') ? p : '$ws/$p';
      Deck deck;
      try {
        final lower = absPath.toLowerCase();
        if (lower.endsWith('.pptx') || lower.endsWith('.pptx.enc')) {
          final bytes = PptCrypto.readMaybeEncrypted(absPath, '');
          deck = PptxReader.read(bytes, extractDir: '$absPath.assets').deck;
        } else {
          deck = parseDeck(File(absPath).readAsStringSync());
        }
      } catch (e) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('打开失败：$e')));
        return;
      }
      if (deck.slides.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('空演示文稿')));
        return;
      }
      Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: const Color(0xFF0B0C0F),
          body: SafeArea(
            child: PptPreviewView(
              deck: deck,
              autoplay: true,
              showClose: true,
              onClose: () => Navigator.of(context, rootNavigator: true).pop(),
              resolveImage: resolve,
            ),
          ),
        ),
      ));
    };
    PptUiHooks.onOpenEditor = (ws, deckPath) {
      if (!mounted) return;
      _goChat();
      Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
        builder: (_) => PptEditorPage(workspaceDir: ws, deckPath: deckPath),
      ));
    };
  }

  /// 【2026-12-19】外部 App 分享文件给 AI：读原生缓存的路径，
/// 图片走 sendWithImages（像用户发图），其它文件走文本附件。
Future<void> _consumeSharedFiles() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    final raw = await const MethodChannel('workspace2/system')
        .invokeMethod<String>('consumeSharedFiles') ?? '[]';
    final list = (jsonDecode(raw) as List?)?.cast<String>() ?? const <String>[];
    if (list.isEmpty) return;
    final images = <String>[];
    final texts = <String>[];
    for (final path in list) {
      final lower = path.toLowerCase();
      final isImg = lower.endsWith('.png') || lower.endsWith('.jpg') ||
          lower.endsWith('.jpeg') || lower.endsWith('.gif') ||
          lower.endsWith('.webp') || lower.endsWith('.bmp') || lower.endsWith('.heic');
      if (isImg) {
        final bytes = await File(path).readAsBytes();
        final mime = lower.endsWith('.png') ? 'image/png'
            : lower.endsWith('.gif') ? 'image/gif'
            : lower.endsWith('.webp') ? 'image/webp'
            : 'image/jpeg';
        images.add('data:$mime;base64,${base64Encode(bytes)}');
      } else {
        final name = path.split('/').last;
        texts.add('[分享文件 $name] $path');
      }
    }
    final chat = _chat;
    if (chat == null) return;
    _goChat();
    await chat.sendWithImages(texts.join('\n'), images);
  } catch (e) {
    appLog.w('share', '处理分享文件失败：$e');
  }
}

  /// 回到对话页并把中间栈清干净。
  ///
  /// 【为什么要 resetTo 而不是 push】
  /// 从首页/个人页反复点「新对话」时，push 会让栈越堆越深，
  /// 之后返回要按好几次才回到根。resetTo 直接回根，语义正确。
  void _goChat() => _shellKey.currentState?.resetTo(AppRoute.chat);

  /// 市场中心需要的两个真机路径：(toolchainDir, workspaceDir)。
  /// MCP zip 安装：二进制落 workspaceDir，说明书写 toolchainDir/mcp说明/。
  Future<(String, String)> _marketPaths() async {
    try {
      final support = await getApplicationSupportDirectory();
      final isAndroid =
          !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
      String base = support.path;
      if (!isAndroid) {
        final probed = await CocoonToolchainCatalog.probeWritableBase(
            CocoonToolchainCatalog.desktopBaseCandidates(support.path));
        if (probed != null) base = probed;
      }
      final toolchain = CocoonToolchainCatalog.globalToolchainDir(base);
      final workspace = await _workspaceRoot(_chat?.sessionId ?? 'draft');
      return (toolchain, workspace);
    } catch (_) {
      return ('', '');
    }
  }

  /// 相对时间标签（侧栏 / 首页卡片用）。
  static String _fmtTime(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return '刚刚';
    if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
    if (d.inHours < 24) return '${d.inHours} 小时前';
    if (d.inDays == 1) return '昨天';
    if (d.inDays < 7) return '${d.inDays} 天前';
    return '${t.month}-${t.day}';
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ThemeStore>();

    // 【2026-12-09】AI 调 chat_switch 后，本轮输出结束时执行挂起的切换。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _maybeApplyPendingSwitch();
    });

    // 读 prefs 是异步的，首帧先给个纯净的背景，避免闪一下占位页。
    if (_booting) {
      return Scaffold(
        backgroundColor: AColors.paper,
        body: Center(
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AColors.accent,
          ),
        ),
      );
    }

    // 【权限授权页先行】Android 首次启动先走权限页，授权完再进 API 配置/对话。
    //   非 Android / 已 onboarded 直接进主界面。
    if (!_permissionsDone) {
      return PermissionSetupPage(
        onDone: () {
          if (!mounted) return;
          setState(() => _permissionsDone = true);
        },
      );
    }

    return AppShell(
      key: _shellKey,
      // 【为什么不再是写死的 true/'演示用户'】
      //   主人反馈「为什么用户还要显示个演示用户」。那是早期占位。
      //   现在登录态来自 BackendApi（token 非空即已登录），
      //   用户名来自服务端返回的 username；未登录时侧栏显示「登录 / 注册」。
      loggedIn: _loggedIn,
      userName: _userName ?? '未登录',
      avatarUrl: _api.user?.avatarUrl ?? '',
      // 会话列表映射成侧栏条目（只取 id/标题/时间）。
      sessions: _sessions
          .map((m) => SessionItem(
                id: m.id,
                title: m.title.isEmpty ? '新对话' : m.title,
                subtitle: m.preview.isEmpty
                    ? _fmtTime(m.updatedAt)
                    : '${_fmtTime(m.updatedAt)} · ${m.preview}',
                mode: SessionMode.chat,
              ))
          .toList(),
      currentSessionId: _chat?.sessionId ?? '',
      onOpenSession: (s) => _openSession(s.id, s.title),
      onDeleteSession: _deleteSession,
      onRenameSession: _renameSession,
      onNewChat: _newSession,
      builder: (context, route, openSidebar) {
        switch (route) {
          // ---------------- AI 配置 ----------------
          case AppRoute.aiConfig: {
            // 【2026-12-10 修中型 bug】从方案管理进来时读选中的方案，
            // 否则退回全局 _config（普通「新建渠道」入口）。
            final edit = _editingProfile;
            final cfgForEdit = edit?.config ?? _config;
            return AiConfigPage(
              initialKind: cfgForEdit?.kind ?? ProviderKind.openaiChat,
              initialBaseUrl: cfgForEdit?.baseUrl ?? '',
              initialApiKey: cfgForEdit?.apiKey ?? '',
              initialModel: cfgForEdit?.model ?? '',
              // 编辑已有方案：名字 + 全部模型都来自选中方案，不再读全局。
              profileName: edit?.name ?? _activeProfileName,
              initialModels: edit?.models ?? const <ModelProfile>[],
              onBack: () {
                setState(() => _editingProfile = null); // 退出配置页清掉
                _shellKey.currentState?.pop();
              },
              // 「跳过」：不保存，直接进对话页（提示条会告诉用户还没配）
              onSkip: () {
                setState(() {
                  _editingProfile = null;
                  _skipped = true;
                  if (_chat == null) {
                    final next = ChatController(config: _emptyConfig);
                    _attachAgent(next);
                    _chat = next;
                  }
                });
                _goChat();
              },
onSaved: (cfg) {
                 setState(() => _editingProfile = null);
                 _applyConfig(cfg);
                 // 【为什么不能 Navigator.maybePop()】
                 // AiConfigPage 是 AppShell 的「内嵌页」，不在 Navigator 路由栈里，
                 // maybePop 要么无效要么把整个 App 弹掉。必须走 AppShell 自己的栈。
                 _goChat();
                },
            );
          }

          // ---------------- 对话 ----------------
          case AppRoute.chat:
            // 没配置且没跳过 → 才显示「先配置」占位
            if (!_canEnterChat || _chat == null) {
              return _needConfig();
            }
            return LiveChatPage(
              controller: _chat!,
              // 【2026-12-11】顶栏跟随当前会话标题（之前硬编码"新对话"不会变）。
              title: _chat!.sessionTitle.trim().isEmpty
                  ? '新对话'
                  : _chat!.sessionTitle,
              subtitle: _config == null
                  ? '未配置 AI 渠道'
                  : '${_config!.kind.label} · ${_config!.model}',
              legacyUi: store.legacyUi,
              onBack: openSidebar,
              onOpenMenu: openSidebar,
              onPickModel: () => _pickProfile(),
              // 【2026-12-07 照真源】模型胶囊锚定浮层：点胶囊从按钮上方长出。
              onPickModelWithAnchor: (rect) => _pickProfile(anchor: rect),
              reasoningLabel: _reasoning.label,
              onPickReasoning: _pickReasoning,
              onOpenFiles: () => _pushRoute(AppRoute.files),
              onOpenMemory: () => _pushRoute(AppRoute.memory),
              onOpenCharacterCards: () => _pushRoute(AppRoute.characterCards),
              onOpenBuildProfiles: () => _pushRoute(AppRoute.buildProfiles),
              onOpenSharedBrowser: _openSharedBrowser,
              onOpenPptEditor: _openPptEditor,
              onNewChat: _newSession,
              // 【2026-12-10】对话动态/图片/视频背景：监听 store，设置后立即生效。
              background: AnimatedBuilder(
                animation: ChatBackgroundStore.instance,
                builder: (_, __) => ChatBackgroundView(
                  config: ChatBackgroundStore.instance.config,
                ),
              ),
            );

          // ---------------- 首页（可选入口，不再是默认页） ----------------
          // 【为什么回调全部要接上】
          // 之前这里 5 个回调全是 `() {}`，主人点首页卡片毫无反应，
          // 观感上就是「啥也点不了」。现在每一个都落到真实动作。
          case AppRoute.home:
            return HomePage(
              userName: _userName ?? '未登录',
              loggedIn: _loggedIn,
              lastSession: _sessions.isEmpty
                  ? const HomeSessionCard(
                      id: '',
                      title: '新对话',
                      lastMessage: '发一条消息，就会自动保存',
                      timeLabel: '刚刚',
                    )
                  : HomeSessionCard(
                      id: _sessions.first.id,
                      title: _sessions.first.title,
                      lastMessage: _sessions.first.preview.isEmpty
                          ? '（无正文）'
                          : _sessions.first.preview,
                      timeLabel: _fmtTime(_sessions.first.updatedAt),
                    ),
              recentSessions: const [],
              // 点「继续上次」→ 直接进对话
              onContinueLast: (_) => _goChat(),
              // 点最近会话 → 也是进对话（会话切换后续接持久化）
              onOpenSession: (card) {
                final m = _sessions.where((e) => e.id == card.id);
                if (m.isNotEmpty) {
                  _openSession(m.first.id, m.first.title);
                } else {
                  _goChat();
                }
              },
              // 新建对话：清空当前会话后进对话
              onNewChat: () {
                _newSession();
              },
              onOpenTerminal: () => _pushRoute(AppRoute.terminal),
              onOpenReverse: () => _pushRoute(AppRoute.files),
              onOpenDeploy: () => _pushRoute(AppRoute.dshDeploy),
              // 部署服务入口：所有 Android 显示（不依赖 Abi 判断，避免误隐藏）
              showDeploy: !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
              onOpenProfile: () => _pushRoute(AppRoute.profile),
              onOpenAllSessions: openSidebar,
            );

          // ---------------- 其它页 ----------------
          // 【为什么每一页都要传 onBack】
          //   QScaffold 的返回箭头是 `if (onBack != null)` 才渲染的。
          //   之前这些页面一个都没传，所以顶栏压根没有返回按钮 ——
          //   主人反馈的「各个页面无法返回，没有返回键」就是这个。
          case AppRoute.settings:
            return SettingsPage(
              version: '2.3.5',
              onBack: () => _shellKey.currentState?.pop(),
              onOpenModelChannels: () => _pushRoute(AppRoute.profileManage),
              onOpenMcpSettings: () => _pushRoute(AppRoute.mcpSettings),
              onOpenProfile: () => _pushRoute(AppRoute.profile),
              // 【钱包/关于接真实路由】
              //   之前没传（null），设置页点这两行毫无反应。
              //   钱包进独立 WalletPage（余额+兑换+购买），不再直接跳浏览器。
              onOpenWallet: () => _pushRoute(AppRoute.wallet),
              onOpenOfficialModels: () => _pushRoute(AppRoute.officialModels),
              onOpenLog: () => _pushRoute(AppRoute.log),
              onOpenAbout: () => _pushRoute(AppRoute.about),
              // 【下载环境接真实路由】2026-12-03：Cocoon AI OS rootfs 入口
              onOpenDownloadEnv: () => _pushRoute(AppRoute.downloadEnv),
              // 【2026-12-09】内置服务：WorkBuddy 签到/用量/倍率
              onOpenBuiltinService: () => _pushRoute(AppRoute.builtinService),
              // 【2026-12-11】系统管理：多 rootfs 切换/添加/删除
              onOpenSystemManage: () => _pushRoute(AppRoute.systemManage),
              // 【2026-12-14】设备互联：局域网手机发现 + 配对（纯端对端）
              onOpenDeviceLink: () => _pushRoute(AppRoute.deviceLink),
              // 【2026-12-26】远程工作区（SSH + 9 个 AI 工具）
              onOpenRemoteWorkspace: () => _pushRoute(AppRoute.remoteWorkspace),
              // 【2026-12-18】部署服务（dsh）：所有 Android 显示
              onOpenDeploy: () => _pushRoute(AppRoute.dshDeploy),
              showDeploy: !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
              // 【2026-12-19】浏览器独立入口（全量汉化）
              onOpenBrowser: () => _pushRoute(AppRoute.browser),
              // 【2026-12-19】检查更新（2.0）
              onOpenUpdate: () => _pushRoute(AppRoute.update),
              onOpenBuildProfiles: () => _pushRoute(AppRoute.buildProfiles),
              // 【2026-12-10】对话背景：图片/动态/视频背景设置
              onOpenBackground: () {
                Navigator.of(_shellKey.currentContext!).push(
                  MaterialPageRoute<void>(
                    builder: (_) => BackgroundSettingsPage(
                      onBack: () => Navigator.of(_shellKey.currentContext!).pop(),
                    ),
                  ),
                );
              },
              // 【数据迁移】2026-12-07：会话导入/导出（一代 MigrationExporter 兼容）
              onOpenMigration: () => _pushRoute(AppRoute.migration),
              // 【2026-12-06 修「终端设置点不开」+ 主人指正】
              //   终端设置是「自定义字号/字体」的设置页，
              //   不是跳终端本身。TerminalSettingsPage 读写 TerminalPrefs。
              onOpenTerminal: () {
                Navigator.of(_shellKey.currentContext!).push(
                  MaterialPageRoute<void>(
                    builder: (_) => TerminalSettingsPage(
                      onBack: () => Navigator.of(_shellKey.currentContext!).pop(),
                    ),
                  ),
                );
              },
            );

          // ---------------- 内置服务 ----------------
          case AppRoute.builtinService:
            return BuiltinServicePage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- 设备互联 ----------------
          case AppRoute.deviceLink:
            return DeviceLinkPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- 部署服务（dsh 0.3.0）----------------
          case AppRoute.dshDeploy:
            return DshDeployPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- 远程工作区（SSH）----------------
          case AppRoute.remoteWorkspace:
            return RemoteWorkspacePage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- 浏览器（独立入口，汉化 UI）----------------
          case AppRoute.browser:
            return BrowserPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- AI 共享浏览器（加号入口，同一 WebView 实例）----------------
          case AppRoute.sharedBrowser:
            return SharedBrowserPage(
              onBack: () => _shellKey.currentState?.pop(),
              currentUrl: _sharedBrowserUrl,
            );

          // ---------------- 系统管理 ----------------
          case AppRoute.systemManage:
            return SystemManagePage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- 角色卡 ----------------
          case AppRoute.characterCards:
            return CharacterCardPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          case AppRoute.buildProfiles:
            return BuildProfilePage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- 下载环境 ----------------
          case AppRoute.downloadEnv:
            // 【这里传的是「当前对话的工作区」】
            //   2026-12-04 定案：rootfs 全局共享（<support>/rootfs），
            //   工作区每对话独立。下载环境页自己会取 support 目录定位
            //   全局 rootfs；这个 workspaceDir 只用于兜底显示。
            //   用 _chat.sessionId 保证与当前对话一致；
            //   _chat 为 null（未建 controller）时给 'draft'。
            return FutureBuilder<String>(
              future: _workspaceRoot(_chat?.sessionId ?? 'draft'),
              builder: (context, snap) {
                if (!snap.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                return DownloadEnvPage(
                  workspaceDir: snap.data!,
                  onBack: () => _shellKey.currentState?.pop(),
                  onInstalled: () {
                    final c = _chat;
                    if (c != null) {
                      _attachAgent(c);
                      setState(() {});
                    }
                  },
                );
              },
            );

          case AppRoute.mcpSettings:
            return McpSettingsPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          case AppRoute.memory:
            return MemoryPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          case AppRoute.wallet:
            return WalletPage(
              api: _walletApi,
              loggedIn: _loggedIn,
              onBack: () => _shellKey.currentState?.pop(),
              onOpenShop: _openShop,
            );

          // ---------------- 官方模型（价格 + 统一配置）----------------
          case AppRoute.officialModels:
            return OfficialModelsPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- 运行日志中心 ----------------
          case AppRoute.log:
            return LogPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          // ---------------- 检查更新（2.0）----------------
          case AppRoute.update:
            return UpdatePage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          case AppRoute.about:
            return AboutPage(
              version: '2.3.5',
              onBack: () => _shellKey.currentState?.pop(),
            );

          case AppRoute.profile:
            // 【为什么全部来自真实接口】
            //   旧版这里写死 `loggedIn: true, userName: '演示用户', sessionCount: 0`，
            //   属于纯占位 —— 主人反馈「后端还没接上」在界面上就是这个样子。
            //   现在 loggedIn / userName / 在线数 / 余额全部来自
            //   BackendApi.restore + heartbeat + WalletApi.wallet。
            return ProfilePage(
              loggedIn: _loggedIn,
              userName: _userName,
              avatarUrl: _api.user?.avatarUrl,
              onUploadAvatar: _uploadAvatar,
              activeCount: _activeCount,
              heartbeatError: _heartbeatError,
              balance: _balance,
              totalTopUp: _totalTopUp,
              walletError: _walletError,
              onBack: () => _shellKey.currentState?.pop(),
              onRefresh: () {
                _refreshHeartbeat();
                _refreshWallet();
              },
              onLogout: () async {
                await _logout();
                if (!mounted) return;
                _shellKey.currentState?.pop();
              },
              onOpenWallet: () => _pushRoute(AppRoute.wallet),
              onOpenMarket: () => _pushRoute(AppRoute.marketHub),
              onOpenForum: () => _pushRoute(AppRoute.forum),
              // 未登录时的入口：直接进登录页；注册页用 initialRegister 切过去
              onLogin: () => _pushRoute(AppRoute.auth),
              onRegister: () => _pushRoute(AppRoute.auth),
            );

          case AppRoute.market:
            return MarketPage(
              api: _marketApi,
              loggedIn: _loggedIn,
              onLogin: () => _pushRoute(AppRoute.auth),
              onBack: () => _shellKey.currentState?.pop(),
            );

          // 【2026-12-12】统一市场中心：分类 tab（应用市场 / MCP 市场）。
          // 侧栏「市场」和个人页「应用市场」都指这里。
          case AppRoute.marketHub:
             return FutureBuilder<(String, String)>(
               future: _marketPaths(),
               builder: (context, snap) {
                 final toolchain = snap.data?.$1 ?? '';
                 final workspace = snap.data?.$2 ?? '';
                 return MarketHubPage(
                   marketApi: _marketApi,
                   loggedIn: _loggedIn,
                   onBack: () => _shellKey.currentState?.pop(),
                   onLogin: () => _pushRoute(AppRoute.auth),
                   toolchainDir: toolchain,
                   workspaceDir: workspace,
                   // AI 发布软件：跳回对话页（resetTo），用户可让 AI 构建+发布。
                   onAiPublish: () {
                     _goChat();
                     _toast('对 AI 说：帮我构建一个软件的 APK 并发布到应用市场');
                   },
                 );
               },
            );

          // 【2026-12-10】侧栏「市场」入口 → 二代独有 MCP 市场。
          // 个人页「应用市场」仍走 AppRoute.market（一代），互不影响。
          case AppRoute.mcpMarket:
            return McpMarketPage(
              onBack: () => _shellKey.currentState?.pop(),
            );

          case AppRoute.files:
            // 【2026-12-11】传当前会话工作区，文件页直接定位到这里
            // （之前不传，文件页自己取 WorkspaceStore.current，跟当前对话对不上）。
            return FilesPage(
              onBack: () => _shellKey.currentState?.pop(),
              initialDirectory: _chat?.workspacePath,
              sessionId: _chat?.sessionId,
            );

          case AppRoute.migration:
            return MigrationPage(
              onBack: () => _shellKey.currentState?.pop(),
              onImported: () async {
                // 导入后重建索引 → 重建当前 controller（读回新会话）
                await _reloadSessions();
                if (!mounted) return;
                if (_chat != null) await _chat!.restore();
                if (mounted) setState(() {});
              },
            );

          case AppRoute.auth:
            return AuthPage(
              api: _api,
              onBack: () => _shellKey.currentState?.pop(),
              onSuccess: () async {
                // 登录/注册成功：重新拉账号态（心跳 + 钱包），再回个人页
                await _loadAccount();
                if (!mounted) return;
                _shellKey.currentState?.pop();
                _pushRoute(AppRoute.profile);
              },
            );

          case AppRoute.postDetail:
            // 没选帖子时不该到这里；防御性回论坛
            if (_forumOpenPostId == null) {
              return ForumPage(
                topics: _forumTopics,
                categories: _forumCategories,
                loading: _forumLoading,
                errorText: _forumError,
                onBack: () => _shellKey.currentState?.pop(),
              );
            }
            return PostDetailPage(
              api: _forumApi,
              postId: _forumOpenPostId!,
              canReply: _loggedIn,
              // 版主/管理员操作按钮的开关（一代 role >= 1）
              forumRole: _forumRole,
              onChanged: () => _loadForum(boardId: _forumSelectedBoardId),
              onBack: () => _shellKey.currentState?.pop(),
            );

          case AppRoute.profileManage:
            return ProfileManagePage(
              onBack: () => _shellKey.currentState?.pop(),
              onEditProfile: (p) async {
                // 【2026-12-10 修中型 bug】必须把选中的 p 带给配置页，
                // 不能只 push aiConfig 让它读全局 _config（那样所有方案都进同一份）。
                setState(() => _editingProfile = p);
                _pushRoute(AppRoute.aiConfig);
              },
            );

          case AppRoute.createPost:
            return CreatePostPage(
              api: _forumApi,
              initialBoardId: _forumSelectedBoardId,
              onCreated: () {
                // 发完立刻刷新列表，用户返回就能看到自己的帖子
                _loadForum(boardId: _forumSelectedBoardId);
              },
            );

          case AppRoute.forum:
            // 【为什么在这里触发加载】
            //   AppShell 的 builder 是同步的，不能 await。
            //   用 addPostFrameCallback 把加载排到本帧渲染之后，
            //   避免「build 期间 setState」的报错。
            if (_forumTopics.isEmpty && !_forumLoading && _forumError == null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _loadForum();
              });
            }
            return ForumPage(
              topics: _forumTopics,
              categories: _forumCategories,
              loading: _forumLoading,
              errorText: _forumError,
              onBack: () => _shellKey.currentState?.pop(),
              onRefresh: () => _loadForum(),
              onRetry: () => _loadForum(),
              onSelectCategory: (boardId) {
                setState(() => _forumSelectedBoardId = boardId);
                _loadForum(boardId: boardId);
              },
              onCreateTopic: () => _openCreatePost(),
              onOpenTopic: (t) {
                final id = int.tryParse(t.id);
                if (id == null) return;
                setState(() => _forumOpenPostId = id);
                _pushRoute(AppRoute.postDetail);
              },
            );

          case AppRoute.terminal:
            return QScaffold(
              title: '终端',
              subtitle: 'shell 待接入',
              onBack: () => _shellKey.currentState?.pop(),
              child: const Center(child: Text('终端页待接入 backend')),
            );
        }
      },
    );
  }
}