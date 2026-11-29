// 应用入口。全平台一套，平台差异只在 native/ 下按条件导入。
//
// 【v3 变化】对话已接真实 AI 流：
//   · ChatController 驱动 LiveChatPage
//   · AI 配置页可填 key（绝不硬编码）
//   · 首次启动若没配 key，对话页提示去配置
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'ai/ai_client.dart';
import 'theme/palette.dart';
import 'theme/theme_store.dart';
import 'ui/app_shell.dart';
import 'ui/chat/chat_controller.dart';
import 'ui/chat/live_chat_page.dart';
import 'ui/chat/sidebar.dart';
import 'ui/chat/top_bar.dart';
import 'ui/pages/ai_config_page.dart';
import 'ui/pages/files_page.dart';
import 'ui/pages/forum_page.dart';
import 'ui/pages/home_page.dart';
import 'ui/pages/market_page.dart';
import 'ui/pages/profile_page.dart';
import 'ui/pages/settings_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final themeStore = ThemeStore();
  await themeStore.load();
  AColors.sync(themeStore.palette);
  runApp(
    ChangeNotifierProvider<ThemeStore>.value(
      value: themeStore,
      child: const AgentPlatformApp(),
    ),
  );
}

class AgentPlatformApp extends StatelessWidget {
  const AgentPlatformApp({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ThemeStore>();
    AColors.sync(store.palette);

    return MaterialApp(
      title: 'Workspace2',
      debugShowCheckedModeBanner: false,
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

class _RootHostState extends State<_RootHost> {
  /// 当前 AI 配置。默认空 —— 用户必须自己去配置页填。
  ///
  /// ⚠ 绝不在这里写死任何 apiKey（= 主人的铁律）。
  ProviderConfig? _config;

  /// 对话控制器。配置变更时重建。
  ChatController? _chat;

  /// 键：让 AppShell 能响应「跳转到某页」。
  /// 用 GlobalKey 而不是把栈状态提到父层，
  /// 因为 AppShell 是唯一知道当前栈的地方。
  final _shellKey = GlobalKey<AppShellState>();

  @override
  void dispose() {
    _chat?.dispose();
    super.dispose();
  }

  void _applyConfig(ProviderConfig cfg) {
    setState(() {
      _config = cfg;
      _chat?.dispose();
      _chat = ChatController(config: cfg);
    });
  }

  bool get _hasConfig => _config != null;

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

  /// 回到对话页并把中间栈清干净。
  ///
  /// 【为什么要 resetTo 而不是 push】
  /// 从首页/个人页反复点「新对话」时，push 会让栈越堆越深，
  /// 之后返回要按好几次才回到根。resetTo 直接回根，语义正确。
  void _goChat() => _shellKey.currentState?.resetTo(AppRoute.chat);

  // 演示会话列表
  static const _sessions = <SessionItem>[
    SessionItem(
      id: 'cur',
      title: '新对话',
      subtitle: 'Agent · 刚刚',
      mode: SessionMode.chat,
    ),
    SessionItem(
      id: 's2',
      title: '首页重构',
      subtitle: '昨天',
      mode: SessionMode.chat,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ThemeStore>();

    return AppShell(
      key: _shellKey,
      loggedIn: true,
      userName: '演示用户',
      sessions: _sessions,
      currentSessionId: 'cur',
      onOpenSession: (_) {},
      onNewChat: () => _chat?.clear(),
      builder: (context, route, openSidebar) {
        switch (route) {
          // ---------------- AI 配置 ----------------
          case AppRoute.aiConfig:
            return AiConfigPage(
              initialKind: _config?.kind ?? ProviderKind.openaiChat,
              initialBaseUrl: _config?.baseUrl ?? '',
              initialApiKey: _config?.apiKey ?? '',
              initialModel: _config?.model ?? '',
              onSaved: (cfg) {
                _applyConfig(cfg);
                // 【为什么不能 Navigator.maybePop()】
                // AiConfigPage 是 AppShell 的「内嵌页」，不在 Navigator 路由栈里，
                // maybePop 要么无效要么把整个 App 弹掉。必须走 AppShell 自己的栈。
                _goChat();
              },
            );

          // ---------------- 对话 ----------------
          case AppRoute.chat:
            if (!_hasConfig || _chat == null) {
              return _needConfig();
            }
            return LiveChatPage(
              controller: _chat!,
              title: '新对话',
              subtitle: '${_config!.kind.label} · ${_config!.model}',
              legacyUi: store.legacyUi,
              onBack: openSidebar,
              onOpenMenu: openSidebar,
              onPickModel: () {},
              onPickReasoning: () {},
              onNewChat: () => _chat?.clear(),
            );

          // ---------------- 首页（可选入口，不再是默认页） ----------------
          // 【为什么回调全部要接上】
          // 之前这里 5 个回调全是 `() {}`，主人点首页卡片毫无反应，
          // 观感上就是「啥也点不了」。现在每一个都落到真实动作。
          case AppRoute.home:
            return HomePage(
              userName: '演示用户',
              loggedIn: true,
              lastSession: const HomeSessionCard(
                id: 'cur',
                title: '新对话',
                lastMessage: '配置 AI 渠道后即可开始',
                timeLabel: '刚刚',
              ),
              recentSessions: const [],
              // 点「继续上次」→ 直接进对话
              onContinueLast: (_) => _goChat(),
              // 点最近会话 → 也是进对话（会话切换后续接持久化）
              onOpenSession: (_) => _goChat(),
              // 新建对话：清空当前会话后进对话
              onNewChat: () {
                _chat?.clear();
                _goChat();
              },
              onOpenTerminal: () => _pushRoute(AppRoute.terminal),
              onOpenReverse: () => _pushRoute(AppRoute.files),
              onOpenDeploy: () => _pushRoute(AppRoute.settings),
              onOpenProfile: () => _pushRoute(AppRoute.profile),
              onOpenAllSessions: openSidebar,
            );

          // ---------------- 其它页 ----------------
          case AppRoute.settings:
            return SettingsPage(version: '6.0.0');

          case AppRoute.profile:
            return const ProfilePage(
              loggedIn: true,
              userName: '演示用户',
              sessionCount: 0,
              messageCount: 0,
              usedDays: 0,
            );

          case AppRoute.market:
            return const MarketPage(plugins: []);

          case AppRoute.files:
            return const FilesPage(
              pathSegments: ['存储空间'],
              entries: [],
            );

          case AppRoute.forum:
            return const ForumPage(topics: []);

          case AppRoute.terminal:
            return const Scaffold(
              body: Center(child: Text('终端页待接入 backend')),
            );
        }
      },
    );
  }
}