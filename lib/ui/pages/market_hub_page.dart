// 市场中心 —— 统一入口 + 分类（2026-12-12 主人定）。
//
// 【分类（只留两类，不含一代插件市场）】
//   1. 应用市场（一代正统 scope=market，kind=app）：AI 构建的软件/APK，
//      带「AI 发布软件」工具，上传需应用内登录 token + APK 内构建凭证。
//   2. MCP 市场（二代独有）：一段服务配置 + env 表单。
//   ⚠ 一代插件市场（scope=plugins，需 manifest.json 的 JS 技能包）**不加入**。
//
// 【结构】
//   各分类页自带标题栏（QScaffold），这里只在**底部**加一条分类切换条，
//   避免双层标题栏。点 tab 切换整页。
import 'package:flutter/material.dart';

import '../../agent/mcp_market.dart';
import '../../data/backend_api.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';
import 'market_page.dart';

class MarketHubPage extends StatefulWidget {
  const MarketHubPage({
    super.key,
    required this.marketApi,
    required this.loggedIn,
    this.onBack,
    this.onLogin,
    this.onAiPublish,
    this.toolchainDir = '',
    this.workspaceDir = '',
  });

  final MarketApi marketApi;
  final bool loggedIn;
  final VoidCallback? onBack;
  final VoidCallback? onLogin;
  final VoidCallback? onAiPublish;
  final String toolchainDir;
  final String workspaceDir;

  @override
  State<MarketHubPage> createState() => _MarketHubPageState();
}

class _MarketHubPageState extends State<MarketHubPage> {
  /// 0 = 应用市场，1 = MCP 市场。
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    // 两个分类页各自带标题栏；返回键交给各自的 onBack。
    final page = _tab == 0
        ? MarketPage(
            api: widget.marketApi,
            loggedIn: widget.loggedIn,
            onLogin: widget.onLogin,
            onBack: widget.onBack,
            showAiPublish: true, // 显示「AI 发布软件」入口
            onAiPublish: widget.onAiPublish,
          )
        : McpMarketPage(
            onBack: widget.onBack,
            toolchainDir: widget.toolchainDir,
            workspaceDir: widget.workspaceDir,
          );

    return Scaffold(
      backgroundColor: AColors.paper,
      body: Column(
        children: [
          Expanded(child: page),
          // ---------------- 底部分类切换条 ----------------
          Container(
            decoration: BoxDecoration(
              color: AColors.surface,
              border:
                  Border(top: BorderSide(color: AColors.lineSoft, width: 1)),
            ),
            padding:
                EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom),
            child: Row(
              children: [
                Expanded(child: _tabItem(0, Icons.apps_outlined, '应用市场')),
                Expanded(child: _tabItem(1, Icons.cable_outlined, 'MCP 市场')),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabItem(int index, IconData icon, String label) {
    final selected = _tab == index;
    return GestureDetector(
      onTap: () => setState(() => _tab = index),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: selected ? AColors.accent : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 18, color: selected ? AColors.accent : AColors.muted),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? AColors.accent : AColors.muted)),
          ],
        ),
      ),
    );
  }
}