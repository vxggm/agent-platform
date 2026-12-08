// 记忆管理页 —— 二代 Operit 记忆系统 UI。
// 加号「上下文与能力 → 记忆」进入。查看 / 搜索 / 新建 / 编辑 / 删除 / 关联展示。
// AI 也能通过 create_memory 等工具读写同一份 MemoryStore。
import 'package:flutter/material.dart';

import '../../agent/memory_store.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class MemoryPage extends StatefulWidget {
  const MemoryPage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage> {
  String _query = '';
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    MemoryStore.instance.memories; // 触发 load（init 已在 main 注入）
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<Memory> get _visible => MemoryStore.instance.search(_query);

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '记忆',
      onBack: widget.onBack,
      actions: [
        IconButton(
          icon: const Icon(Icons.add),
          color: AColors.inkSoft,
          tooltip: '新建记忆',
          onPressed: () => _edit(null),
        ),
      ],
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              style: TextStyle(color: AColors.ink, fontSize: 13),
              decoration: InputDecoration(
                hintText: '搜索记忆（标题 / 内容 / 标签）',
                hintStyle: TextStyle(color: AColors.faint, fontSize: 13),
                prefixIcon: Icon(Icons.search, size: 18, color: AColors.faint),
                filled: true,
                fillColor: AColors.surfaceAlt,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Row(
              children: [
                Icon(Icons.info_outline, size: 13, color: AColors.faint),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'AI 会自动记住重要信息，也可让你在这里手动管理',
                    style: TextStyle(fontSize: 10.5, color: AColors.faint),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _list()),
        ],
      ),
    );
  }

  Widget _list() {
    final items = _visible;
    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.psychology_outlined, size: 48, color: AColors.faint),
            const SizedBox(height: 12),
            Text(
              _query.isEmpty ? '还没有记忆' : '没有匹配的记忆',
              style: TextStyle(fontSize: 14, color: AColors.muted),
            ),
            const SizedBox(height: 6),
            Text(
              '和 AI 聊天时它会自动记录，或点右上角手动新建',
              style: TextStyle(fontSize: 11, color: AColors.faint),
            ),
          ],
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 20),
      itemCount: items.length,
      itemBuilder: (_, i) => _card(items[i]),
    );
  }

  Widget _card(Memory m) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: QCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.memory_outlined, size: 16, color: AColors.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    m.title,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AColors.ink),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.edit_outlined, size: 16, color: AColors.muted),
                  onPressed: () => _edit(m),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
                const SizedBox(width: 12),
                IconButton(
                  icon: Icon(Icons.delete_outline, size: 16, color: AColors.danger),
                  onPressed: () => _confirmDelete(m),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              m.content,
              style: TextStyle(fontSize: 12, color: AColors.inkSoft, height: 1.45),
            ),
            if (m.tags.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: m.tags
                    .map((t) => Container(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AColors.accentSoft,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            t,
                            style:
                                TextStyle(fontSize: 10, color: AColors.accent),
                          ),
                        ))
                    .toList(),
              ),
            ],
            if (m.links.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: m.links
                    .map((l) => Container(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AColors.surfaceAlt,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.link, size: 10, color: AColors.faint),
                              const SizedBox(width: 4),
                              Text(
                                '${l['title'] ?? l['target']}',
                                style: TextStyle(
                                    fontSize: 10, color: AColors.muted),
                              ),
                            ],
                          ),
                        ))
                    .toList(),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              '更新 ${m.updatedAt.length >= 16 ? m.updatedAt.substring(0, 16) : m.updatedAt}',
              style: TextStyle(fontSize: 9.5, color: AColors.faint),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit(Memory? existing) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final contentCtrl = TextEditingController(text: existing?.content ?? '');
    final tagsCtrl =
        TextEditingController(text: existing?.tags.join(', ') ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AColors.surface,
        title: Text(
          existing == null ? '新建记忆' : '编辑记忆',
          style: TextStyle(color: AColors.ink, fontSize: 16),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                style: TextStyle(color: AColors.ink, fontSize: 13),
                decoration: InputDecoration(
                  hintText: '标题（如：用户偏好）',
                  hintStyle: TextStyle(color: AColors.faint),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: contentCtrl,
                maxLines: 5,
                style: TextStyle(color: AColors.ink, fontSize: 13),
                decoration: InputDecoration(
                  hintText: '记忆内容',
                  hintStyle: TextStyle(color: AColors.faint),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: tagsCtrl,
                style: TextStyle(color: AColors.ink, fontSize: 13),
                decoration: InputDecoration(
                  hintText: '标签（逗号分隔）',
                  hintStyle: TextStyle(color: AColors.faint),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: AColors.muted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('保存', style: TextStyle(color: AColors.accent)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final title = titleCtrl.text.trim();
    final content = contentCtrl.text.trim();
    if (title.isEmpty || content.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('标题和内容不能为空')),
      );
      return;
    }
    // 编辑：先删旧再建（title 可能变）
    if (existing != null) await MemoryStore.instance.delete(existing.id);
    await MemoryStore.instance.upsert(
      title: title,
      content: content,
      tags: tagsCtrl.text
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
    );
    setState(() {});
  }

  Future<void> _confirmDelete(Memory m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AColors.surface,
        title: Text('删除记忆', style: TextStyle(color: AColors.ink)),
        content: Text('「${m.title}」将被永久删除。',
            style: TextStyle(color: AColors.inkSoft)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: AColors.muted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('删除', style: TextStyle(color: AColors.danger)),
          ),
        ],
      ),
    );
    if (ok == true) {
      await MemoryStore.instance.delete(m.id);
      if (mounted) setState(() {});
    }
  }
}