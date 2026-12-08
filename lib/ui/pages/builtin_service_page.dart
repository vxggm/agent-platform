// 内置服务页 —— WorkBuddy 签到 / 余额 / 最近使用 / 倍率。（2026-12-09）
// 纯 Dart 服务，token 用户自填、本地存储，不硬编码。
library;

import 'package:flutter/material.dart';

import '../../service/workbuddy_service.dart';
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
  bool _intl = false;
  bool _busy = false;
  String _status = '';
  String? _lastCheckin;
  List<Map<String, dynamic>> _recent = const [];
  Map<String, dynamic>? _balance;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final svc = WorkbuddyService.instance;
    _tokenCtrl.text = await svc.getToken();
    final configured = await svc.isConfigured();
    final intl = await svc.isIntl();
    final last = await svc.lastCheckin();
    final recent = await svc.recentWithMultiplier();
    if (!mounted) return;
    setState(() {
      _configured = configured;
      _intl = intl;
      _lastCheckin = last;
      _recent = recent;
    });
  }

  Future<void> _save() async {
    final svc = WorkbuddyService.instance;
    await svc.setToken(_tokenCtrl.text);
    await svc.setIntl(_intl);
    await _load();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已保存（token 仅存本机）')));
    }
  }

  Future<void> _doCheckin() async {
    setState(() {
      _busy = true;
      _status = '签到中…';
    });
    final r = await WorkbuddyService.instance.checkin();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = r.message;
    });
    await _load();
  }

  Future<void> _doBalance() async {
    setState(() {
      _busy = true;
      _status = '查询中…';
    });
    final r = await WorkbuddyService.instance.balance();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = r.message;
      if (r.ok) _balance = r.data;
    });
  }

  @override
  void dispose() {
    _tokenCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '内置服务',
      subtitle: 'WorkBuddy · 签到 / 用量 / 倍率',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
            QSpace.page, 0, QSpace.page, QSpace.xxl),
        children: [
          const QSectionTitle('账号凭证'),
          QCard(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _tokenCtrl,
                obscureText: true,
                maxLines: 3,
                style: TextStyle(fontSize: 12, color: AColors.ink),
                decoration: InputDecoration(
                  labelText: 'WorkBuddy Access Token',
                  hintText: '粘贴你的 token（仅存本机 SharedPreferences）',
                  hintStyle: TextStyle(color: AColors.faint),
                ),
              ),
              const SizedBox(height: QSpace.md),
              Row(children: [
                Expanded(child: Text('区域：${_intl ? '国际版' : '国内版'}',
                    style: TextStyle(fontSize: 13, color: AColors.ink))),
                Switch(value: _intl, onChanged: (v) => setState(() => _intl = v)),
              ]),
              const SizedBox(height: QSpace.sm),
              FilledButton.icon(
                onPressed: _save,
                icon: const Icon(Icons.save_outlined, size: 16),
                label: const Text('保存凭证'),
              ),
            ],
          )),
          const SizedBox(height: QSpace.lg),
          const QSectionTitle('签到与积分'),
          QCard(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(spacing: QSpace.sm, runSpacing: QSpace.sm, children: [
                _chip(_configured ? '已配置 token' : '未配置 token',
                    color: _configured ? AColors.success : AColors.amber),
                _chip(_lastCheckin == null ? '今日未签到' : '上次签到 $_lastCheckin',
                    color: AColors.accent),
              ]),
              const SizedBox(height: QSpace.md),
              Row(children: [
                Expanded(child: FilledButton.icon(
                  onPressed: _busy ? null : _doCheckin,
                  icon: const Icon(Icons.check_circle_outline, size: 16),
                  label: const Text('立即签到'),
                )),
                const SizedBox(width: QSpace.sm),
                Expanded(child: OutlinedButton.icon(
                  onPressed: _busy ? null : _doBalance,
                  icon: const Icon(Icons.account_balance_wallet_outlined, size: 16),
                  label: const Text('查积分'),
                )),
              ]),
              if (_status.isNotEmpty) ...[
                const SizedBox(height: QSpace.sm),
                Text(_status, style: TextStyle(fontSize: 12, color: AColors.muted)),
              ],
              if (_balance != null) ...[
                const SizedBox(height: QSpace.sm),
                SelectableText(_balance.toString(),
                    style: TextStyle(fontSize: 11, color: AColors.inkSoft)),
              ],
            ],
          )),
          const SizedBox(height: QSpace.lg),
          const QSectionTitle('最近使用与倍率'),
          QCard(child: _recent.isEmpty
              ? Text('暂无用量记录。每次对话完成后会自动记录 usage 与倍率。',
                  style: TextStyle(fontSize: 13, color: AColors.muted))
              : Column(children: [
                  for (final m in _recent)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(children: [
                        Expanded(child: Text('${m['model']}',
                            style: TextStyle(fontSize: 13, color: AColors.ink))),
                        Text('${m['calls']} 次 · ${m['tokens']} tok · '
                            '${(m['credit'] as num).toStringAsFixed(1)} 积分 · '
                            '×${(m['multiplierPerK'] as num).toStringAsFixed(3)}/K',
                            style: TextStyle(fontSize: 11, color: AColors.muted)),
                      ]),
                    ),
                ])),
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
        child: Text(text,
            style: TextStyle(fontSize: 11, color: color ?? AColors.muted)),
      );
}