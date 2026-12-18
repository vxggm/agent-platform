// 首页（HOME）。全新设计，不照搬 Android 侧布局。
//
// 【结构】——一屏之内给出「继续上次」和「快速开始」两条主路径：
//   1. 顶部问候 + 头像（点进个人页）
//   2. 继续上次会话的大卡（最重要，放最上面，一眼可点）
//   3. 快捷入口：新建对话 / 终端 / 逆向 / 部署（四宫格，Q 弹）
//   4. 最近会话列表（最多 5 条，可「查看全部」）
//   5. 底部留白（不铺满，视觉上不压抑）
//
// 【Q 弹体现】
//   · 四宫格按钮按下缩到 0.94 并带过冲
//   · 卡片依次入场（QStaggeredIn）
//   · 「继续上次」卡片带一个缓慢呼吸的强调小点
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';
import '../chat/top_bar.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    this.userName = '创作者',
    this.loggedIn = false,
    this.lastSession,
    this.recentSessions = const [],
    this.onContinueLast,
    this.onOpenSession,
    this.onNewChat,
    this.onOpenTerminal,
    this.onOpenReverse,
    this.onOpenDeploy,
    this.onOpenProfile,
    this.onOpenAllSessions,
    this.showDeploy = true,
  });

  final String userName;
  final bool loggedIn;

  /// 上次打开的会话（顶部大卡）。
  final HomeSessionCard? lastSession;

  final List<HomeSessionCard> recentSessions;
  final ValueChanged<HomeSessionCard>? onContinueLast;
  final ValueChanged<HomeSessionCard>? onOpenSession;
  final VoidCallback? onNewChat;
  final VoidCallback? onOpenTerminal;
  final VoidCallback? onOpenReverse;
  final VoidCallback? onOpenDeploy;

  /// 部署服务入口是否可见：dsh 依赖 proot，仅 Android arm64 支持。
  final bool showDeploy;
  final VoidCallback? onOpenProfile;
  final VoidCallback? onOpenAllSessions;

  @override
  State<HomePage> createState() => _HomePageState();
}

/// 首页用的会话摘要（比侧栏的 SessionItem 多一个「最后消息」）。
class HomeSessionCard {
  const HomeSessionCard({
    required this.id,
    required this.title,
    this.lastMessage,
    this.timeLabel,
    this.mode = SessionMode.chat,
  });

  final String id;
  final String title;
  final String? lastMessage;
  final String? timeLabel;
  final SessionMode mode;
}

