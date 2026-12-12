// 钱包页（2026-12-12 换代：kami → miaoda 官方模型）。
//
// 【结构】
//   1. 余额渐变卡：可用余额大字号（永久 + 限时）、累计 token、刷新 / 充值
//   2. 兑换码：输入框 + 立即兑换 → /official/api/redeem（后端注入统一 key）
//   3. 调用明细：最近每次调用的 token 数量 / 时间段 / 缓存 / 消耗金额
//   4. 说明卡
//
// 【缓存栏】
//   账号明细接口 account-api/v1/usage 不返回 cached_tokens（上游实测：
//   只有流式 SSE 的 usage 里才有），所以明细里缓存栏显示「—」；
//   等上游补字段后，UsageItem.cachedTokens 会自动读到，无需改 UI。
import 'package:flutter/material.dart';

import '../../data/backend_api.dart';
import '../../data/config_store.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class WalletPage extends StatefulWidget {
  const WalletPage({
    super.key,
    required this.api,
    required this.loggedIn,
    this.onBack,
    this.onOpenShop,
  });

  final WalletApi api;
  final bool loggedIn;
  final VoidCallback? onBack;

  /// 「前往商店购买」→ 外部浏览器。
  final VoidCallback? onOpenShop;

  @override
  State<WalletPage> createState() => _WalletPageState();
}

class _WalletPageState extends State<WalletPage> {
  double? _balance;
  double _bonus = 0;
  double _totalTokens = 0;
  String? _error;
  bool _loading = false;

  List<UsageItem> _usage = const [];
  bool _loadingUsage = false;

