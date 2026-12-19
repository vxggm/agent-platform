// 独立浏览器入口（2026-12-19）：浏览器不再是 dsh 的附属功能。
// 用汉化后的本地 browser_webview（third_party/browser_webview，全中文 UI）。
import 'package:browser_webview/browser_webview.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

/// 浏览器入口页：输入网址 → 用 App 内汉化浏览器打开。
/// 作为设置页独立入口，与 dsh 部署解耦。
class BrowserPage extends StatefulWidget {
  const BrowserPage({super.key, required this.onBack, this.initialUrl});
  final VoidCallback onBack;

  /// 可选初始 URL（dsh 带 token 链接也走这里；为空则显示默认首页）。
  final String? initialUrl;

  /// 默认首页 = 内置应用名 + 搜索框（必应搜索），来自汉化浏览器包。
  static String get defaultHome => homeDataUrl();

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  final TextEditingController _urlCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _urlCtrl.text = widget.initialUrl ?? BrowserPage.defaultHome;
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  String _normalize(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return BrowserPage.defaultHome;
    if (!s.contains('://')) s = 'https://$s';
    return s;
  }

  void _openInApp() {
    final url = _normalize(_urlCtrl.text);
    EnhancedInAppBrowser.open(context, url, title: '浏览器');
  }

  Future<void> _openExternal() async {
    final url = _normalize(_urlCtrl.text);
    try {
      if (!await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('没有可用浏览器')));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('打开失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: widget.onBack),
        title: const Text('浏览器'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: _urlCtrl,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              hintText: '输入网址或搜索',
              prefixIcon: const Icon(Icons.language),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              suffixIcon: IconButton(
                icon: const Icon(Icons.clear),
                onPressed: () => _urlCtrl.clear(),
              ),
            ),
            onSubmitted: (_) => _openInApp(),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _openInApp,
            icon: const Icon(Icons.public),
            label: const Text('在 App 内打开（汉化浏览器）'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _openExternal,
            icon: const Icon(Icons.open_in_browser),
            label: const Text('用系统浏览器打开'),
          ),
          const SizedBox(height: 24),
          Card(
            color: c.surfaceContainerHighest,
            child: const Padding(
              padding: EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('快捷入口', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                SizedBox(height: 10),
                Text('· 内置浏览器支持多标签、历史记录、页内查找、桌面模式，界面已全量汉化'),
                SizedBox(height: 6),
                Text('· 输入网址后点「在 App 内打开」即可；也可以直接输关键词走默认搜索引擎'),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}