// 检查更新页（2026-12-19 二代 2.0）。
//
// 【流程】进页自动查 /api/app_update.php → 有新版显示「下载并安装」按钮 →
//   App 内 HttpClient 下载（进度条，不跳浏览器）→ 下完调 workspace2/open_file
//   的 installApk 拉系统安装器。公告从 /api/app_notice.php 拉。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path_provider/path_provider.dart';

import '../../data/app_log.dart';
import '../../data/app_update_api.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key, required this.onBack});
  final VoidCallback onBack;

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> {
  final AppUpdateApi _api = AppUpdateApi();
  AppUpdateInfo? _info;
  List<AppNotice> _notices = const [];
  bool _checking = true;
  String _error = '';
  bool _downloading = false;
  int? _pct;
  String _status = '';

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() { _checking = true; _error = ''; });
    try {
      final info = await _api.checkUpdate(currentCode: AppLog.buildNumber);
      List<AppNotice> notices = const [];
      try { notices = await _api.fetchNotices(); } catch (_) {}
      if (!mounted) return;
      setState(() { _info = info; _notices = notices; _checking = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() { _error = '$e'; _checking = false; });
    }
  }

  Future<void> _downloadAndInstall() async {
    final info = _info;
    if (info == null || info.url.isEmpty) return;
    setState(() { _downloading = true; _pct = 0; _status = '准备下载…'; });
    try {
      final tmp = await getTemporaryDirectory();
      final dest = File('${tmp.path}/cocoon-update-${info.latestVersion}.apk');
      if (await dest.exists()) await dest.delete();
      await AppUpdateApi.downloadApk(info.url, dest, onProgress: (pct, received, total) {
        if (!mounted) return;
        setState(() {
          _pct = pct;
          _status = total > 0
              ? '下载中 ${(received / 1048576).toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB'
              : '下载中 ${(received / 1048576).toStringAsFixed(1)} MB';
        });
      });
      if (!mounted) return;
      setState(() { _pct = 100; _status = '下载完成，调起安装器…'; });
      // 调系统安装器（复用现有 installApk 通道，不跳浏览器）
      const ch = MethodChannel('workspace2/open_file');
      final msg = await ch.invokeMethod<String>('installApk', {'path': dest.path});
      if (!mounted) return;
      setState(() { _status = msg ?? '已调起安装器'; });
    } catch (e) {
      if (!mounted) return;
      setState(() { _status = '更新失败：$e'; });
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '检查更新',
      subtitle: '当前版本 ${AppLog.appVersion} (${AppLog.buildNumber})',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (_checking) ...[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            ),
          ] else if (_error.isNotEmpty) ...[
            QCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('检查失败', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AColors.danger)),
                const SizedBox(height: 6),
                Text(_error, style: TextStyle(fontSize: 12.5, color: AColors.muted)),
                const SizedBox(height: 12),
                FilledButton(onPressed: _check, child: const Text('重试')),
              ]),
            ),
          ] else ...[
            _versionCard(),
          ],
          if (_notices.isNotEmpty) ...[
            const SizedBox(height: 14),
            QCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('公告', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AColors.ink)),
                const SizedBox(height: 8),
                for (final n in _notices) ...[
                  Text('· ${n.title}', style: TextStyle(fontSize: 13, color: AColors.ink)),
                  const SizedBox(height: 2),
                  Text(n.content, style: TextStyle(fontSize: 12, color: AColors.muted, height: 1.5)),
                  if (n.createdAt.isNotEmpty)
                    Text(n.createdAt, style: TextStyle(fontSize: 10.5, color: AColors.faint)),
                  const SizedBox(height: 8),
                ],
              ]),
            ),
          ],
        ],
      ),
    );
  }

  Widget _versionCard() {
    final info = _info;
    if (info == null) return const SizedBox.shrink();
    if (!info.hasUpdate) {
      return QCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('已是最新版本', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AColors.ink)),
          const SizedBox(height: 6),
          Text('当前 ${AppLog.appVersion} (${AppLog.buildNumber})',
              style: TextStyle(fontSize: 12.5, color: AColors.muted)),
          const SizedBox(height: 10),
          OutlinedButton(onPressed: _check, child: const Text('重新检查')),
        ]),
      );
    }
    final sizeMb = info.size > 0 ? (info.size / 1048576).toStringAsFixed(1) : '?';
    return QCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.new_releases_outlined, color: AColors.accent),
          const SizedBox(width: 8),
          Text('发现新版本 ${info.latestVersion}',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AColors.ink)),
        ]),
        const SizedBox(height: 8),
        Text('当前 ${AppLog.appVersion} (${AppLog.buildNumber}) → 最新 ${info.latestVersion} (${info.latestCode})',
            style: TextStyle(fontSize: 12.5, color: AColors.muted)),
        const SizedBox(height: 4),
        Text('安装包大小约 $sizeMb MB', style: TextStyle(fontSize: 12.5, color: AColors.muted)),
        if (info.notes.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text('更新说明', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AColors.inkSoft)),
          const SizedBox(height: 4),
          Text(info.notes, style: TextStyle(fontSize: 12.5, color: AColors.inkSoft, height: 1.6)),
        ],
        const SizedBox(height: 14),
        if (_downloading || (_pct != null && _pct! < 100)) ...[
          LinearProgressIndicator(value: _pct == null ? null : _pct! / 100),
          const SizedBox(height: 6),
          Text(_status, style: TextStyle(fontSize: 12, color: AColors.muted)),
        ] else ...[
          FilledButton.icon(
            onPressed: _downloadAndInstall,
            icon: const Icon(Icons.system_update_alt),
            label: const Text('下载并安装'),
          ),
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_status, style: TextStyle(fontSize: 12, color: AColors.muted)),
          ],
        ],
      ]),
    );
  }
}