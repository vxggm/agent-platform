// 角色卡管理页 —— 列表 / 激活 / 新建 / 编辑人设 / 删除。
// 选中的角色卡会在发消息时注入 system prompt（见 chat_controller）。
library;

import 'package:flutter/material.dart';

import '../../data/character_card_store.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class CharacterCardPage extends StatefulWidget {
  const CharacterCardPage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<CharacterCardPage> createState() => _CharacterCardPageState();
}

class _CharacterCardPageState extends State<CharacterCardPage> {
  final _store = CharacterCardStore.instance;
  List<CharacterCard> _cards = const [];
  String? _activeId;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cards = await _store.load();
    final active = await _store.activeId();
    if (!mounted) return;
    setState(() {
      _cards = cards;
      _activeId = active;
      _loading = false;
    });
  }

  Future<void> _activate(String id) async {
    await _store.setActive(_activeId == id ? null : id);
    await _load();
  }

  Future<void> _edit(CharacterCard? existing) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final promptCtrl = TextEditingController(text: existing?.prompt ?? '');
    final descCtrl = TextEditingController(text: existing?.description ?? '');
    final persCtrl = TextEditingController(text: existing?.personality ?? '');
    final isNew = existing == null;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AColors.surface,
        title: Text(isNew ? '新建角色卡' : '编辑角色卡',
            style: TextStyle(color: AColors.ink)),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: nameCtrl,
              style: TextStyle(color: AColors.ink, fontSize: 13),
              decoration: const InputDecoration(
                  labelText: '角色名称', hintText: '如 猫娘助手 / 严肃导师')),
            const SizedBox(height: 8),
            TextField(controller: promptCtrl,
              maxLines: 4,
              style: TextStyle(color: AColors.ink, fontSize: 12),
              decoration: const InputDecoration(
                  labelText: '人设指令（system prompt，最重要）',
                  hintText: '你是一个……请始终以……口吻回答')),
            const SizedBox(height: 8),
            TextField(controller: descCtrl,
              maxLines: 2,
              style: TextStyle(color: AColors.ink, fontSize: 12),
              decoration: const InputDecoration(
                  labelText: '设定（可选）', hintText: '背景 / 身份 / 世界观')),
            const SizedBox(height: 8),
            TextField(controller: persCtrl,
              maxLines: 2,
              style: TextStyle(color: AColors.ink, fontSize: 12),
              decoration: const InputDecoration(
                  labelText: '性格（可选）', hintText: '温柔 / 傲娇 / 严谨')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('保存')),
        ],
      ),
    );
    if (saved != true) return;
    if (nameCtrl.text.trim().isEmpty) return;
    final card = CharacterCard(
      id: existing?.id ?? _store.newId(),
      name: nameCtrl.text.trim(),
      prompt: promptCtrl.text.trim(),
      description: descCtrl.text.trim(),
      personality: persCtrl.text.trim(),
      avatarPath: existing?.avatarPath ?? '',
      isDefault: existing?.isDefault ?? false,
    );
    await _store.upsert(card);
    await _load();
  }

  Future<void> _remove(CharacterCard c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '删除角色卡',
        message: '确定删除「${c.name}」？',
        confirmText: '删除',
        danger: true,
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (ok != true) return;
    await _store.remove(c.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '角色卡',
      subtitle: '给人设套一层固定身份 · 选中即生效',
      onBack: widget.onBack,
      floatingAction: FloatingActionButton(
        onPressed: () => _edit(null),
        tooltip: '新建角色卡',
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
                        ? '当前：无角色（AI 用默认身份）'
                        : '当前：${_cards.where((c) => c.id == _activeId).firstOrNull?.name ?? "未找到"}',
                    style: TextStyle(fontSize: 12, color: AColors.muted),
                  ),
                ),
                if (_cards.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 40),
                    child: Center(
                      child: Text('还没有角色卡，点右下 + 新建',
                          style: TextStyle(color: AColors.muted)),
                    ),
                  ),
                for (final c in _cards)
                  QCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(child: Text(c.name,
                              style: TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600,
                                  color: c.id == _activeId ? AColors.accent : AColors.ink))),
                          if (c.id == _activeId)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: AColors.accentSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text('使用中',
                                  style: TextStyle(
                                      fontSize: 11, color: AColors.accent)),
                            ),
                        ]),
                        if (c.prompt.trim().isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(c.prompt,
                              maxLines: 3,
                              style: TextStyle(fontSize: 11.5, color: AColors.muted)),
                        ],
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, children: [
                          _action(c.id == _activeId ? '取消角色' : '使用',
                              () => _activate(c.id)),
                          _action('编辑', () => _edit(c)),
                          _action('删除', () => _remove(c), danger: true),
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