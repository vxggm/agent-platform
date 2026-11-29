// 个人页（PROFILE）。未登录显示登录/注册入口，已登录显示账号与钱包。
//
// 【结构】
//   1. 顶部大卡：头像 + 昵称 + 注册时间（渐变底，Q 弹圆角）
//   2. 数据条：会话数 / 消息数 / 使用天数（三宫格）
//   3. 账号操作：编辑资料 / 修改密码 / 退出登录
//   4. 钱包入口（余额 + 充值/提现）
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class ProfilePage extends StatelessWidget {
  const ProfilePage({
    super.key,
    this.onBack,
    this.loggedIn = false,
    this.userName,
    this.userEmail,
    this.joinedLabel,
    this.sessionCount = 0,
    this.messageCount = 0,
    this.usedDays = 0,
    this.walletBalance,
    this.onLogin,
    this.onEditProfile,
    this.onChangePassword,
    this.onLogout,
    this.onOpenWallet,
  });

  final VoidCallback? onBack;
  final bool loggedIn;
  final String? userName;
  final String? userEmail;
  final String? joinedLabel;
  final int sessionCount;
  final int messageCount;
  final int usedDays;
  final String? walletBalance;
  final VoidCallback? onLogin;
  final VoidCallback? onEditProfile;
  final VoidCallback? onChangePassword;
  final VoidCallback? onLogout;
  final VoidCallback? onOpenWallet;

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '个人中心',
      onBack: onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          QSpace.page,
          0,
          QSpace.page,
          QSpace.xxl,
        ),
        children: [
          QStaggeredIn(index: 0, child: _headerCard(context)),
          if (loggedIn) ...[
            const SizedBox(height: QSpace.lg),
            QStaggeredIn(index: 1, child: _statsBar()),
            const QSectionTitle('账号'),
            QStaggeredIn(
              index: 2,
              child: QCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    QSettingRow(
                      title: '编辑资料',
                      subtitle: '昵称、头像',
                      icon: Icons.edit_outlined,
                      showArrow: true,
                      onTap: onEditProfile,
                    ),
                    _divider(),
                    QSettingRow(
                      title: '修改密码',
                      icon: Icons.lock_outline,
                      showArrow: true,
                      onTap: onChangePassword,
                    ),
                  ],
                ),
              ),
            ),
            const QSectionTitle('钱包'),
            QStaggeredIn(
              index: 3,
              child: QCard(
                padding: EdgeInsets.zero,
                onTap: onOpenWallet,
                child: Padding(
                  padding: const EdgeInsets.all(QSpace.lg),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: AColors.amber.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(QRadius.icon),
                        ),
                        child: Icon(
                          Icons.account_balance_wallet_outlined,
                          size: 22,
                          color: AColors.amber,
                        ),
                      ),
                      const SizedBox(width: QSpace.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '余额',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AColors.muted,
                              ),
                            ),
                            Text(
                              walletBalance ?? '¥ 0.00',
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                color: AColors.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right,
                        size: 20,
                        color: AColors.faint,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: QSpace.xl),
            QStaggeredIn(
              index: 4,
              child: QButton(
                label: '退出登录',
                style: QButtonStyle.outline,
                danger: true,
                expand: true,
                icon: Icons.logout,
                onTap: onLogout,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _divider() => Padding(
        padding: const EdgeInsets.only(left: 58),
        child: Container(height: 1, color: AColors.lineSoft),
      );

  // ---------------- 顶部大卡 ----------------
  Widget _headerCard(BuildContext context) {
    if (!loggedIn) {
      return QCard(
        radius: 24,
        color: AColors.surface,
        child: Column(
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: AColors.surfaceAlt,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.person_outline,
                size: 34,
                color: AColors.faint,
              ),
            ),
            const SizedBox(height: QSpace.lg),
            Text(
              '还没有登录',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AColors.ink,
              ),
            ),
            const SizedBox(height: QSpace.xs),
            Text(
              '登录后可同步会话、使用钱包与论坛',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: AColors.muted),
            ),
            const SizedBox(height: QSpace.xl),
            QButton(
              label: '登录 / 注册',
              icon: Icons.login,
              expand: true,
              onTap: onLogin,
            ),
          ],
        ),
      );
    }

    return QCard(
      radius: 24,
      padding: EdgeInsets.zero,
      color: AColors.accentGhost,
      child: Padding(
        padding: const EdgeInsets.all(QSpace.xl),
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  width: 60,
                  height: 60,
                  decoration: BoxDecoration(
                    color: AColors.accentSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.person,
                    size: 30,
                    color: AColors.accent,
                  ),
                ),
                const SizedBox(width: QSpace.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        userName ?? '已登录用户',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AColors.ink,
                        ),
                      ),
                      if (userEmail != null)
                        Text(
                          userEmail!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: AColors.muted,
                          ),
                        ),
                      if (joinedLabel != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            joinedLabel!,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: AColors.faint,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---------------- 三宫格数据 ----------------
  Widget _statsBar() {
    return QCard(
      padding: const EdgeInsets.symmetric(vertical: QSpace.lg),
      child: Row(
        children: [
          _statItem('$sessionCount', '会话'),
          _vline(),
          _statItem('$messageCount', '消息'),
          _vline(),
          _statItem('$usedDays', '使用天数'),
        ],
      ),
    );
  }

  Widget _statItem(String value, String label) {
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: AColors.ink,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(fontSize: 11, color: AColors.muted),
          ),
        ],
      ),
    );
  }

  Widget _vline() => Container(
        width: 1,
        height: 28,
        color: AColors.lineSoft,
      );
}