  final _cardCtrl = TextEditingController();
  bool _redeeming = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _load();
    _loadUsage();
  }

  @override
  void dispose() {
    _cardCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final w = await widget.api.wallet();
      if (!mounted) return;
      setState(() {
        _balance = w.balance;
        _bonus = w.bonus;
        _totalTokens = w.total;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ApiException ? e.message : '加载失败';
        _loading = false;
      });
    }
  }

  Future<void> _loadUsage() async {
    setState(() => _loadingUsage = true);
    try {
      final list = await widget.api.usage(limit: 50);
      if (!mounted) return;
      setState(() {
        _usage = list;
        _loadingUsage = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingUsage = false);
    }
  }

  Future<void> _redeem() async {
    final code = _cardCtrl.text.trim();
    if (code.isEmpty) {
      setState(() => _status = '请先输入兑换码');
      return;
    }
    setState(() {
      _redeeming = true;
      _status = null;
    });
    try {
      final w = await widget.api.redeem(code);
      if (!mounted) return;
      setState(() {
        _balance = w.balance;
        _status = '兑换成功，余额已更新';
        _cardCtrl.clear();
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _status = e is ApiException ? e.message : '兑换失败，请稍后再试';
      });
    } finally {
      if (mounted) setState(() => _redeeming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '钱包',
      subtitle: '官方模型按用量计费，余额实时扣减',
      onBack: widget.onBack ?? () => Navigator.of(context).maybePop(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // ---------------- 余额渐变卡 ----------------
          Container(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [AColors.accent, AColors.violet],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('可用余额（元）',
                    style: TextStyle(fontSize: 12, color: Colors.white70)),
                const SizedBox(height: 6),
                _loading
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : Text(
                        _balance == null
                            ? (_error ?? '…')
                            : _balance!.toStringAsFixed(4),
                        style: const TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                const SizedBox(height: 8),
                Text(
                  '限时额度 ¥${_bonus.toStringAsFixed(4)}'
                  '　·　累计消耗 ${_fmtInt(_totalTokens)} tokens',
                  style: TextStyle(fontSize: 11, color: Colors.white70),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _chip('刷新', () {
                      _load();
                      _loadUsage();
                    }),
                    const SizedBox(width: 8),
                    _chip('去充值', widget.onOpenShop),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          const QSectionTitle('充值'),
          QCard(
            onTap: widget.onOpenShop,
            child: Row(
              children: [
                Icon(Icons.shopping_cart_outlined, color: AColors.accent),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('前往充值页购买额度',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: AColors.ink)),
                      const SizedBox(height: 4),
                      Text(kOfficialRechargeUrl,
                          style: TextStyle(fontSize: 11, color: AColors.muted)),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          const QSectionTitle('兑换码'),
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _cardCtrl,
                  enabled: !_redeeming,
                  maxLines: 1,
                  style: TextStyle(fontSize: 14, color: AColors.ink),
                  decoration: InputDecoration(
                    hintText: '输入兑换码，如 VIP-XXXX-XXXX',
                    isDense: true,
                    filled: true,
                    fillColor: AColors.surfaceAlt,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                  ),
                ),
                const SizedBox(height: 12),
                QButton(
                  label: _redeeming ? '兑换中…' : '立即兑换',
                  pill: true,
                  loading: _redeeming,
                  enabled: !_redeeming,
                  onTap: _redeem,
                ),
                if (_status != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _status!,
                    style: TextStyle(
                      fontSize: 12,
                      color: _status!.contains('成功')
                          ? AColors.success
                          : AColors.danger,
                    ),
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 20),
          QSectionTitle(
            '调用明细',
            trailing: _loadingUsage
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : GestureDetector(
                    onTap: _loadUsage,
                    child: Icon(Icons.refresh, size: 16, color: AColors.accent),
                  ),
          ),
          if (_usage.isEmpty && !_loadingUsage)
            QCard(
              child: Text('暂无调用记录',
                  style: TextStyle(fontSize: 12, color: AColors.muted)),
            )
          else
            QCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (int i = 0; i < _usage.length; i++) ...[
                    _usageRow(_usage[i]),
                    if (i != _usage.length - 1)
                      Padding(
                        padding: const EdgeInsets.only(left: 14),
                        child: Container(height: 1, color: AColors.lineSoft),
                      ),
                  ],
                ],
              ),
            ),

          const SizedBox(height: 20),
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('说明',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AColors.inkSoft)),
                const SizedBox(height: 7),
                for (final t in const [
                  '文本模型统一计费：输入 ¥0.25/百万 token，输出 ¥0.50/百万 token',
                  '先扣限时额度，再扣永久余额；余额不足无法调用',
                  '缓存数量：明细接口暂未提供（流式对话内可见），显示 —',
                  '官方模型仅支持文本，不含图片/视频/音效生成',
                ])
                  Padding(
                    padding: const EdgeInsets.only(top: 7),
                    child: Text('· $t',
                        style: TextStyle(
                            fontSize: 12, color: AColors.muted, height: 1.4)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 单条调用明细：模型 + 时间 + 入/出/缓存 token + 消耗。
  Widget _usageRow(UsageItem u) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  u.model.isEmpty ? '未知模型' : u.model,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AColors.ink),
                ),
              ),
              Text('¥${u.costCny.toStringAsFixed(6)}',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AColors.accent)),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Text(_timeRange(u.createdAt),
                  style: TextStyle(fontSize: 10.5, color: AColors.muted)),
              const Spacer(),
              Text('入 ${_fmtInt(u.promptTokens.toDouble())}',
                  style: TextStyle(fontSize: 10.5, color: AColors.inkSoft)),
              const SizedBox(width: 8),
              Text('出 ${_fmtInt(u.completionTokens.toDouble())}',
                  style: TextStyle(fontSize: 10.5, color: AColors.inkSoft)),
              const SizedBox(width: 8),
              Text(
                  '缓存 ${u.cachedTokens == null ? '—' : _fmtInt(u.cachedTokens!.toDouble())}',
                  style: TextStyle(fontSize: 10.5, color: AColors.muted)),
            ],
          ),
        ],
      ),
    );
  }

  /// 把 ISO 时间显示成 HH:mm:ss（同一天）或 MM-DD HH:mm。
  String _timeRange(String iso) {
    if (iso.isEmpty) return '时间未知';
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    final now = DateTime.now();
    final sameDay =
        dt.year == now.year && dt.month == now.month && dt.day == now.day;
    final p = (int v) => v.toString().padLeft(2, '0');
    if (sameDay) return '${p(dt.hour)}:${p(dt.minute)}:${p(dt.second)}';
    return '${p(dt.month)}-${p(dt.day)} ${p(dt.hour)}:${p(dt.minute)}';
  }

  String _fmtInt(double v) {
    if (v >= 1000000) return '${(v / 1000000).toStringAsFixed(1)}M';
    if (v >= 1000) return '${(v / 1000).toStringAsFixed(1)}K';
    return v.round().toString();
  }

  Widget _chip(String label, VoidCallback? onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(label,
            style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Colors.white)),
      ),
    );
  }
}