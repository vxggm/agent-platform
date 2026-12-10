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
  static const _tabs = ['登录', '网关', '模型', '签到', '用量'];
  int _tab = 0;

  final _tokenCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();
  bool _configured = false;
  bool _busy = false;
  String _status = '';
  List<Map<String, dynamic>> _models = const [];

  // 网关
  bool _gatewayOn = LocalGateway.instance.isRunning;
  int _gatewayPort = 8788;

  // 签到 / 用量
  String _checkinInfo = '';
  Map<String, dynamic>? _balance;
  String _balanceMsg = '';
  List<Map<String, dynamic>> _multipliers = const [];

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
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final svc = WorkbuddyService.instance;
    _tokenCtrl.text = await svc.getToken();
    _apiKeyCtrl.text = await svc.getGatewayApiKey();
    final last = await svc.lastCheckin();
    if (!mounted) return;
    setState(() {
      _configured = _tokenCtrl.text.isNotEmpty;
      _gatewayOn = LocalGateway.instance.isRunning;
      if (last != null && last.isNotEmpty) {
        _checkinInfo = '上次签到：${_fmtTime(last)}';
      }
    });
    await _loadMultipliers();
  }

  Future<void> _loadMultipliers() async {
    final list = await WorkbuddyService.instance.recentWithMultiplier();
    if (mounted) setState(() => _multipliers = list);
  }

  String _fmtTime(String iso) {
    final t = DateTime.tryParse(iso);
    if (t == null) return iso;
    final local = t.toLocal();
    return '${local.month}/${local.day} ${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }

  String _fmtNum(num v) {
    if (v >= 10000) return '${(v / 10000).toStringAsFixed(2)}万';
    return v.toStringAsFixed(v is double ? 2 : 0);
  }

  Future<void> _saveToken() async {
    await WorkbuddyService.instance.setToken(_tokenCtrl.text);
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('token 已保存（仅存本机）')));
    }
  }

  Future<void> _saveApiKey() async {
    await WorkbuddyService.instance.setGatewayApiKey(_apiKeyCtrl.text);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('网关 API Key 已保存（仅存本机）')));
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
      _checkinInfo = r.message;
    });
  }

  Future<void> _queryBalance() async {
    setState(() {
      _busy = true;
      _balanceMsg = '查询中…';
    });
    final r = await WorkbuddyService.instance.balance();
    if (mounted) setState(() {
      _busy = false;
      _balance = r.data;
      _balanceMsg = r.message;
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
      final key = _apiKeyCtrl.text.trim();
      final r = await LocalGateway.instance.start(
          port: _gatewayPort, apiKey: key.isEmpty ? null : key);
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
      subtitle: '官方登录 · 本地网关 · 模型 · 签到 · 用量',
      onBack: widget.onBack,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
                QSpace.page, QSpace.sm, QSpace.page, QSpace.xs),
            child: QSegmented(
              items: _tabs,
              index: _tab,
              onChanged: (i) => setState(() => _tab = i),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                  QSpace.page, QSpace.md, QSpace.page, QSpace.xxl),
              children: [
                switch (_tab) {
                  0 => _loginTab(),
                  1 => _gatewayTab(),
                  2 => _modelsTab(),
                  3 => _checkinTab(),
                  _ => _usageTab(),
                },
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------- 登录 ----------------
  Widget _loginTab() {
    return QCard(child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QSectionTitle('官方登录（推荐）'),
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
    ));
  }

  // ---------------- 网关 ----------------
  Widget _gatewayTab() {
    return QCard(child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QSectionTitle('本地反代网关（进程内）'),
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
        const SizedBox(height: QSpace.md),
        TextField(
          controller: _apiKeyCtrl,
          obscureText: true,
          style: TextStyle(fontSize: 12, color: AColors.ink),
          decoration: InputDecoration(
            labelText: '网关 API Key（客户端需带 Bearer，留空=不校验）',
            hintStyle: TextStyle(color: AColors.faint),
          ),
        ),
        const SizedBox(height: QSpace.sm),
        OutlinedButton.icon(
          onPressed: _gatewayOn ? null : _saveApiKey,
          icon: const Icon(Icons.key_outlined, size: 15),
          label: const Text('保存 API Key'),
        ),
        const SizedBox(height: QSpace.sm),
        Wrap(spacing: QSpace.sm, children: [
          _chip(_gatewayOn ? '运行中' : '未启动',
              color: _gatewayOn ? AColors.success : AColors.faint),
        ]),
        if (_status.isNotEmpty) ...[
          const SizedBox(height: QSpace.sm),
          Text(_status, style: TextStyle(fontSize: 12, color: AColors.muted)),
        ],
      ],
    ));
  }

  // ---------------- 模型 ----------------
  Widget _modelsTab() {
    return QCard(child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QSectionTitle('模型列表'),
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
        if (_status.isNotEmpty) ...[
          const SizedBox(height: QSpace.sm),
          Text(_status, style: TextStyle(fontSize: 12, color: AColors.muted)),
        ],
      ],
    ));
  }

  // ---------------- 签到 ----------------
  Widget _checkinTab() {
    return QCard(child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QSectionTitle('签到与积分'),
        FilledButton.icon(
          onPressed: _busy ? null : _checkin,
          icon: const Icon(Icons.check_circle_outline, size: 16),
          label: const Text('立即签到'),
        ),
        const SizedBox(height: QSpace.sm),
        if (_checkinInfo.isNotEmpty)
          Text(_checkinInfo, style: TextStyle(fontSize: 12, color: AColors.muted)),
        if (_status.isNotEmpty)
          Text(_status, style: TextStyle(fontSize: 12, color: AColors.muted)),
      ],
    ));
  }

  // ---------------- 用量 / 倍率 / 余额 ----------------
  Widget _usageTab() {
    final bal = _balance;
    final num? balance = _pickNum(bal, ['balance', 'credit', 'remaining', 'credits']);
    final num? todayUsed = _pickNum(bal, ['todayUsed', 'usedToday', 'today_usage', 'dayUsed']);
    final num? quota = _pickNum(bal, ['quota', 'total', 'limit', 'totalQuota']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QCard(child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const QSectionTitle('积分额度'),
            OutlinedButton.icon(
              onPressed: _busy ? null : _queryBalance,
              icon: const Icon(Icons.account_balance_wallet_outlined, size: 15),
              label: const Text('立即查询余额'),
            ),
            const SizedBox(height: QSpace.sm),
            if (balance != null)
              Text('余额：${_fmtNum(balance)}',
                  style: TextStyle(fontSize: 14, color: AColors.ink, fontWeight: FontWeight.w600)),
            if (todayUsed != null)
              Text('今日用量：${_fmtNum(todayUsed)}',
                  style: TextStyle(fontSize: 13, color: AColors.inkSoft)),
            if (quota != null)
              Text('额度：${_fmtNum(quota)}',
                  style: TextStyle(fontSize: 13, color: AColors.inkSoft)),
            if (balance == null && todayUsed == null && quota == null && bal != null)
              Text('$bal', style: TextStyle(fontSize: 11, color: AColors.muted)),
            if (_balanceMsg.isNotEmpty)
              Text(_balanceMsg, style: TextStyle(fontSize: 12, color: AColors.muted)),
          ],
        )),
        const SizedBox(height: QSpace.lg),
        QCard(child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const QSectionTitle('最近使用与倍率'),
            if (_multipliers.isEmpty)
              Text('本地记录每次对话的 usage 与倍率，自动累计；暂无记录。',
                  style: TextStyle(fontSize: 13, color: AColors.muted))
            else
              Table(
                columnWidths: const {
                  0: FlexColumnWidth(2),
                  1: FlexColumnWidth(1),
                  2: FlexColumnWidth(1.4),
                  3: FlexColumnWidth(1.4),
                },
                children: [
                  TableRow(children: [
                    _th('模型'), _th('次数'), _th('tokens'), _th('倍率/K'),
                  ]),
                  ..._multipliers.map((m) => TableRow(children: [
                    Text('${m['model']}', style: TextStyle(fontSize: 11, color: AColors.ink)),
                    Text('${m['calls']}', style: TextStyle(fontSize: 11, color: AColors.inkSoft)),
                    Text(_fmtNum((m['tokens'] as num?) ?? 0),
                        style: TextStyle(fontSize: 11, color: AColors.inkSoft)),
                    Text(((m['multiplierPerK'] as num?) ?? 0).toStringAsFixed(3),
                        style: TextStyle(fontSize: 11, color: AColors.amber)),
                  ])),
                ],
              ),
          ],
        )),
      ],
    );
  }

  num? _pickNum(Map<String, dynamic>? m, List<String> keys) {
    if (m == null) return null;
    for (final k in keys) {
      final v = m[k];
      if (v is num) return v;
      if (v is String) return num.tryParse(v);
    }
    return null;
  }

  Widget _th(String s) => Padding(
        padding: const EdgeInsets.only(bottom: QSpace.sm),
        child: Text(s,
            style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.w600, color: AColors.muted)),
      );

  Widget _chip(String text, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: (color ?? AColors.muted).withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child:
            Text(text, style: TextStyle(fontSize: 11, color: color ?? AColors.muted)),
      );
}