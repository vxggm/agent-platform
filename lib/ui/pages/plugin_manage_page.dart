// 插件管理页（AppRoute.pluginManage）。
//
// 【为什么要这一页】主人：「设置里面为什么没有管理插件地方？」
//   之前管理本地插件只有 AI 工具（use_skill/list_skills/delete_skill），
//   普通用户进设置找不到入口。这一页把「本地已装插件」可视化：
//     · 列出 SkillManager 扫到的全部插件（manifest）
//     · 卸载（PluginInstaller.uninstall）
//     · 从本地 zip 安装（PluginInstaller.installFromPath）
//     · 跳应用市场下载更多
//
// 【数据源】<appSupport>/skills/<id>/manifest.json（和安装器共用）。

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../agent/plugin_installer.dart';
import '../../agent/skill_engine.dart';
import '../design/q_design.dart';

class PluginManagePage extends StatefulWidget {
  const PluginManagePage({
    super.key,
    this.onBack,
    this.onOpenMarket,
  });

  final VoidCallback? onBack;
  final VoidCallback? onOpenMarket;

  @override
  State<PluginManagePage> createState() => _PluginManagePageState();
}

class _PluginManagePageState extends State<PluginManagePage> {
  List<SkillManifest> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final sm = SkillManager.instance;
      await sm.loadAll();
      final list = sm.manifests
        ..sort((a, b) => a.name.compareTo(b.name));
      if (!mounted) return;
      setState(() {
        _items = List.unmodifiable(list);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _items = const [];
        _loading = false;
      });
    }
  }

  /// 从本地 zip 安装插件。
  Future<void> _installZip() async {
    try {
      final f = await openFile();
      if (f == null) return;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('正在安装…'), duration: Duration(seconds: 2)),
        );
      }
      final r = await PluginInstaller.instance.installFromPath(f.path);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(r.ok ? '✅ ${r.message}' : '安装失败：${r.message}'),
          duration: Duration(seconds: r.ok ? 4 : 6),
        ),
      );
      if (r.ok) _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('选择插件包失败：$e')),
      );
    }
  }

  /// 卸载。
  Future<void> _uninstall(SkillManifest m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '卸载插件',
        message: '确定卸载「${m.name}」？此操作不可撤销。',
        danger: true,
        confirmText: '卸载',
        onConfirm: () => Navigator.of(context).pop(true),
      ),
    );
    if (ok != true) return;
    final done = await PluginInstaller.instance.uninstall(m.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(done ? '已卸载「${m.name}」' : '卸载失败')),
    );
    if (done) _load();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '插件管理',
      subtitle: '已安装 ${_items.length} 个本地插件',
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: Icons.refresh,
          tooltip: '刷新',
          background: Colors.transparent,
          onTap: _load,
        ),
      ],
      child: Column(
        children: [
          // 顶部操作条：从 zip 安装 / 去应用市场
          Padding(
            padding: const EdgeInsets.fromLTRB(
              QSpace.page,
              QSpace.sm,
              QSpace.page,
              QSpace.md,
            ),
            child: Row(
              children: [
                Expanded(
                  child: QButton(
                    label: '从 zip 安装',
                    icon: Icons.folder_zip_outlined,
                    style: QButtonStyle.outline,
                    expand: true,
                    onTap: _installZip,
                  ),
                ),
                const SizedBox(width: QSpace.md),
                Expanded(
                  child: QButton(
                    label: '应用市场',
                    icon: Icons.storefront_outlined,
                    expand: true,
                    onTap: widget.onOpenMarket,
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_items.isEmpty) {
      return QEmpty(
        icon: Icons.extension_off_outlined,
        text: '还没有已安装的插件\n点上方「从 zip 安装」或去应用市场下载',
        action: QButton(
          label: '应用市场',
          style: QButtonStyle.tonal,
          onTap: widget.onOpenMarket,
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
        QSpace.page,
        0,
        QSpace.page,
        QSpace.xxl,
      ),
      itemCount: _items.length,
      itemBuilder: (_, i) => Padding(
        padding: const EdgeInsets.only(bottom: QSpace.md),
        child: QStaggeredIn(index: i, child: _row(_items[i])),
      ),
    );
  }

  Widget _row(SkillManifest m) {
    return QCard(
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: AColors.accentSoft,
              borderRadius: BorderRadius.circular(QRadius.icon),
            ),
            alignment: Alignment.center,
            child: Text(
              m.name.trim().isEmpty ? '?' : m.name.characters.first,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: AColors.accent,
              ),
            ),
          ),
          const SizedBox(width: QSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  m.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AColors.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${m.id} · v${m.version}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AColors.faint),
                ),
                if (m.description.isNotEmpty)
                  Text(
                    m.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: AColors.muted),
                  ),
              ],
            ),
          ),
          const SizedBox(width: QSpace.sm),
          GestureDetector(
            onTap: () => _uninstall(m),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: QSpace.md,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: AColors.dangerSoft,
                borderRadius: BorderRadius.circular(QRadius.pill),
              ),
              child: Text(
                '卸载',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AColors.danger,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}