class _HomePageState extends State<HomePage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AColors.paper,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            QSpace.page,
            QSpace.md,
            QSpace.page,
            QSpace.xxl,
          ),
          children: [
            QStaggeredIn(index: 0, child: _greeting()),
            const SizedBox(height: QSpace.xl),
            if (widget.lastSession != null) ...[
              QStaggeredIn(index: 1, child: _continueCard()),
              const SizedBox(height: QSpace.xl),
            ],
            QStaggeredIn(index: 2, child: _quickActions()),
            const SizedBox(height: QSpace.xl),
            if (widget.recentSessions.isNotEmpty) ...[
              QStaggeredIn(
                index: 3,
                child: _recentHeader(),
              ),
              const SizedBox(height: QSpace.sm),
              for (var i = 0; i < widget.recentSessions.length; i++)
                QStaggeredIn(
                  index: 4 + i,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: QSpace.sm),
                    child: _recentRow(widget.recentSessions[i]),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  // ---------------- 问候 ----------------
  Widget _greeting() {
    final hour = DateTime.now().hour;
    final greet = hour < 6
        ? '夜深了'
        : hour < 12
            ? '早上好'
            : hour < 18
                ? '下午好'
                : '晚上好';
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$greet，${widget.userName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: AColors.ink,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                widget.loggedIn ? '今天想做点什么？' : '登录后可同步会话与钱包',
                style: TextStyle(fontSize: 12.5, color: AColors.muted),
              ),
            ],
          ),
        ),
        GestureDetector(
          onTap: widget.onOpenProfile,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AColors.accentSoft,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.person_outline,
              size: 22,
              color: AColors.accent,
            ),
          ),
        ),
      ],
    );
  }

  // ---------------- 继续上次 ----------------
  Widget _continueCard() {
    final s = widget.lastSession!;
    return QCard(
      padding: EdgeInsets.zero,
      radius: 24,
      color: AColors.accentGhost,
      onTap: () => widget.onContinueLast?.call(s),
      child: Padding(
        padding: const EdgeInsets.all(QSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                HomeBreathingDot(size: 6, color: AColors.accent),
                const SizedBox(width: QSpace.sm),
                Text(
                  '继续上次',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AColors.accent,
                    letterSpacing: 0.4,
                  ),
                ),
                const Spacer(),
                if (s.timeLabel != null)
                  Text(
                    s.timeLabel!,
                    style: TextStyle(fontSize: 10.5, color: AColors.faint),
                  ),
              ],
            ),
            const SizedBox(height: QSpace.md),
            Text(
              s.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AColors.ink,
              ),
            ),
            if (s.lastMessage != null) ...[
              const SizedBox(height: QSpace.xs),
              Text(
                s.lastMessage!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: AColors.muted,
                ),
              ),
            ],
            const SizedBox(height: QSpace.md),
            Row(
              children: [
                Icon(s.mode.icon, size: 14, color: AColors.muted),
                const SizedBox(width: QSpace.xs),
                Text(
                  '会话',
                  style: TextStyle(fontSize: 11, color: AColors.muted),
                ),
                const Spacer(),
                Icon(
                  Icons.arrow_forward,
                  size: 16,
                  color: AColors.accent,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---------------- 四宫格 ----------------
  Widget _quickActions() {
    return Row(
      children: [
        Expanded(
          child: _actionTile(
            icon: Icons.chat_bubble_outline,
            label: '新对话',
            color: AColors.accent,
            onTap: widget.onNewChat,
          ),
        ),
        const SizedBox(width: QSpace.md),
        Expanded(
          child: _actionTile(
            icon: Icons.terminal,
            label: '终端',
            color: AColors.teal,
            onTap: widget.onOpenTerminal,
          ),
        ),
        const SizedBox(width: QSpace.md),
        Expanded(
          child: _actionTile(
            icon: Icons.build_outlined,
            label: '逆向',
            color: AColors.violet,
            onTap: widget.onOpenReverse,
          ),
        ),
        if (widget.showDeploy) ...[
          const SizedBox(width: QSpace.md),
          Expanded(
            child: _actionTile(
              icon: Icons.cloud_upload_outlined,
              label: '部署',
              color: AColors.amber,
              onTap: widget.onOpenDeploy,
            ),
          ),
        ],
      ],
    );
  }

  Widget _actionTile({
    required IconData icon,
    required String label,
    required Color color,
    VoidCallback? onTap,
  }) {
    return _QTile(onTap: onTap, child: (
      icon: icon,
      label: label,
      color: color,
    ));
  }

  // ---------------- 最近会话 ----------------
  Widget _recentHeader() {
    return Row(
      children: [
        Text(
          '最近会话',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: AColors.ink,
          ),
        ),
        const Spacer(),
        GestureDetector(
          onTap: widget.onOpenAllSessions,
          child: Text(
            '查看全部',
            style: TextStyle(
              fontSize: 12,
              color: AColors.accent,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }

  Widget _recentRow(HomeSessionCard s) {
    return QCard(
      padding: const EdgeInsets.symmetric(
        horizontal: QSpace.md,
        vertical: QSpace.md,
      ),
      radius: QRadius.button,
      shadow: false,
      onTap: () => widget.onOpenSession?.call(s),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: AColors.surfaceAlt,
              borderRadius: BorderRadius.circular(QRadius.icon),
            ),
            child: Icon(s.mode.icon, size: 17, color: AColors.muted),
          ),
          const SizedBox(width: QSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  s.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: AColors.ink,
                  ),
                ),
                if (s.lastMessage != null)
                  Text(
                    s.lastMessage!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: AColors.muted),
                  ),
              ],
            ),
          ),
          if (s.timeLabel != null)
            Text(
              s.timeLabel!,
              style: TextStyle(fontSize: 10.5, color: AColors.faint),
            ),
        ],
      ),
    );
  }
}

/// 无法用命名参数在 map 里传，用一个小组件包住。
class _QTile extends StatefulWidget {
  const _QTile({required this.child, this.onTap});

  final ({IconData icon, String label, Color color}) child;
  final VoidCallback? onTap;

  @override
  State<_QTile> createState() => _QTileState();
}

class _QTileState extends State<_QTile> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.child;
    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? 0.94 : 1.0,
        duration: QDur.press,
        curve: QCurves.press,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: QSpace.md),
          decoration: BoxDecoration(
            color: AColors.surface,
            borderRadius: BorderRadius.circular(QRadius.card),
            border: Border.all(color: AColors.lineSoft, width: 1),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: c.color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(QRadius.icon),
                ),
                child: Icon(c.icon, size: 18, color: c.color),
              ),
              const SizedBox(height: QSpace.sm),
              Text(
                c.label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: AColors.inkSoft,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 呼吸小点（首页「继续上次」用）。
///
/// ⚠ 改名避免与 chain_of_thought.dart 的 BreathingDot 冲突：
/// 两个文件若被同一处 import，同名类会编译失败。
class HomeBreathingDot extends StatefulWidget {
  const HomeBreathingDot({
    super.key,
    this.size = 6,
    this.color = const Color(0xFF5267E8),
  });

  final double size;
  final Color color;

  @override
  State<HomeBreathingDot> createState() => _HomeBreathingDotState();
}

class _HomeBreathingDotState extends State<HomeBreathingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) => Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: 0.4 + _c.value * 0.6),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}