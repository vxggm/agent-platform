// 屏幕控制设置页 —— 开启/关闭无障碍服务的入口（照一代设置页语义）。
//
// 【为什么需要】
//   screen_control 工具的可用性依赖系统无障碍服务。没有这个页面，
//   用户不知道去哪开，AI 调用只会得到「不可用」。
//   【开启入口必须是系统页】无障碍服务不能由 App 静默开启（安全设计），
//   只能跳系统设置让用户手动开。这里做三件事：
//     1. 实时显示当前状态（已连接 / 未连接）
//     2. 「去开启」按钮 → 跳系统无障碍服务列表（深链直达本服务）
//     3. 使用说明（AI 能做什么、如何停止）
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class ScreenControlPage extends StatefulWidget {
  const ScreenControlPage({super.key, this.onBack});

  final VoidCallback? onBack;

  @override
  State<ScreenControlPage> createState() => _ScreenControlPageState();
}

class _ScreenControlPageState extends State<ScreenControlPage>
    with WidgetsBindingObserver {
  static const _ch = MethodChannel('workspace2/screen_control');
  bool? _connected;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
    // 回到前台/页面可见时轮询（用户去系统设置开了服务回来能自动刷新）
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
  }

  @override
  void dispose() {
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    try {
      final ok = await _ch.invokeMethod<bool>('isAvailable') ?? false;
      if (!mounted) return;
      setState(() => _connected = ok);
    } catch (_) {
      if (!mounted) return;
      setState(() => _connected = false);
    }
  }

  Future<void> _openSystemSettings() async {
    // 深链直达本服务的无障碍设置页；失败则退到无障碍总列表
    const deepLink =
        'android.provider.Settings/action/android.settings.ACCESSIBILITY_DETAILS_SETTINGS'
        '?&componentPlaceholder=:';
    try {
      // Flutter 无 Intent 直调，走 Kotlin 侧桥
      await _ch.invokeMethod('openAccessibilitySettings');
      return;
    } catch (_) {}
    // 兜底：让用户手动找（toast 提示）
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('请到 系统设置 → 无障碍 → Workspace2 屏幕控制 开启'),
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final connected = _connected == true;
    return QScaffold(
      title: '屏幕控制',
      subtitle: connected ? '服务已连接' : '服务未开启',
      onBack: widget.onBack,
      child: ListView(
        padding:
            const EdgeInsets.fromLTRB(QSpace.page, 0, QSpace.page, QSpace.xxl),
        children: [
          QCard(
            padding: EdgeInsets.zero,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.all(QSpace.lg),
                child: Row(children: [
                  Icon(
                    connected ? Icons.verified_user : Icons.warning_amber_rounded,
                    color: connected ? AColors.success : AColors.amber,
                    size: 28,
                  ),
                  const SizedBox(width: QSpace.md),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(connected ? '已开启' : '未开启',
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: connected
                                      ? AColors.success
                                      : AColors.ink)),
                          const SizedBox(height: QSpace.xs),
                          Text(
                            connected
                                ? 'AI 可以读取屏幕元素并代你操作'
                                : '需要开启无障碍服务后 AI 才能操作屏幕',
                            style: const TextStyle(
                                fontSize: 12, color: AColors.muted),
                          ),
                        ]),
                  ),
                ]),
              ),
              Container(height: 1, color: AColors.lineSoft),
              Padding(
                padding: const EdgeInsets.all(QSpace.md),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor:
                          connected ? AColors.success : AColors.accent,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(48),
                    ),
                    icon: Icon(connected
                        ? Icons.open_in_new
                        : Icons.settings_accessibility),
                    label: Text(connected ? '管理服务（系统设置）' : '去开启（系统无障碍设置）'),
                    onPressed: _openSystemSettings,
                  ),
                ),
              ),
            ]),
          ),
          const SizedBox(height: QSpace.lg),
          const QSectionTitle('开启后 AI 能做什么'),
          QCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
              Text('· 读取屏幕上的元素（按钮/输入框/文字）',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              SizedBox(height: QSpace.sm),
              Text('· 代你点击、长按、滑动、滚动',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              SizedBox(height: QSpace.sm),
              Text('· 帮你输入文字、按返回/主页键',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              SizedBox(height: QSpace.sm),
              Text('· 打开指定应用、列出已装应用',
                  style: TextStyle(fontSize: 13, color: AColors.muted)),
              SizedBox(height: QSpace.md),
              Text('开启后 AI 通过 screen_control 工具使用这些能力；'
                  '每次操作你在对话里都能看到。',
                  style: TextStyle(fontSize: 12, color: AColors.muted, height: 1.5)),
            ]),
          ),
          const SizedBox(height: QSpace.lg),
          const QSectionTitle('隐私与安全'),
          QCard(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: const [
                  Row(children: [
                    Icon(Icons.gpp_good_outlined, color: AColors.success, size: 18),
                    SizedBox(width: QSpace.sm),
                    Expanded(
                        child: Text('服务仅在 App 使用期间读取屏幕内容，'
                            '不会在后台持续采集。',
                            style: TextStyle(fontSize: 13, color: AColors.muted))),
                  ]),
                  SizedBox(height: QSpace.sm),
                  Row(children: [
                    Icon(Icons.lock_outline, color: AColors.violet, size: 18),
                    SizedBox(width: QSpace.sm),
                    Expanded(
                        child: Text('支付与银行类应用的操作建议保持人工确认。',
                            style: TextStyle(fontSize: 13, color: AColors.muted))),
                  ]),
                  SizedBox(height: QSpace.sm),
                  Row(children: [
                    Icon(Icons.notifications_off_outlined,
                        color: AColors.amber, size: 18),
                    SizedBox(width: QSpace.sm),
                    Expanded(
                        child: Text('可随时在系统设置里关闭服务，或在通知栏停止。',
                            style: TextStyle(fontSize: 13, color: AColors.muted))),
                  ]),
                ]),
          ),
        ],
      ),
    );
  }
}