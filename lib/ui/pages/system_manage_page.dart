// 系统管理页 —— 多 rootfs 列表 / 切换默认 / 添加（URL 或绝对路径）/ 删除。
// 数据源 = DistroManager（唯一真相源），AI 工具读的是同一份。
library;

import 'package:flutter/material.dart';

import '../../agent/distro_manager.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class SystemManagePage extends StatefulWidget {
  const SystemManagePage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<SystemManagePage> createState() => _SystemManagePageState();
}

class _SystemManagePageState extends State<SystemManagePage> {
  final DistroManager _dm = DistroManager.instance;
  List<Distro> _systems = const [];
  String _defaultId = '';
  final Map<String, bool> _installed = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!_dm.isReady) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final all = await _dm.all();
    final def = await _dm.defaultId();
    final installed = <String, bool>{};
    for (final d in all) {
      installed[d.id] = await _dm.isInstalledAsync(d.id);
    }
    if (!mounted) return;
    setState(() {
      _systems = all;
      _defaultId = def;
      _installed.clear();
      _installed.addAll(installed);
      _loading = false;
    });
  }

  Future<void> _setDefault(String id) async {
    try {
      await _dm.setDefault(id);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已设为默认系统：$id（只影响新会话）')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('设置失败：$e')));
      }
    }
  }

  Future<void> _remove(Distro d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '删除系统',
        message: '确定删除「${d.label}」？该系统的 rootfs 目录会被清掉。',
        confirmText: '删除',
        danger: true,
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (ok != true) return;
    try {
      await _dm.removeSystem(d.id);
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('删除失败：$e')));
      }
    }
  }

  Future<void> _addSystem() async {
    final labelCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final absCtrl = TextEditingController();
    String mode = 'url'; // url / dir
    final picked = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDlg) => AlertDialog(
        backgroundColor: AColors.surface,
        title: const Text('添加系统', style: TextStyle(color: AColors.ink)),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              ChoiceChip(label: const Text('下载链接'), selected: mode == 'url',
                  onSelected: (_) => setDlg(() => mode = 'url')),
              const SizedBox(width: 8),
              ChoiceChip(label: const Text('现成目录'), selected: mode == 'dir',
                  onSelected: (_) => setDlg(() => mode = 'dir')),
            ]),
            const SizedBox(height: 12),
            TextField(controller: labelCtrl,
              style: TextStyle(color: AColors.ink, fontSize: 13),
              decoration: const InputDecoration(labelText: '显示名称', hintText: '如 Debian 13 / 我的 Alpine')),
            const SizedBox(height: 8),
            if (mode == 'url')
              TextField(controller: urlCtrl,
                style: TextStyle(color: AColors.ink, fontSize: 12),
                decoration: const InputDecoration(labelText: '下载链接', hintText: 'https://.../rootfs.tar.gz')),
            if (mode == 'dir')
              TextField(controller: absCtrl,
                style: TextStyle(color: AColors.ink, fontSize: 12),
                decoration: const InputDecoration(labelText: '根目录绝对路径', hintText: '/storage/emulated/0/.../rootfs')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('添加')),
        ],
      )),
    );
    if (picked != true) return;
    try {
      final d = await _dm.addSystem(
        label: labelCtrl.text.trim().isEmpty
            ? '自定义系统 ${_systems.length + 1}'
            : labelCtrl.text.trim(),
        url: mode == 'url' ? urlCtrl.text.trim() : '',
        absRoot: mode == 'dir' ? absCtrl.text.trim() : '',
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('已添加：${d.label}（${d.libc}/${d.arch}）')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('添加失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '系统管理',
      subtitle: '多 rootfs · 切换默认 · AI 可增删',
      onBack: widget.onBack,
      floatingAction: FloatingActionButton(
        onPressed: _addSystem,
        tooltip: '添加系统',
        child: const Icon(Icons.add),
      ),
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
              children: [
                if (!_dm.isReady)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('系统管理器未初始化，请重启 App',
                        style: TextStyle(color: AColors.danger)),
                  ),
                for (final d in _systems)
                  QCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(child: Text(d.label,
                              style: const TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600))),
                          if (d.id == _defaultId)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: AColors.accentSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text('默认',
                                  style: TextStyle(
                                      fontSize: 11, color: AColors.accent)),
                            ),
                        ]),
                        const SizedBox(height: 4),
                        Text(d.desc,
                            style: TextStyle(fontSize: 11.5, color: AColors.muted)),
                        const SizedBox(height: 6),
                        Wrap(spacing: 8, children: [
                          _chip('id: ${d.id}', AColors.muted),
                          _chip('libc: ${d.libc}', AColors.teal),
                          _chip('arch: ${d.arch}', AColors.violet),
                          _chip(_installed[d.id] == true ? '已安装' : '未安装',
                              _installed[d.id] == true ? AColors.success : AColors.faint),
                          if (d.builtin) _chip('内置', AColors.amber),
                        ]),
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, children: [
                          if (d.id != _defaultId && _installed[d.id] == true)
                            _action('设为默认', () => _setDefault(d.id)),
                          if (!d.builtin)
                            _action('删除', () => _remove(d), danger: true),
                        ]),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _chip(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(text, style: TextStyle(fontSize: 10.5, color: color)),
      );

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