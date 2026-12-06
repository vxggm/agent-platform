// 数据迁移页（会话导入/导出）—— 照一代 MigrationActivity。
//
// 【2026-12-07 落地】接 MigrationStore：
//   · 导出 → 选目标目录 → MigrationStore.exportTo() 打 zip（manifest + files/sessions）
//   · 导入 → 选 zip → MigrationStore.importFrom() 解包 + 重建索引
// 格式与一代 MigrationExporter 逐字节兼容，一代导出的包能直接导入二代。
import 'package:flutter/material.dart';
import 'package:unified_file_picker/unified_file_picker.dart';

import '../../data/migration_store.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class MigrationPage extends StatefulWidget {
  const MigrationPage({super.key, this.onBack, this.onImported});

  final VoidCallback? onBack;

  /// 导入完成后回调（main 用它刷新会话列表 + 重建 controller）。
  final VoidCallback? onImported;

  @override
  State<MigrationPage> createState() => _MigrationPageState();
}

class _MigrationPageState extends State<MigrationPage> {
  bool _busy = false;
  String? _status;

  Future<void> _export() async {
    setState(() {
      _busy = true;
      _status = '选择导出目录…';
    });
    try {
      final dirs = await UnifiedFilePicker.pickFolder(context);
      if (dirs == null || dirs.isEmpty) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      if (mounted) setState(() => _status = '正在打包会话…');
      final r = await MigrationStore.exportTo(dirs.first.path);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status =
            '导出完成：${r.sessions} 个会话，${(r.bytes / 1024).toStringAsFixed(1)} KB\n${r.path}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '导出失败：$e';
      });
    }
  }

  Future<void> _import() async {
    setState(() {
      _busy = true;
      _status = '选择迁移包…';
    });
    try {
      final files = await UnifiedFilePicker.pickFiles(context);
      if (files == null || files.isEmpty) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      if (mounted) setState(() => _status = '正在导入…');
      final r = await MigrationStore.importFrom(files.first.path);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = r.ok ? r.message : '导入失败：${r.message}';
      });
      if (r.ok) widget.onImported?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '导入失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '数据迁移',
      subtitle: '一代 ↔ 二代会话互导',
      onBack: widget.onBack,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          QSpace.page,
          QSpace.lg,
          QSpace.page,
          QSpace.xxl,
        ),
        children: [
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AColors.accentSoft,
                        borderRadius: BorderRadius.circular(QRadius.icon),
                      ),
                      child: Icon(
                        Icons.file_upload_outlined,
                        size: 20,
                        color: AColors.accent,
                      ),
                    ),
                    const SizedBox(width: QSpace.md),
                    const Expanded(
                      child: Text(
                        '导出会话',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: QSpace.sm),
                Text(
                  '把所有会话打包成 workspace-migration-*.zip，'
                  '与一代 MigrationExporter 格式兼容，可导回一代或另一台设备。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: AColors.muted,
                  ),
                ),
                const SizedBox(height: QSpace.md),
                QButton(
                  label: '选择目录并导出',
                  icon: Icons.ios_share,
                  expand: true,
                  loading: _busy,
                  onTap: _export,
                ),
              ],
            ),
          ),
          const SizedBox(height: QSpace.lg),
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AColors.teal.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(QRadius.icon),
                      ),
                      child: Icon(
                        Icons.file_download_outlined,
                        size: 20,
                        color: AColors.teal,
                      ),
                    ),
                    const SizedBox(width: QSpace.md),
                    const Expanded(
                      child: Text(
                        '导入会话',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: AColors.ink,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: QSpace.sm),
                Text(
                  '选择迁移 zip，自动校验格式并恢复会话。'
                  '同 id 的会话会被覆盖，导入后重建会话索引。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: AColors.muted,
                  ),
                ),
                const SizedBox(height: QSpace.md),
                QButton(
                  label: '选择迁移包并导入',
                  icon: Icons.file_open_outlined,
                  style: QButtonStyle.tonal,
                  expand: true,
                  loading: _busy,
                  onTap: _import,
                ),
              ],
            ),
          ),
          if (_status != null) ...[
            const SizedBox(height: QSpace.lg),
            QCard(
              color: AColors.surfaceAlt,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 16, color: AColors.muted),
                  const SizedBox(width: QSpace.sm),
                  Expanded(
                    child: Text(
                      _status!,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: AColors.inkSoft,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: QSpace.lg),
          Text(
            '包结构：manifest.json + files/sessions/<id>/（分片消息）。'
            '会话分片从 12-04 起就与一代一致，导入零字段转换。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11, color: AColors.faint),
          ),
        ],
      ),
    );
  }
}