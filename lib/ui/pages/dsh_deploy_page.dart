// 部署服务页 —— DeepSeek Harness（dsh 0.3.0）部署入口。
//
// 【分工】与「下载环境」并列：
//   · 下载环境：装工具链，装完即完事
//   · 部署服务：长期运行、可访问的服务（dsh 常驻 web + 端口 3080）
//
// 【浏览器】dsh Web UI 用 browser_webview 的 EnhancedInAppBrowser 打开：
//   传带 token 的启动链接 → 内核自动跟随 303 下发 Set-Cookie → 200。
//   不用手动注入 cookie（离屏 MethodChannel 那套才需要）。
import 'package:browser_webview/browser_webview.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../ai/dsh_service.dart';
import '../design/q_design.dart';

class DshDeployPage extends StatefulWidget {
  const DshDeployPage({super.key, required this.onBack});
  final VoidCallback onBack;

  @override
  State<DshDeployPage> createState() => _DshDeployPageState();
}

class _DshDeployPageState extends State<DshDeployPage> {
  DshStatus _status = const DshStatus(
      installed: false, running: false, port: 3080, url: '', message: '检查中…');
  bool _busy = false;
  int _progress = 0;
  String _progressMsg = '';
  final List<String> _logs = [];
  final ScrollController _logScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    DshService.setLogListener(_onLog);
    _logs.addAll(DshService.recentLog());
    _refresh();
  }

  @override
  void dispose() {
    DshService.setLogListener(null);
    _logScroll.dispose();
    super.dispose();
  }

  void _onLog(String line) {
    if (!mounted) return;
    setState(() => _logs.add(line));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_logScroll.hasClients) {
        _logScroll.animateTo(_logScroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _refresh() async {
    final s = await DshService.status();
    if (mounted) setState(() => _status = s);
  }

  Future<void> _action() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!_status.installed) {
        final ok = await DshService.install((pct, msg) {
          if (mounted) setState(() { _progress = pct; _progressMsg = msg; });
        });
        if (!ok) return;
      }
      if (!(await DshService.status()).running) {
        await DshService.start();
      }
      // 等就绪（dsh 首次冷启动 30~40s，给足 120s）
      final deadline = DateTime.now().add(const Duration(seconds: 120));
      while (DateTime.now().isBefore(deadline)) {
        final s = await DshService.status();
        if (s.running) {
          if (mounted) setState(() { _status = s; _busy = false; _progress = 0; });
          await _openBrowser();
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      await _refresh();
    } finally {
      if (mounted) setState(() { _busy = false; _progress = 0; });
    }
  }

  Future<void> _openBrowser() async {
    final url = DshService.tokenUrl() ?? _status.url;
    if (url.isEmpty) return;
    await EnhancedInAppBrowser.open(
      context,
      url,
      title: 'DeepSeek Harness',
      showProgressBar: true,
      enableRefresh: true,
      enableBackForward: true,
    );
  }

  /// 外部浏览器打开：必须用带 token 的启动链接（系统浏览器是独立 cookie 容器，
  /// 直接开干净 URL 会 401；带 token 走 303 自动下发 cookie）。
  Future<void> _openExternal() async {
    final url = DshService.tokenUrl() ?? _status.url;
    if (url.isEmpty) return;
    final uri = Uri.parse(url);
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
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

  Future<void> _stop() async {
    DshService.stop();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: widget.onBack),
        title: const Text('部署服务'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _card(c),
          const SizedBox(height: 18),
          _logPanel(c),
          const SizedBox(height: 18),
          _notes(c),
        ],
      ),
    );
  }

  Widget _card(ColorScheme c) {
    final running = _status.running;
    final btn = _busy
        ? '处理中…'
        : !_status.installed
            ? '下载并运行'
            : !running
                ? '启动服务'
                : '打开';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(running ? Icons.play_circle_fill : Icons.dns_outlined,
                color: running ? c.primary : c.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('DeepSeek Harness',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text(_status.message, style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
            ])),
          ]),
          if (_progress > 0 && _progress < 100) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: _progress / 100),
            const SizedBox(height: 4),
            Text(_progressMsg, style: TextStyle(fontSize: 11, color: c.onSurfaceVariant)),
          ],
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            FilledButton(
              onPressed: _busy ? null : () async {
                if (running) { await _openBrowser(); } else { await _action(); }
              },
              child: Text(btn),
            ),
            if (running)
              OutlinedButton.icon(
                onPressed: _stop,
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('停止'),
              ),
            if (running)
              TextButton.icon(
                onPressed: () async {
                  final u = DshService.tokenUrl();
                  if (u != null) await Clipboard.setData(ClipboardData(text: u));
                },
                icon: const Icon(Icons.copy),
                label: const Text('复制链接'),
              ),
            if (running)
              TextButton.icon(
                onPressed: _openExternal,
                icon: const Icon(Icons.open_in_browser),
                label: const Text('外部'),
              ),
          ]),
        ]),
      ),
    );
  }

  Widget _logPanel(ColorScheme c) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text('实时日志', style: TextStyle(fontWeight: FontWeight.w600, color: c.onSurface)),
        const Spacer(),
        TextButton(onPressed: () => DshService.clearLog(), child: const Text('清空')),
      ]),
      Container(
        decoration: BoxDecoration(
          color: const Color(0xFF0D1117),
          borderRadius: BorderRadius.circular(12),
        ),
        constraints: const BoxConstraints(minHeight: 120, maxHeight: 280),
        child: ListView.builder(
          controller: _logScroll,
          padding: const EdgeInsets.all(12),
          itemCount: _logs.isEmpty ? 1 : _logs.length,
          itemBuilder: (context, i) {
            final text = _logs.isEmpty ? '（部署服务运行后显示实时输出）' : _logs[i];
            return SelectableText(
              text,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 11,
                height: 1.5,
                color: _logColor(text),
              ),
            );
          },
        ),
      ),
    ]);
  }

  Color _logColor(String line) {
    final l = line.toLowerCase();
    if (l.contains('error') || l.contains('fail') || l.contains('exception') ||
        l.contains('cannot') || l.contains('not found')) return const Color(0xFFFF7B72);
    if (l.contains('warn')) return const Color(0xFFD29922);
    if (l.contains('ready') || l.contains('running') || l.contains('success')) return const Color(0xFF3FB950);
    return const Color(0xFF8B949E);
  }

  Widget _notes(ColorScheme c) {
    return Card(
      color: c.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
          _Note('部署服务与「下载环境」分开：前者跑长期服务，后者装工具链'),
          SizedBox(height: 8),
          _Note('dsh 只监听 127.0.0.1:3080，局域网访问不到'),
          SizedBox(height: 8),
          _Note('新版本 dsh 0.3.0-rc.4，内置命令执行与 CUA 能力'),
        ]),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text('· ', style: TextStyle(fontSize: 13)),
      Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5, height: 1.5))),
    ],
  );
}