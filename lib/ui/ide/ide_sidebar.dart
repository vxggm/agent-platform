// IDE 侧边栏（VS Code 风格，全中文）。
//
// 结构：
//   ┌───┬──────────────────────────────┐
//   │📁 │ 资源管理器         [+][刷新] │
//   │🔍 ├──────────────────────────────┤
//   │📚 │ 当前对话工作区名              │
//   │🤖 │  ▾ src                       │
//   │   │    • MainActivity.java       │
//   │   │  ▾ res                       │
//   │   │    ▾ layout                  │
//   │   │       • main.xml             │
//   └───┴──────────────────────────────┘
//
// 根节点直接对应当前对话的工作区目录（workspaceDir），每个对话独立。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/theme_store.dart';
import 'ide_controller.dart';
import 'ide_highlight.dart';
import 'ide_templates.dart';

class IdeSidebar extends StatefulWidget {
  const IdeSidebar({
    super.key,
    required this.controller,
    required this.onOpenFile,
    required this.onLoadLesson,
    required this.onAskAi,
    this.initialTab = 0,
    this.compact = false,
    this.onCollapse,
  });

  final IdeController controller;
  final Future<void> Function(String path) onOpenFile;
  final Future<void> Function(IdeLesson lesson) onLoadLesson;
  final void Function(String prompt) onAskAi;
  final int initialTab;
  final bool compact;
  final VoidCallback? onCollapse;

  @override
  State<IdeSidebar> createState() => _IdeSidebarState();
}

class _IdeSidebarState extends State<IdeSidebar> {
  late int _tab;
  String _searchQuery = '';
  final _searchCtrl = TextEditingController();
  final _treeSearchCtrl = TextEditingController();
  String _treeFilter = '';

