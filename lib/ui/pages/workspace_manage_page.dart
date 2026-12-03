// 工作区管理页 —— 多工作区的创建/切换/重命名/删除。
//
// 【入口】设置 → 工作区管理
// 【行为】选中即切换（App 全局生效：Agent 文件工具/终端 cwd 都跟过去）。
import 'package:flutter/material.dart';

import '../../data/workspace_store.dart';
import '../../theme/palette.dart';
import '../design/q_design.dart';

class WorkspaceManagePage extends StatefulWidget {
  const WorkspaceManagePage({
    super.key,
    this.onBack,
    this.onChanged, // 切换/增删后回调（main.dart 重建 Agent）
  });

  final VoidCallback? onBack;
  final VoidCallback? onChanged;

  @override
  State<WorkspaceManagePage> createState() => _WorkspaceManagePageState();
}

class _WorkspaceManagePageState extends State<WorkspaceManagePage> {
  List<Workspace> _list = [];
  String _currentId = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final s = WorkspaceStore.instance;
    await s.ensureLoaded();
    if (!mounted) return;
    setState(() {
      _list = s.all.toList();
      _currentId = s.currentId;
      _loading = false;
    });
  }

  Future<void> _create() async {
    final name = await _prompt('新建工作区', '输入名称（如：Android 项目）');
    if (name == null || name.trim().isEmpty) return;
    await WorkspaceStore.instance.create(name);
    await _reload();
    widget.onChanged?.call();
  }

  Future<void> _rename(Workspace w) async {
    final name = await _prompt('重命名', '新名称', initial: w.name);
    if (name == null || name.trim().isEmpty || name == w.name) return;
    await WorkspaceStore.instance.rename(w.id, name);
    await _reload();
    widget.onChanged?.call();
  }

  Future<void> _delete(Workspace w) async {
    if (_list.length <= 1) {
      _toast('至少保留一个工作区');
      return;
    }
    final delFiles = w.id != 'default' && (await _confirm('同时删除磁盘文件？'));
    final ok = await WorkspaceStore.instance.remove(w.id, deleteFiles: delFiles);
    if (!ok) {
      _toast('删除失败');
      return;
    }
    await _reload();
    widget.onChanged?.call();
  }

  Future<void> _select(Workspace w) async {
    if (w.id == _currentId) return;
    await WorkspaceStore.instance.select(w.id);
    await _reload();
    widget.onChanged?.call();
    _toast('已切换到「${w.name}」');
  }

  Future<String?> _prompt(String title, String hint, {String? initial}) {
    final ctrl = TextEditingController(text: initial ?? '');
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AColors.surface,
        title: Text(title, style: const TextStyle(color: AColors.ink)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消', style: TextStyle(color: AColors.muted))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: const Text('确定')),
        ],
      ),
    );
  }

  Future<bool> _confirm(String msg) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AColors.surface,
        title: const Text('确认', style: TextStyle(color: AColors.ink)),
        content: Text(msg, style: const TextStyle(color: AColors.muted)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消', style: TextStyle(color: AColors.muted))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('删除')),
        ],
      ),
    );
    return r == true;
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '工作区管理',
      subtitle: '${_list.length} 个',
      onBack: widget.onBack,
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                  QSpace.page, 0, QSpace.page, QSpace.xxl),
              children: [
                QCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      for (var i = 0; i < _list.length; i++) ...[
                        if (i > 0)
                          Padding(
                            padding: const EdgeInsets.only(left: 56),
                            child: Container(
                                height: 1, color: AColors.lineSoft),
                          ),
                        _row(_list[i]),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: QSpace.lg),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AColors.accent,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                  ),
                  icon: const Icon(Icons.add),
                  label: const Text('新建工作区'),
                  onPressed: _create,
                ),
                const SizedBox(height: QSpace.lg),
                const QCard(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('· 每个会话的 AI 工具（文件读写/终端）都落在当前工作区',
                            style: TextStyle(fontSize: 13, color: AColors.muted)),
                        SizedBox(height: QSpace.sm),
                        Text('· 切换后立即生效，无需重启',
                            style: TextStyle(fontSize: 13, color: AColors.muted)),
                        SizedBox(height: QSpace.sm),
                        Text('· 「默认工作区」不能删（兼容旧数据）',
                            style: TextStyle(fontSize: 13, color: AColors.muted)),
                      ]),
                ),
              ],
            ),
    );
  }

  Widget _row(Workspace w) {
    final isCur = w.id == _currentId;
    return ListTile(
      onTap: () => _select(w),
      leading: Icon(
        isCur ? Icons.folder_special : Icons.folder_outlined,
        color: isCur ? AColors.accent : AColors.muted,
      ),
      title: Text(w.name,
          style: TextStyle(
              color: AColors.ink,
              fontWeight: isCur ? FontWeight.w600 : FontWeight.w400)),
      subtitle: Text(w.path,
          style: const TextStyle(fontSize: 11, color: AColors.muted)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (isCur)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AColors.accent.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(999),
            ),
            child: const Text('当前',
                style: TextStyle(fontSize: 11, color: AColors.accent)),
          )
        else ...[
          IconButton(
              icon: const Icon(Icons.edit_outlined, size: 20),
              color: AColors.muted,
              onPressed: () => _rename(w)),
          IconButton(
              icon: const Icon(Icons.delete_outline, size: 20),
              color: AColors.danger,
              onPressed: () => _delete(w)),
        ],
      ]),
    );
  }
}