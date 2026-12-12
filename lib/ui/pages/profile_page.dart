// 个人页（PROFILE）—— 按一代 ProfileActivity.kt / UserStore.kt / WalletStore.kt 重写。
//
// 【为什么重写】
//   上一版凭空编了 userEmail / joinedLabel(注册时间) / sessionCount /
//   messageCount / usedDays，还调了不存在的 me()。一代后端**不返回**这些。
//
// 【一代真实接口（逐字核对源码）】
//   账号 UserStore.kt:
//     POST /api/send_code.php      {email}
//     POST /api/register.php       {username,email,code,password} → data{token,username}
//     POST /api/login.php          {username,password}            → data{token,username}
//     POST /api/heartbeat.php      Bearer + body token            → data{active_count}
//     POST /api/reset_password.php {action:send|reset, email, code, password}
//   钱包 WalletStore.kt:
//     GET  /kami/api/wallet        Bearer token → data{balance,total}
//     POST /kami/api/redeem        {card, token} → data{denom,balance}
//
//   所以本页能显示的真实数据只有：username、登录态、active_count、
//   钱包 balance/total。余额是真接口，不是编的。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class ProfilePage extends StatelessWidget {
  const ProfilePage({
    super.key,
    this.onBack,
    this.loggedIn = false,

    /// 用户名（一代只存 username，没有邮箱）。
    this.userName,

    /// 心跳在线人数（/api/heartbeat.php → data.active_count）。
    this.activeCount,

    /// 心跳错误文本（token 失效 / 网络异常）。
    this.heartbeatError,

    /// 钱包余额（/kami/api/wallet → data.balance）。
    this.balance,

    /// 累计充值（/kami/api/wallet → data.total）。
    this.totalTopUp,

    /// 钱包加载错误。
    this.walletError,
    this.onLogin,
    this.onRegister,
    this.onLogout,
    this.onOpenWallet,
    this.onOpenMarket,
    this.onOpenForum,
    this.onRefresh,
    this.avatarUrl,
    this.onUploadAvatar,
  });

  final VoidCallback? onBack;
  final bool loggedIn;
  final String? userName;
  final String? activeCount;
  final String? heartbeatError;
  final double? balance;
  final double? totalTopUp;
  final String? walletError;

  final VoidCallback? onLogin;
  final VoidCallback? onRegister;
  final VoidCallback? onLogout;
  final VoidCallback? onOpenWallet;
  final VoidCallback? onOpenMarket;
  final VoidCallback? onOpenForum;
  final VoidCallback? onRefresh;

  /// 头像 URL（支持 gif/webp 动图）。
  final String? avatarUrl;

  /// 点击头像上传（main 处理选图+上传+刷新，支持动图）。
  final VoidCallback? onUploadAvatar;

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '个人中心',
      subtitle: loggedIn ? '账号信息与快捷入口' : '登录后使用论坛与钱包',
      onBack: onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _header(),
          const SizedBox(height: 18),
          if (loggedIn) ...[
            _walletCard(),
            const SizedBox(height: 20),
            const QSectionTitle('我的'),
            QSettingRow(
              icon: Icons.account_balance_wallet_outlined,
              iconColor: AColors.success,
              title: '钱包与卡密',
              subtitle: '余额查询、卡密兑换与购买',
              showArrow: true,
              onTap: onOpenWallet,
            ),
            const SizedBox(height: 8),
            QSettingRow(
              icon: Icons.storefront_outlined,
              iconColor: AColors.accent,
              title: '应用市场',
              subtitle: '浏览下载 AI 构建的应用，或发布你的作品',
              showArrow: true,
              onTap: onOpenMarket,
            ),
            const SizedBox(height: 8),
            QSettingRow(
              icon: Icons.forum_outlined,
              iconColor: AColors.violet,
              title: '论坛',
              subtitle: '板块、帖子与回复',
              showArrow: true,
              onTap: onOpenForum,
            ),
            const SizedBox(height: 22),
            QButton(
              label: '退出登录',
              style: QButtonStyle.outline,
              danger: true,
              expand: true,
              onTap: onLogout,
            ),
          ] else ...[
            QButton(
              label: '登录',
              expand: true,
              pill: true,
              onTap: onLogin,
            ),
            const SizedBox(height: 10),
            QButton(
              label: '注册新账号',
              style: QButtonStyle.outline,
              expand: true,
              pill: true,
              onTap: onRegister,
            ),
          ],
        ],
      ),
    );
  }

  /// 头像区：一代是 CircleShape + AccentSoft 底 + PersonOutline 图标，
  /// 标题填 username（空则「已登录」），副标题固定「Workspace 账号」。
  Widget _header() {
    final name = loggedIn
        ? (userName != null && userName!.isNotEmpty ? userName! : '已登录')
        : '未登录';
    return Column(
      children: [
        GestureDetector(
          onTap: loggedIn ? onUploadAvatar : null,
          child: Stack(
            alignment: Alignment.bottomRight,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  color: AColors.accentSoft,
                  shape: BoxShape.circle,
                ),
                clipBehavior: Clip.antiAlias,
                child: (loggedIn &&
                        avatarUrl != null &&
                        avatarUrl!.isNotEmpty)
                    ? Image.network(
                        avatarUrl!,
                        width: 84,
                        height: 84,
                        fit: BoxFit.cover,
                        // gif/webp 动图由 Flutter 原生逐帧播放
                        errorBuilder: (_, __, ___) => Icon(
                          Icons.person_outline,
                          size: 40,
                          color: AColors.accent,
                        ),
                      )
                    : Icon(
                        Icons.person_outline,
                        size: 40,
                        color: AColors.accent,
                      ),
              ),
              if (loggedIn && onUploadAvatar != null)
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: AColors.accent,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.camera_alt,
                      size: 14, color: Colors.white),
                ),
            ],
          ),
        ),
        if (loggedIn && onUploadAvatar != null)
          Text('点击头像更换（支持动图）',
              style: TextStyle(fontSize: 10, color: AColors.faint)),
        const SizedBox(height: 14),
        Text(
          name,
          style: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.bold,
            color: AColors.ink,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Workspace 账号',
          style: TextStyle(fontSize: 12, color: AColors.muted),
        ),
        if (loggedIn && activeCount != null) ...[
          const SizedBox(height: 6),
          Text(
            '当前在线 $activeCount 人',
            style: TextStyle(fontSize: 12, color: AColors.muted),
          ),
        ],
        if (heartbeatError != null) ...[
          const SizedBox(height: 6),
          Text(
            heartbeatError!,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: AColors.danger),
          ),
        ],
      ],
    );
  }

  /// 钱包卡：数据来自 GET /kami/api/wallet 的 balance / total。
  ///
  /// 【为什么单独做一张卡】
  ///   一代 WalletActivity 也是大字号突出余额；total 字段名就叫 total。
  Widget _walletCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AColors.accent, AColors.violet],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '钱包余额',
            style: TextStyle(fontSize: 12, color: Colors.white70),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                balance == null ? '--' : balance!.toStringAsFixed(2),
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 4),
              const Text(
                '元',
                style: TextStyle(fontSize: 13, color: Colors.white70),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            walletError ??
                (totalTopUp == null
                    ? '累计消耗 -- tokens'
                    : '累计消耗 ${totalTopUp!.round()} tokens'),
            style: TextStyle(
              fontSize: 12,
              color: walletError == null ? Colors.white70 : Colors.white,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _chip('刷新', onRefresh),
              const SizedBox(width: 8),
              _chip('去充值', onOpenWallet),
            ],
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, VoidCallback? onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 12, color: Colors.white),
        ),
      ),
    );
  }
}