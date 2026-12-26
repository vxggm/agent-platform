// 权限授权引导页 —— 新 APK 启动第一屏（仅 Android）。
//
// 【为什么要这一页】
//   二代 Android 需要「所有文件访问」等权限：工作区可选 /sdcard 目录、
//   proot 容器写文件、MCP 本地服务、插件市场安装都依赖它。
//   以前启动直接怼 API 密钥配置页，用户没授权就用，一堆功能静默失败。
//   现在：Android 首次启动先走这一页，授权完再进 API 配置/对话。
//   非 Android（桌面/Web）不需要，`StoragePermission.isOnboarded()` 恒 true 直接跳过。
import 'package:flutter/material.dart';

import '../../agent/storage_permission.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class PermissionSetupPage extends StatefulWidget {
  const PermissionSetupPage({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  State<PermissionSetupPage> createState() => _PermissionSetupPageState();
}

class _PermissionSetupPageState extends State<PermissionSetupPage> {
  bool _checking = true;
  bool _granted = false;
  bool _usageGranted = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final g = await StoragePermission.isGranted();
    final u = await StoragePermission.isUsageStatsGranted();
    if (!mounted) return;
    setState(() {
      _granted = g;
      _usageGranted = u;
      _checking = false;
    });
  }

  Future<void> _request() async {
    await StoragePermission.request();
    // 授权页返回后复查（用户可能已授权）
    await _check();
  }

  Future<void> _requestUsage() async {
    await StoragePermission.requestUsageStats();
    await _check();
  }

  Future<void> _continue() async {
    await StoragePermission.markOnboarded();
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AColors.paper,
      // 【2026-12-26 修复】小屏/大字体/横屏时内容超出屏幕 → 之前用 Column 无滚动
      //   导致底部「跳过/继续」按钮被裁掉、无法进入 App。改为：内容区可滚动 +
      //   底部按钮固定不滚。
      body: Stack(
        children: [
          SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(28, 40, 28, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 24),
                      Icon(Icons.verified_user_outlined,
                          size: 64, color: AColors.accent),
                      const SizedBox(height: 24),
                      Text(
                        '权限准备',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: AColors.ink,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Cocoon AI 需要一些系统权限才能完整工作。'
                        '授权只在本机生效，不会上传任何数据。',
                        style: TextStyle(fontSize: 14, height: 1.5, color: AColors.muted),
                      ),
                      const SizedBox(height: 28),
                      _permRow(
                        icon: Icons.folder_shared_outlined,
                        title: '所有文件访问',
                        desc: '让 AI 能读写你指定的工作区目录（/sdcard 下），'
                            '并安装插件、运行本地 MCP 服务。',
                        ok: _granted,
                      ),
                      const SizedBox(height: 10),
                      _permRow(
                        icon: Icons.terminal,
                        title: '终端与沙箱',
                        desc: 'Cocoon AI OS 终端需要访问工作区文件；'
                            '未授权时 App 私有目录仍可用，但外部目录不可写。',
                        ok: _granted,
                      ),
                      const SizedBox(height: 10),
                      _permRow(
                        icon: Icons.schedule,
                        title: '使用情况访问',
                        desc: '让 AI 能查询各应用的使用时长（get_usage_stats）。'
                            '不授权则应用时长工具不可用。',
                        ok: _usageGranted,
                      ),
                    ],
                  ),
                ),
              ),
              // 底部按钮固定区域（不随内容滚动，永远点得到）
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 8, 28, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_checking)
                      const Center(child: CircularProgressIndicator(strokeWidth: 2))
                    else ...[
                      if (!_granted)
                        QButton(
                          label: '授予所有文件访问',
                          icon: Icons.lock_open_outlined,
                          expand: true,
                          onTap: _request,
                        ),
                      if (!_usageGranted) ...[
                        if (!_granted) const SizedBox(height: 10),
                        QButton(
                          label: '授予使用情况访问',
                          icon: Icons.schedule,
                          expand: true,
                          onTap: _requestUsage,
                        ),
                      ],
                      if (_granted && _usageGranted) ...[
                        QButton(
                          label: '已授权，继续',
                          icon: Icons.check_circle_outlined,
                          expand: true,
                          onTap: _continue,
                        ),
                        const SizedBox(height: 10),
                      ],
                      TextButton(
                        onPressed: _continue,
                        child: Text('暂时跳过（部分功能不可用）',
                            style: TextStyle(fontSize: 12, color: AColors.faint)),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
          // 【2026-12-26】左上角浮层「跳过」：任何屏幕尺寸都点得到，不再依赖底部按钮
          Positioned(
            left: 8,
            top: 8,
            child: SafeArea(
              child: TextButton(
                onPressed: _continue,
                style: TextButton.styleFrom(
                  foregroundColor: AColors.muted,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: Size.zero,
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.skip_next, size: 16),
                    SizedBox(width: 4),
                    Text('跳过', style: TextStyle(fontSize: 13)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      );
  }

  Widget _permRow({
    required IconData icon,
    required String title,
    required String desc,
    required bool ok,
  }) {
    return QCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: ok ? AColors.success : AColors.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AColors.ink)),
                const SizedBox(height: 4),
                Text(desc,
                    style: TextStyle(fontSize: 12, height: 1.4, color: AColors.muted)),
              ],
            ),
          ),
          if (ok)
            Icon(Icons.check_circle, size: 20, color: AColors.success),
        ],
      ),
    );
  }
}