  IdeController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _treeSearchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg = AColors.surface;
    final railBg = AColors.surfaceAlt.withValues(alpha: 0.55);
    return Container(
      color: bg,
      child: Row(
        children: [
          // 左侧窄活动图标条（VS Code Activity Bar 风格）
          Container(
            width: 42,
            color: railBg,
            child: Column(
              children: [
                const SizedBox(height: 8),
                _railItem(0, Icons.folder_outlined, '资源管理器'),
                _railItem(1, Icons.search, '全局搜索'),
                _railItem(2, Icons.school_outlined, '新手课程'),
                _railItem(3, Icons.auto_awesome, 'AI 助手'),
                const Spacer(),
                if (widget.onCollapse != null)
                  IconButton(
                    tooltip: '收起侧边栏',
                    icon: Icon(Icons.keyboard_double_arrow_left, size: 18, color: AColors.muted),
                    onPressed: widget.onCollapse,
                  ),
                const SizedBox(height: 4),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SizeTransition(
                    sizeFactor: animation,
                    axisAlignment: -1,
                    child: child,
                  ),
                ),
                child: KeyedSubtree(key: ValueKey(_tab), child: _panel()),
              ),
            ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _railItem(int index, IconData icon, String label) {
    final selected = _tab == index;
    return Tooltip(
      message: label,
      child: InkWell(
        onTap: () => setState(() => _tab = index),
        child: Container(
          height: 44,
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: selected ? AColors.accent : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          child: Icon(
            icon,
            size: 20,
            color: selected ? AColors.accent : AColors.muted,
          ),
        ),
      ),
    );
  }

  Widget _panel() {
    switch (_tab) {
      case 1:
        return _buildSearchPanel();
      case 2:
        return _buildLessonsPanel();
      case 3:
        return _buildAiPanel();
      default:
        return _buildExplorerPanel();
    }
  }

  String get _rootTitle {
    final dir = c.workspaceDir;
    if (dir.isEmpty) return '未绑定工作区';
    final parts = dir.split('/').where((s) => s.isNotEmpty).toList();
    return parts.isEmpty ? dir : parts.last;
  }

  // ---------------- 资源管理器 ----------------

  Widget _buildExplorerPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.centerLeft,
          child: Row(
            children: [
              Expanded(
                child: Text('资源管理器',
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700, color: AColors.ink)),
              ),
              _miniBtn(Icons.note_add_outlined, '新建文件', () => _promptNewFile(false)),
              _miniBtn(Icons.create_new_folder_outlined, '新建文件夹', () => _promptNewFile(true)),
              _miniBtn(Icons.refresh, '刷新目录树', c.refreshTree),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: SizedBox(
            height: 30,
            child: TextField(
              controller: _treeSearchCtrl,
              onChanged: (v) => setState(() => _treeFilter = v.trim()),
              style: TextStyle(fontSize: 11.5, color: AColors.ink),
              decoration: InputDecoration(
                hintText: '筛选文件名…',
                prefixIcon: const Icon(Icons.filter_alt_outlined, size: 14),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                isDense: true,
                filled: true,
                fillColor: AColors.surfaceAlt,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: c.loadingTree && c.rootNodes.isEmpty
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : c.rootNodes.isEmpty
                  ? _emptyTree()
                  : ListView(
                      padding: const EdgeInsets.only(bottom: 20),
                      children: [
                        _buildRootHeader(),
                        if (_treeFilter.isEmpty)
                          ...c.rootNodes.map((n) => _nodeTile(n, 1))
                        else
                          ..._flattenFilter(c.rootNodes, _treeFilter).map(
                              (n) => _flatTile(n, c.relOf(n.path))),
                      ],
                    ),
        ),
      ],
    );
  }

  List<IdeNode> _flattenFilter(List<IdeNode> nodes, String q) {
    final out = <IdeNode>[];
    for (final n in nodes) {
      if (n.name.toLowerCase().contains(q.toLowerCase())) out.add(n);
      if (n.isDir) {
        if (n.expanded && n.loaded) {
          out.addAll(_flattenFilter(n.children, q));
        }
      }
    }
    return out;
  }

  Widget _flatTile(IdeNode n, String sub) {
    final color = IdeHighlight.fileIconColor(n.path, AColors.muted);
    return InkWell(
      onTap: n.isDir ? () => c.toggleDir(n) : () => _open(n),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            Icon(n.isDir ? Icons.folder_outlined : IdeHighlight.fileIcon(n.path),
                size: 15, color: n.isDir ? const Color(0xFFE8B94A) : color),
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(n.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: AColors.ink)),
                  Text(sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 9.5, color: AColors.faint)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyTree() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.folder_open_outlined, size: 36, color: AColors.faint),
          const SizedBox(height: 8),
          Text('当前对话工作区为空',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AColors.muted)),
          const SizedBox(height: 4),
          Text('侧边树根目录：\n${c.workspaceDir}',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 10, color: AColors.faint)),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: AColors.accent, textStyle: const TextStyle(fontSize: 12)),
            onPressed: () => widget.onLoadLesson(kIdeLessons.first),
            icon: const Icon(Icons.school_outlined, size: 15),
            label: const Text('加载「你好世界」示例'),
          ),
        ],
      ),
    );
  }

  Widget _buildRootHeader() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      color: AColors.surfaceAlt.withValues(alpha: 0.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.account_tree_outlined, size: 15, color: AColors.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _rootTitle,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AColors.ink),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text('当前对话工作区根目录',
              style: TextStyle(fontSize: 9.5, color: AColors.muted)),
          Text(c.workspaceDir,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 9, color: AColors.faint)),
        ],
      ),
    );
  }

  Widget _nodeTile(IdeNode node, int depth) {
    final isActive = c.activePath == node.path;
    final iconColor = node.isDir
        ? const Color(0xFFE8B94A)
        : IdeHighlight.fileIconColor(node.path, AColors.muted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => node.isDir ? c.toggleDir(node) : _open(node),
          onLongPress: () => _nodeMenu(node),
          child: Container(
            color: isActive ? AColors.accentSoft.withValues(alpha: 0.65) : null,
            padding: EdgeInsets.only(left: 8.0 * depth + 4, right: 8, top: 5, bottom: 5),
            child: Row(
              children: [
                if (node.isDir)
                  Icon(node.expanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                      size: 14, color: AColors.muted)
                else
                  const SizedBox(width: 14),
                const SizedBox(width: 2),
                Icon(
                  node.isDir
                      ? (node.expanded ? Icons.folder_open_outlined : Icons.folder_outlined)
                      : IdeHighlight.fileIcon(node.path),
                  size: 15,
                  color: iconColor,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: isActive ? AColors.accent : AColors.ink,
                      fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ),
                if (!node.isDir)
                  GestureDetector(
                    onTap: () => _nodeMenu(node),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(Icons.more_horiz, size: 13, color: AColors.faint),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (node.isDir)
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: node.expanded
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children:
                        node.children.map((child) => _nodeTile(child, depth + 1)).toList(),
                  )
                : const SizedBox.shrink(),
          ),
      ],
    );
  }

  /// 弹出 Android 应用选择面板（Intent.createChooser），绝不硬跳系统浏览器。
  Future<void> _openWithChooser(IdeNode node) async {
    const ch = MethodChannel('workspace2/open_file');
    try {
      final ok = await ch.invokeMethod<bool>('openWithChooser', {'path': node.path});
      if (ok != true && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有可用的应用打开该文件')),
        );
      }
    } on PlatformException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('打开失败：${e.message}')),
        );
      }
    }
  }

  Future<void> _open(IdeNode n) async {
    await widget.onOpenFile(n.path);
    if (mounted) Navigator.of(context).maybePop();
  }

  // ---------------- 中文文件菜单 / 新建 / 重命名 / 删除 ----------------

  void _nodeMenu(IdeNode node) {
    final actions = <List<String>>[
      if (!node.isDir) ['open', '在编辑器中打开'],
      if (!node.isDir) ['openWith', '使用其他应用打开'],
      ['rename', '重命名'],
      ['newFile', '在此处新建文件'],
      ['newDir', '在此处新建文件夹'],
      ['copyPath', '复制相对路径'],
      ['askAi', '让 AI 分析/修改此文件'],
      ['delete', '删除'],
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Text(node.name,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AColors.ink)),
            ),
            ...actions.map((a) => ListTile(
                  dense: true,
                  title: Text(a[1],
                      style: a[0] == 'delete'
                          ? const TextStyle(color: Colors.redAccent)
                          : null),
                  onTap: () {
                    Navigator.pop(ctx);
                    _handleNodeAction(a[0], node);
                  },
                )),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _handleNodeAction(String action, IdeNode node) async {
    switch (action) {
      case 'open':
        await widget.onOpenFile(node.path);
        break;
      case 'openWith':
        await _openWithChooser(node);
        break;
      case 'rename':
        await _renameNode(node);
        break;
      case 'newFile':
        await _promptNewFile(false, parent: node.isDir ? node.path : File(node.path).parent.path);
        break;
      case 'newDir':
        await _promptNewFile(true, parent: node.isDir ? node.path : File(node.path).parent.path);
        break;
      case 'copyPath':
        c.log('文件相对路径：${c.relOf(node.path)}');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已记录路径：${c.relOf(node.path)}')),
          );
        }
        break;
      case 'askAi':
        widget.onAskAi('请分析并帮我改进文件 `${c.relOf(node.path)}`（先用 ide_read_file 读取内容再修改）');
        break;
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (dctx) => AlertDialog(
            title: const Text('确认删除'),
            content: Text('确定删除「${node.name}」吗？此操作不可恢复。'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
                onPressed: () => Navigator.pop(dctx, true),
                child: const Text('删除'),
              ),
            ],
          ),
        );
        if (ok == true) {
          final f = File(node.path);
          if (await f.exists()) {
            await f.delete();
          } else if (await Directory(node.path).exists()) {
            await Directory(node.path).delete(recursive: true);
          }
          await c.refreshTree();
        }
        break;
    }
  }

  Future<void> _renameNode(IdeNode node) async {
    final ctrl = TextEditingController(text: node.name);
    final name = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(labelText: '新名称')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dctx, ctrl.text.trim()), child: const Text('确定')),
        ],
      ),
    );
    if (name != null && name.isNotEmpty && name != node.name) {
      final parent = File(node.path).parent.path;
      final newPath = '$parent/$name';
      try {
        if (node.isDir) {
          await Directory(node.path).rename(newPath);
        } else {
          await File(node.path).rename(newPath);
        }
      } catch (e) {
        c.log('重命名失败：$e');
      }
      await c.refreshTree();
    }
  }

  Future<void> _promptNewFile(bool isDir, {String? parent}) async {
    final ctrl = TextEditingController();
    final title = isDir ? '新建文件夹' : '新建文件';
    final hint = isDir ? '例如 src' : '例如 MainActivity.java 或 index.html';
    final name = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(labelText: '名称（可含子路径）', hintText: hint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dctx, ctrl.text.trim()), child: const Text('创建')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final base = parent ?? c.workspaceDir;
    final full = '$base/$name';
    if (isDir) {
      await Directory(full).create(recursive: true);
      c.log('已新建文件夹：$name');
      await c.refreshTree();
    } else {
      final f = File(full);
      if (!await f.exists()) await f.writeAsString('');
      await c.refreshTree();
      await widget.onOpenFile(full);
    }
  }

  Widget _miniBtn(IconData icon, String tip, VoidCallback onTap) {
    return Tooltip(
      message: tip,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 15, color: AColors.muted),
        ),
      ),
    );
  }

  // ---------------- 全局搜索 ----------------

  List<_SearchHit> _searchHits = [];

  Future<void> _doSearch(String q) async {
    _searchQuery = q.trim();
    if (_searchQuery.isEmpty) {
      setState(() => _searchHits = []);
      return;
    }
    final hits = <_SearchHit>[];
    Future<void> walk(String dir, int depth) async {
      if (depth > 5 || hits.length >= 200) return;
      final d = Directory(dir);
      if (!await d.exists()) return;
      try {
        await for (final e in d.list(followLinks: false)) {
          final name = e.path.split('/').last;
          if (name.startsWith('.')) continue;
          if (e is Directory) {
            await walk(e.path, depth + 1);
          } else if (e is File) {
            if (e.path.endsWith('.png') || e.path.endsWith('.jpg') || e.path.endsWith('.zip') || e.path.endsWith('.apk')) continue;
            try {
              final lines = await e.readAsLines();
              for (var i = 0; i < lines.length; i++) {
                if (lines[i].contains(_searchQuery)) {
                  hits.add(_SearchHit(path: e.path, line: i + 1, text: lines[i].trim()));
                  if (hits.length >= 200) break;
                }
              }
            } catch (_) {}
          }
          if (hits.length >= 200) break;
        }
      } catch (_) {}
    }
    await walk(c.workspaceDir, 0);
    if (mounted) setState(() => _searchHits = hits);
  }

  Widget _buildSearchPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.centerLeft,
          child: Text('全局搜索',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AColors.ink)),
        ),
        Padding(
          padding: const EdgeInsets.all(8),
          child: TextField(
            controller: _searchCtrl,
            onSubmitted: _doSearch,
            style: TextStyle(fontSize: 12, color: AColors.ink),
            decoration: InputDecoration(
              hintText: '输入关键字后回车搜索',
              isDense: true,
              suffixIcon: IconButton(
                icon: const Icon(Icons.search, size: 16),
                onPressed: () => _doSearch(_searchCtrl.text),
              ),
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        Expanded(
          child: _searchHits.isEmpty
              ? Center(
                  child: Text(
                    _searchQuery.isEmpty ? '输入关键字在当前工作区搜索' : '没有找到匹配内容',
                    style: TextStyle(fontSize: 11.5, color: AColors.muted),
                  ),
                )
              : ListView.builder(
                  itemCount: _searchHits.length,
                  itemBuilder: (_, i) {
                    final h = _searchHits[i];
                    return ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                      title: Text(h.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11.5)),
                      subtitle: Text('${c.relOf(h.path)}:${h.line}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: AColors.accent)),
                      onTap: () => widget.onOpenFile(h.path),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // ---------------- 新手课程 ----------------

  Widget _buildLessonsPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.centerLeft,
          child: Text('新手教程',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AColors.ink)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Text('像玩闯关一样学编程：点一节课程加载代码，改一改，点 ▶ 看效果。',
              style: TextStyle(fontSize: 11, color: AColors.muted)),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.builder(
            itemCount: kIdeLessons.length,
            itemBuilder: (_, i) {
              final l = kIdeLessons[i];
              return Card(
                margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                elevation: 0,
                color: AColors.surfaceAlt,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => widget.onLoadLesson(l),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(color: AColors.accent, borderRadius: BorderRadius.circular(11)),
                              alignment: Alignment.center,
                              child: Text('${l.id}', style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(l.title,
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AColors.ink)),
                            ),
                            Icon(Icons.play_circle_fill, size: 18, color: AColors.accent),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(l.subtitle, style: TextStyle(fontSize: 11, color: AColors.muted)),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ---------------- AI 助手快捷 ----------------

  Widget _buildAiPanel() {
    final active = c.activeTab;
    final sel = c.selectedText;
    return Padding(
      padding: const EdgeInsets.all(10),
      child: ListView(
        children: [
          Text('AI 编程助手', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AColors.ink)),
          const SizedBox(height: 6),
          Text('AI 能直接读写本工作区的文件，并在你眼前的编辑器里实时修改代码。点击下列动作回到对话让 AI 干活：',
              style: TextStyle(fontSize: 11, color: AColors.muted, height: 1.5)),
          const SizedBox(height: 12),
          _aiAction(Icons.auto_fix_high, '让 AI 编写 / 优化当前文件',
              active == null ? '请先打开一个文件' : active.name,
              active == null ? '帮我在当前工作区写一个 Android 示例界面（res/layout/main.xml）' : '请读取并优化文件 `${c.relOf(active.path)}`，让代码更规范并解释改了什么'),
          _aiAction(Icons.bug_report_outlined, '修复最近一次构建报错',
              c.lastErrors.isEmpty ? '当前没有记录到报错' : '${c.lastErrors.length} 个错误',
              '最近一次构建出现报错：\n${c.lastErrors.map((e) => '${e.file}:${e.line} ${e.message}').join('\n')}\n请用 ide_read_file 和 ide_edit_file 帮我修好并重新运行。'),
          _aiAction(Icons.smart_toy_outlined, '做一个完整小项目',
              'AI 自动创建 → 编译 → 预览', '帮我在当前工作区创建一个简单的安卓应用项目（包含 AndroidManifest.xml、res/layout/main.xml 和 MainActivity.java），用 ide_* 工具写入后调 ide_build_run 预览界面。'),
          if (sel.isNotEmpty)
            _aiAction(Icons.content_cut, '解释/修改选中的代码', '${sel.length} 个字符',
                '当前文件 `${active?.name}` 第 ${c.cursorLine} 行附近选中了这段代码：\n```\n$sel\n```\n请帮我解释并改进它。'),
        ],
      ),
    );
  }

  Widget _aiAction(IconData icon, String title, String sub, String prompt) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: AColors.surfaceAlt,
      child: ListTile(
        dense: true,
        leading: Icon(icon, size: 20, color: AColors.accent),
        title: Text(title, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AColors.ink)),
        subtitle: Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, color: AColors.muted)),
        trailing: Icon(Icons.arrow_forward_ios, size: 12, color: AColors.faint),
        onTap: () => widget.onAskAi(prompt),
      ),
    );
  }
}

class _SearchHit {
  _SearchHit({required this.path, required this.line, required this.text});
  final String path;
  final int line;
  final String text;
}