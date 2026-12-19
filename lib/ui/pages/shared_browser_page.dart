// 共享浏览器页面（2026-12-19）：显示 AI 自动化正在用的那个 WebView 实例。
//
// 【核心】不新建 WebView、不 loadUrl：
//   原生 PlatformView "sharedBrowser" 把 MainActivity.browserWebView reparent 到可见容器，
//   DOM / 滚动位置 / 登录态 / 历史全部保留 —— 用户在界面里操作的就是 AI 那一份页面，
//   AI 后续 snapshot/click 看到的也是同一份状态（真·共享）。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show AndroidView;

class SharedBrowserPage extends StatelessWidget {
  const SharedBrowserPage({super.key, required this.onBack, this.currentUrl = ''});
  final VoidCallback onBack;
  final String currentUrl;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: onBack,
          tooltip: '返回对话',
        ),
        title: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('AI 正在浏览的页面', style: TextStyle(fontSize: 16)),
            if (currentUrl.isNotEmpty)
              Text(
                currentUrl,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 10),
              ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.public),
            tooltip: '这是 AI 自动化共享的同一页面',
            onPressed: () {},
          ),
        ],
      ),
      // AndroidView 直接 attach 原生共享 WebView（reparent，不重载）。
      body: const AndroidView(viewType: 'sharedBrowser'),
    );
  }
}