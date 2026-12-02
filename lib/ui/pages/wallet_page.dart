// 钱包与卡密页 —— 照一代 WalletActivity 全套移植。
//
// 【一代页面结构（WalletActivity.kt）】
//   1. 余额渐变卡（Accent→Violet）：余额大字号 + 「新注册用户赠送 ¥0.25 体验金」
//   2. 购买卡密：卡片点击 → 跳系统浏览器（SHOP_URL = ds.xiaoman.top/liebiao/…）
//   3. 兑换卡密：输入框（提示格式 KM10-XXXXXXXXXX-XXXX）+ 「立即兑换」
//      → POST /kami/api/redeem {card, token}（token 只走 body，不读 Authorization 头）
//   4. 说明卡：面值即到账、一卡一次不可退、官方模型按 token 计费
//
// 【为什么必须独立一页而不是跳浏览器】
//   兑换卡密是 App 内动作：要输入框、要调 /kami/api/redeem、要刷新余额。
//   之前把 onOpenWallet 直接指到 _openShop() —— 结果就是设置页点钱包
//   跳一个不存在的 /shop 404，且没有兑换能力。一代从来没这么做过。
import 'package:flutter/material.dart';

import '../../data/backend_api.dart';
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

  /// 「前往商店购买」→ 外部浏览器（一代 WalletActivity:35 同款行为）。
  final VoidCallback? onOpenShop;

  @override
  State<WalletPage> createState() => _WalletPageState();
}

class _WalletPageState extends State<WalletPage> {
  double? _balance;
  String? _error;
  bool _loading = false;

  final _cardCtrl = TextEditingController();
  bool _redeeming = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cardCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!widget.loggedIn) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final w = await widget.api.wallet();
      if (!mounted) return;
      setState(() {
        _balance = w.balance;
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

  Future<void> _redeem() async {
    final card = _cardCtrl.text.trim();
    if (card.isEmpty) {
      setState(() => _status = '请先粘贴卡密');
      return;
    }
    if (!widget.loggedIn) {
      setState(() => _status = '请先登录');
      return;
    }
    setState(() {
      _redeeming = true;
      _status = null;
    });
    try {
      final w = await widget.api.redeem(card);
      if (!mounted) return;
      setState(() {
        _balance = w.balance;
        _status = '兑换成功，余额已更新';
        _cardCtrl.clear();
      });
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
      title: '钱包与卡密',
      subtitle: '官方模型按用量计费，余额实时扣减',
      onBack: widget.onBack ?? () => Navigator.of(context).maybePop(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          // ---------------- 余额渐变卡 ----------------
          Container(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [AColors.accent, AColors.violet],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '钱包余额（元）',
                  style: TextStyle(fontSize: 12, color: Colors.white70),
                ),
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
                            ? (widget.loggedIn ? (_error ?? '…') : '未登录')
                            : _balance!.toStringAsFixed(2),
                        style: const TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                const SizedBox(height: 8),
                Text(
                  '新注册用户赠送 ¥0.25 体验金 · 官方模型计费从此余额扣除',
                  style: TextStyle(fontSize: 11, color: Colors.white70),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _chip('刷新', _load),
                    const SizedBox(width: 8),
                    _chip('去充值', widget.onOpenShop),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          const QSectionTitle('购买卡密'),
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
                      Text(
                        '前往商店购买',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '购买「Agent API 激活码」后，将卡密粘贴到下方兑换',
                        style: TextStyle(fontSize: 12, color: AColors.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          const QSectionTitle('兑换卡密'),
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
                    hintText: '粘贴卡密，如 KM10-XXXXXXXXXX-XXXX',
                    isDense: true,
                    filled: true,
                    fillColor: AColors.surfaceAlt,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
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
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '说明',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AColors.inkSoft,
                  ),
                ),
                const SizedBox(height: 7),
                for (final t in const [
                  '卡密面值即到账金额，一卡一次，兑换后不可退',
                  '官方模型按 token 用量计费（分/百万级单价），余额不足时将无法调用',
                  '对话页选择「官方模型」配置即可使用',
                ])
                  Padding(
                    padding: const EdgeInsets.only(top: 7),
                    child: Text(
                      '· $t',
                      style: TextStyle(fontSize: 12, color: AColors.muted, height: 1.4),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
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
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}