// 内置服务页 —— WorkBuddy 官方登录 / 本地反代网关 / 模型列表 / 签到 / 用量。
// 全 Dart 进程内实现，零外部二进制、零子进程。token 本地存储。
library;

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../service/workbuddy_service.dart';
import '../../service/local_gateway.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class BuiltinServicePage extends StatefulWidget {
  const BuiltinServicePage({super.key, this.onBack});
  final VoidCallback? onBack;
  @override
  State<BuiltinServicePage> createState() => _BuiltinServicePageState();
}

class _BuiltinServicePageState extends State<BuiltinServicePage> {
  final _tokenCtrl = TextEditingController();
  bool _configured = false;
  bool _busy = false;
  String _status = '';
  List<Map<String, dynamic>> _models = const [];
  bool _gatewayOn = LocalGateway.instance.isRunning;
  int _gatewayPort = 8788;
  Timer? _pollTimer;
  String? _loginState;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final svc = WorkbuddyService.instance;
    _tokenCtrl.text = await svc.getToken();
    if (!mounted) return;
    setState(() {
      _configured = _tokenCtrl.text.isNotEmpty;
      _gatewayOn = LocalGateway.instance.isRunning;
    });
  }

  Future<void> _saveToken() async {
    await WorkbuddyService.instance.setToken(_tokenCtrl.text);
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('token 已保存（仅存本机）')));
    }
  }

  /// 官方登录：POST /v2/plugin/auth/state → authUrl 打开浏览器 → 轮询 token。
  Future<void> _login() async {
    setState(() {
      _busy = true;
      _status = '发起官方登录…';
    });
    final r = await WorkbuddyService.instance.loginStart();
    if (!r.ok || r.data == null) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = r.message;
      });
      return;
    }
    final authUrl = '${r.data!['authUrl']}';
    _loginState = '${r.data!['state']}';
    try {
      await launchUrl(Uri.parse(authUrl), mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = '已在浏览器打开登录页，登录中请稍候…';
    });
    // 每 3 秒轮询一次，最多 2 分钟
    var ticks = 0;
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (t) async {
      ticks++;
      if (ticks > 40 || !mounted) {
        t.cancel();
        return;
      }
      final p = await WorkbuddyService.instance.loginPoll(state: _loginState);
      if (!mounted) return;
      if (p.message == 'pending') return;
      t.cancel();
      setState(() {
        _status = p.message;
        _configured = p.ok;
      });
      if (p.ok) await _load();
    });
  }

  Future<void> _checkin() async {
    setState(() {
      _busy = true;
      _status = '签到中…';
    });
    final r = await WorkbuddyService.instance.checkin();
    if (mounted) setState(() {
      _busy = false;
      _status = r.message;
    });
  }

  Future<void> _loadModels() async {
    setState(() {
      _busy = true;
      _status = '加载模型列表…';
    });
    final r = await WorkbuddyService.instance.models();
    final data = r.data;
    final rawList = (data != null && data['data'] is List) ? data['data'] as List : null;
    final list = rawList != null
        ? rawList.whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e)).toList()
        : <Map<String, dynamic>>[];
    if (mounted) setState(() {
      _busy = false;
      _status = '${r.message}（${list.length} 个模型）';
      _models = list;
    });
  }

  Future<void> _toggleGateway() async {
    if (_gatewayOn) {
      await LocalGateway.instance.stop();
      if (mounted) setState(() {
        _gatewayOn = false;
        _status = '网关已停止';
      });
    } else {
      final r = await LocalGateway.instance.start(port: _gatewayPort);
      if (mounted) setState(() {
        _gatewayOn = r.running;
        _status = r.running
            ? '网关已启动：http://127.0.0.1:$_gatewayPort/v1'
            : '网关启动失败：${r.error}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '内置服务',
      subtitle: '官方登录 · 本地网关 · 模型 · 签到',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(QSpace.page, 0, QSpace.page, QSpace.xxl),
        children: [
          const QSectionTitle('官方登录（推荐）'),
          QCard(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('走 WorkBuddy 官方 authorize 登录，浏览器完成后自动拿 token 入库。',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              const SizedBox(height: QSpace.md),
              FilledButton.icon(
                onPressed: _busy ? null : _login,
                icon: const Icon(Icons.login, size: 16),
                label: const Text('打开官方登录页'),
              ),
              const SizedBox(height: QSpace.sm),
              TextField(
                controller: _tokenCtrl,
                obscureText: true,
                maxLines: 2,
                style: TextStyle(fontSize: 12, color: AColors.ink),
                decoration: InputDecoration(
                  labelText: '或手动粘贴 Access Token',
                  hintStyle: TextStyle(color: AColors.faint),
                ),
              ),
              const SizedBox(height: QSpace.sm),
              OutlinedButton.icon(
                onPressed: _saveToken,
                icon: const Icon(Icons.save_outlined, size: 15),
                label: const Text('保存 token'),
              ),
              if (_status.isNotEmpty) ...[
                const SizedBox(height: QSpace.sm),
                Text(_status, style: TextStyle(fontSize: 12, color: AColors.muted)),
              ],
              Wrap(spacing: QSpace.sm, children: [
                _chip(_configured ? '已登录' : '未登录',
                    color: _configured ? AColors.success : AColors.amber),
              ]),
            ],
          )),
          const SizedBox(height: QSpace.lg),

          const QSectionTitle('本地反代网关（进程内）'),
          QCard(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('App 内嵌 HttpServer，零外部程序。客户端填 Base URL：http://127.0.0.1:$_gatewayPort/v1',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              const SizedBox(height: QSpace.md),
              Row(children: [
                Expanded(child: DropdownButton<int>(
                  value: _gatewayPort,
                  items: [8788, 8989, 9123].map((p) =>
                      DropdownMenuItem(value: p, child: Text('端口 $p'))).toList(),
                  onChanged: _gatewayOn ? null : (v) =>
                      setState(() => _gatewayPort = v ?? 8788),
                )),
                FilledButton.icon(
                  onPressed: _toggleGateway,
                  icon: Icon(_gatewayOn ? Icons.stop : Icons.play_arrow, size: 16),
                  label: Text(_gatewayOn ? '停止' : '启动'),
                ),
              ]),
              Wrap(spacing: QSpace.sm, children: [
                _chip(_gatewayOn ? '运行中' : '未启动',
                    color: _gatewayOn ? AColors.success : AColors.faint),
              ]),
            ],
          )),
          const SizedBox(height: QSpace.lg),

          const QSectionTitle('模型列表'),
          QCard(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : _loadModels,
                icon: const Icon(Icons.list_alt, size: 15),
                label: const Text('刷新 /v1/models'),
              ),
              if (_models.isNotEmpty) ...[
                const SizedBox(height: QSpace.sm),
                ..._models.map((m) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text('· ${m['id']}  (${m['owned_by'] ?? ''})',
                      style: TextStyle(fontSize: 12, color: AColors.ink)),
                )),
              ],
            ],
          )),
          const SizedBox(height: QSpace.lg),

          const QSectionTitle('签到与积分'),
          QCard(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : _checkin,
                icon: const Icon(Icons.check_circle_outline, size: 16),
                label: const Text('立即签到'),
              ),
            ],
          )),
          const SizedBox(height: QSpace.lg),

          const QSectionTitle('最近使用与倍率'),
          QCard(child: Text('本地记录每次对话的 usage 与倍率，自动累计。',
              style: TextStyle(fontSize: 13, color: AColors.muted))),
        ],
      ),
    );
  }

  Widget _chip(String text, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: (color ?? AColors.muted).withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(text, style: TextStyle(fontSize: 11, color: color ?? AColors.muted)),
      );
}