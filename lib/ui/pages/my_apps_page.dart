// 「我的应用」管理页 —— 宿主内运行的非 APK 应用条目。
// 每个应用由 dex + so + 权限 + 编译方案 + 预览配置组成，
// AI 可通过 my_app_manage 组装，IDE / 设置页 / 加号面板可管理与启动。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/build_profile_store.dart';
import '../../data/my_app_store.dart';
import '../../agent/my_app_sandbox.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class MyAppsPage extends StatefulWidget {
  const MyAppsPage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<MyAppsPage> createState() => _MyAppsPageState();
}

class _MyAppsPageState extends State<MyAppsPage> {
  final _store = MyAppStore.instance;
  List<MyAppEntry> _apps = const [];
  List<BuildProfile> _profiles = const [];
  String? _activeId;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final apps = await _store.load();
    final profiles = await BuildProfileStore.instance.load();
    final active = await _store.activeId();
    if (!mounted) return;
    setState(() {
      _apps = apps;
      _profiles = profiles;
      _activeId = active;
      _loading = false;
    });
  }

  Future<void> _activate(String id) async {
    await _store.setActive(_activeId == id ? null : id);
    await _load();
  }

  Future<void> _launch(MyAppEntry app) async {
    final dexPath = app.dexPath;
    if (dexPath.isEmpty || !File(dexPath).existsSync()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('dex 路径不存在，请先配置或编译')),
        );
      }
      return;
    }
    try {
      // 由 Rust 核心（Android 专属 .so）准备该应用的隔离私有目录
      final hostFilesDir = (await path_provider.PathProvider.getApplicationSupportDirectory()).path;
      final appDataDir = MyAppSandbox.instance.prepareDirs(hostFilesDir, app.id) ?? '';
      const ch = MethodChannel('workspace2/open_file');
      final msg = await ch.invokeMethod<String>('launchDexPreview', {
        'dexPath': dexPath,
        'entryClass': app.entryClass,
        'label': app.name,
        'soPaths': app.soPaths,
        'appDataDir': appDataDir,
      });
      if (mounted && msg != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('启动失败：$e')),
        );
      }
    }
  }

  Future<void> _edit(MyAppEntry? existing) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');
    final dexCtrl = TextEditingController(text: existing?.dexPath ?? '');
    final entryCtrl = TextEditingController(text: existing?.entryClass ?? 'GameMain');
    final soCtrl = TextEditingController(text: existing?.soPaths.join('\n') ?? '');
    final previewCtrl = TextEditingController(text: existing?.previewConfig ?? '');
    String profileId = existing?.buildProfileId ?? '';
    final selectedPerms = <String>{...?existing?.permissions};

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          backgroundColor: AColors.surface,
          title: Text(existing == null ? '新建我的应用' : '编辑「${existing.name}」',
              style: TextStyle(color: AColors.ink)),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: nameCtrl,
                  style: TextStyle(color: AColors.ink, fontSize: 13),
                  decoration: const InputDecoration(labelText: '应用名称')),
                const SizedBox(height: 8),
                TextField(controller: descCtrl,
                  style: TextStyle(color: AColors.ink, fontSize: 12),
                  decoration: const InputDecoration(labelText: '说明（可选）')),
                const SizedBox(height: 8),
                TextField(controller: dexCtrl,
                  style: TextStyle(color: AColors.ink, fontSize: 11, fontFamily: 'monospace'),
                  decoration: const InputDecoration(labelText: 'dex 绝对路径（可留空，由方案产出）')),
                const SizedBox(height: 8),
                TextField(controller: entryCtrl,
                  style: TextStyle(color: AColors.ink, fontSize: 12, fontFamily: 'monospace'),
                  decoration: const InputDecoration(labelText: '入口类（createView(Activity)）')),
                const SizedBox(height: 8),
                TextField(controller: soCtrl,
                  maxLines: 3,
                  style: TextStyle(color: AColors.ink, fontSize: 11, fontFamily: 'monospace'),
                  decoration: const InputDecoration(
                    labelText: 'so 绝对路径（每行一个）',
                    alignLabelWithHint: true,
                  )),
                const SizedBox(height: 8),
                TextField(controller: previewCtrl,
                  maxLines: 2,
                  style: TextStyle(color: AColors.ink, fontSize: 11, fontFamily: 'monospace'),
                  decoration: const InputDecoration(labelText: '预览配置（可选）')),
                const SizedBox(height: 8),
                DropdownButtonFormWidget(
                  label: '关联编译方案',
                  value: profileId,
                  items: [
                    const DropdownMenuItem(value: '', child: Text('不关联')),
                    for (final p in _profiles)
                      DropdownMenuItem(value: p.id, child: Text(p.name)),
                  ],
                  onChanged: (v) => setDialog(() => profileId = v ?? ''),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('宿主权限（勾选授予 dex 使用的宿主能力）',
                      style: TextStyle(fontSize: 11.5, color: AColors.muted)),
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final perm in MyAppStore.hostPermissions)
                      FilterChip(
                        label: Text(perm.split('.').last, style: const TextStyle(fontSize: 10.5)),
                        selected: selectedPerms.contains(perm),
                        onSelected: (on) => setDialog(() {
                          if (on) selectedPerms.add(perm); else selectedPerms.remove(perm);
                        }),
                      ),
                  ],
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('取消')),
            TextButton(onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('保存')),
          ],
        ),
      ),
    );
    if (saved != true || nameCtrl.text.trim().isEmpty) return;
    await _store.upsert(MyAppEntry(
      id: existing?.id ?? _store.newId(),
      name: nameCtrl.text.trim(),
      description: descCtrl.text.trim(),
      dexPath: dexCtrl.text.trim(),
      entryClass: entryCtrl.text.trim().isEmpty ? 'GameMain' : entryCtrl.text.trim(),
      soPaths: soCtrl.text.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
      permissions: selectedPerms.toList(),
      buildProfileId: profileId,
      previewConfig: previewCtrl.text.trim(),
      workspaceDir: existing?.workspaceDir ?? '',
    ));
    await _load();
  }

  Future<void> _remove(MyAppEntry app) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '删除我的应用',
        message: '确定删除「${app.name}」？',
        confirmText: '删除',
        danger: true,
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (ok != true) return;
    await _store.remove(app.id);
    try {
      final hostFilesDir = (await path_provider.PathProvider.getApplicationSupportDirectory()).path;
      MyAppSandbox.instance.removeDirs(hostFilesDir, app.id);
    } catch (_) {}
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '我的应用',
      subtitle: 'dex + so + 宿主权限 · 不装 APK 直接运行',
      onBack: widget.onBack,
      floatingAction: FloatingActionButton(
        onPressed: () => _edit(null),
        tooltip: '新建我的应用',
        child: const Icon(Icons.add),
      ),
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _activeId == null
                        ? '当前：未激活应用'
                        : '当前：${_apps.where((a) => a.id == _activeId).firstOrNull?.name ?? "未找到"}',
                    style: TextStyle(fontSize: 12, color: AColors.muted),
                  ),
                ),
                if (_apps.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 40),
                    child: Center(
                      child: Text('还没有应用，点右下 + 新建，或让 AI 用 my_app_manage 组装',
                          textAlign: TextAlign.center, style: TextStyle(color: AColors.muted)),
                    ),
                  ),
                for (final a in _apps)
                  QCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(child: Text(a.name,
                              style: TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600,
                                  color: a.id == _activeId ? AColors.accent : AColors.ink))),
                          if (a.id == _activeId)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: AColors.accentSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text('使用中', style: TextStyle(fontSize: 11, color: AColors.accent)),
                            ),
                        ]),
                        if (a.description.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(a.description, maxLines: 2,
                              style: TextStyle(fontSize: 11.5, color: AColors.muted)),
                        ],
                        const SizedBox(height: 4),
                        Text(
                          '入口 ${a.entryClass} · ${a.soPaths.length} 个 so · ${a.permissions.length} 项权限',
                          style: TextStyle(fontSize: 10.5, color: AColors.faint),
                        ),
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, children: [
                          _action('运行', () => _launch(a)),
                          _action(a.id == _activeId ? '取消激活' : '使用',
                              () => _activate(a.id)),
                          _action('编辑', () => _edit(a)),
                          _action('删除', () => _remove(a), danger: true),
                        ]),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _action(String label, VoidCallback onTap, {bool danger = false}) =>
      GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: danger ? AColors.dangerSoft : AColors.surfaceAlt,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 12, color: danger ? AColors.danger : AColors.ink)),
        ),
      );
}

/// 紧凑下拉选择器（避免额外依赖）。
class DropdownButtonFormWidget extends StatelessWidget {
  const DropdownButtonFormWidget({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
  });
  final String label;
  final String value;
  final List<DropdownMenuItem<String>> items;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: items.any((i) => i.value == value) ? value : items.first.value,
          isExpanded: true,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }
}