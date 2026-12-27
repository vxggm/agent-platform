// 编译方案管理页 —— 照角色卡形态：列表 / 激活 / 新建 / 编辑脚本 / 删除。
// 激活的方案在 IDE「完整预览」/「打包 APK」时作为工作区脚本执行；
// AI 也能通过 build_profile_* 工具读写同一份 BuildProfileStore。
library;

import 'package:flutter/material.dart';

import '../../data/build_profile_store.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class BuildProfilePage extends StatefulWidget {
  const BuildProfilePage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<BuildProfilePage> createState() => _BuildProfilePageState();
}

class _BuildProfilePageState extends State<BuildProfilePage> {
  final _store = BuildProfileStore.instance;
  List<BuildProfile> _profiles = const [];
  String? _activeId;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await _store.load();
    final active = await _store.activeId();
    if (!mounted) return;
    setState(() {
      _profiles = list;
      _activeId = active;
      _loading = false;
    });
  }

  Future<void> _activate(String id) async {
    await _store.setActive(_activeId == id ? null : id);
    await _load();
  }

  Future<void> _edit(BuildProfile? existing) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');
    final scriptCtrl = TextEditingController(
      text: existing?.script.isNotEmpty == true ? existing!.script : '#!/system/bin/sh\nset -u\n# 用绝对路径调用工具，打印 IDE_DEX_OK: 或 IDE_APK_OK:\n',
    );
    final isNew = existing == null || existing.builtin;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AColors.surface,
        title: Text(isNew ? '新建编译方案' : '编辑编译方案',
            style: TextStyle(color: AColors.ink)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: nameCtrl,
                style: TextStyle(color: AColors.ink, fontSize: 13),
                decoration: const InputDecoration(labelText: '方案名称', hintText: '如 NDK + Kotlin 完整预览')),
              const SizedBox(height: 8),
              TextField(controller: descCtrl,
                style: TextStyle(color: AColors.ink, fontSize: 12),
                decoration: const InputDecoration(labelText: '说明（可选）', hintText: '这个方案怎么编、依赖哪些工具')),
              const SizedBox(height: 8),
              TextField(controller: scriptCtrl,
                maxLines: 12,
                style: TextStyle(color: AColors.ink, fontSize: 11, fontFamily: 'monospace'),
                decoration: const InputDecoration(
                  labelText: '编译脚本（.ide-build.sh 正文）',
                  hintText: 'IDE_DEX_OK: <classes.dex 绝对路径>',
                  alignLabelWithHint: true,
                )),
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
    );
    if (saved != true || nameCtrl.text.trim().isEmpty) return;
    await _store.upsert(BuildProfile(
      id: isNew ? _store.newId() : existing!.id,
      name: nameCtrl.text.trim(),
      description: descCtrl.text.trim(),
      script: scriptCtrl.text,
    ));
    await _load();
  }

  Future<void> _remove(BuildProfile p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '删除编译方案',
        message: '确定删除「${p.name}」？',
        confirmText: '删除',
        danger: true,
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (ok != true) return;
    await _store.remove(p.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '编译方案',
      subtitle: '管理 IDE 编译脚本 · 选中即生效',
      onBack: widget.onBack,
      floatingAction: FloatingActionButton(
        onPressed: () => _edit(null),
        tooltip: '新建编译方案',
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
                        ? '当前：工作区脚本优先（无全局激活方案）'
                        : '当前：${_profiles.where((p) => p.id == _activeId).firstOrNull?.name ?? "未找到"}',
                    style: TextStyle(fontSize: 12, color: AColors.muted),
                  ),
                ),
                for (final p in _profiles)
                  QCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(child: Text(p.name,
                              style: TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600,
                                  color: p.id == _activeId ? AColors.accent : AColors.ink))),
                          if (p.id == _activeId)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: AColors.accentSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text('使用中', style: TextStyle(fontSize: 11, color: AColors.accent)),
                            ),
                        ]),
                        if (p.description.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(p.description, maxLines: 3,
                              style: TextStyle(fontSize: 11.5, color: AColors.muted)),
                        ],
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, children: [
                          _action(p.id == _activeId ? '取消激活' : '使用',
                              () => _activate(p.id)),
                          if (!p.builtin) _action('编辑', () => _edit(p)),
                          if (!p.builtin) _action('复制为新方案', () => _edit(p)),
                          if (!p.builtin) _action('删除', () => _remove(p), danger: true),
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