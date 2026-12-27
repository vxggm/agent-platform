// IDE 核心控制器 —— 界面与 AI 工具共享同一个实例（联动中枢）。
//
// 【与对话的关系】
//   workspaceDir 绑定到「当前对话的工作区根」（_workspaceRoot(sessionId)），
//   每个对话的工作区不同，点底栏 </> 打开时自动刷新到这个对话的根目录。
//   侧边文件树的根节点 = 当前对话工作区根，绝不是别的会话。
//
// 【与 AI 工具的联动】
//   AI 调 ide_* 工具直接操作这里的 tabs / CodeLineEditingController.text：
//     · 编辑器若打开着该文件 → 当场刷新文本并标未保存圆点 ●（用户看得见）
//     · 未打开 → 写磁盘并可选自动开 Tab
//     · pendingAiChanges 记录 AI 改动前后的快照，用户可「全部接受 / 一键回滚」
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:re_editor/re_editor.dart';

import '../../theme/theme_store.dart' show AColors;

/// 文件树节点（懒加载：目录展开时才读子目录，根目录为当前对话工作区）。
class IdeNode {
  IdeNode({
    required this.path,
    required this.name,
    required this.isDir,
    this.children = const [],
    this.loaded = false,
    this.expanded = false,
  });

  final String path;
  final String name;
  final bool isDir;
  List<IdeNode> children;
  bool loaded;
  bool expanded;
}

class IdeTab {
  IdeTab({
    required this.path,
    required this.controller,
    required this.savedText,
    this.isPreviewTab = false,
    this.displayName,
  });

  final String path;
  final CodeLineEditingController controller;
  String savedText;
  /// 临时预览 Tab（教程内容，不落盘、不覆盖工作区文件）。
  final bool isPreviewTab;
  /// 预览 Tab 显示名（可含相对路径，避免虚拟路径前缀出现在标签上）。
  final String? displayName;
  bool get dirty => controller.text != savedText;
  String get name => displayName ?? path.split('/').last;
}

class IdeChange {
  IdeChange({
    required this.path,
    required this.before,
    required this.after,
    required this.time,
    this.appliedToDisk = false,
  });
  final String path;
  final String before;
  final String after;
  final DateTime time;
  bool appliedToDisk;
}

class IdeBuildError {
  const IdeBuildError({required this.file, required this.line, required this.message});
  final String file;
  final int line;
  final String message;
  Map<String, dynamic> toJson() => {'file': file, 'line': line, 'message': message};
}

class IdeController extends ChangeNotifier {
  IdeController._();
  static final IdeController instance = IdeController._();

  /// 当前对话的工作区根（IDE 侧边树的根目录）。
  String workspaceDir = '';
  String sessionLabel = '';
  bool bound = false;

  /// 教程临时预览目录（系统临时目录，与工作区完全隔离）。
  /// 非 null 时打开的是课程临时副本，任何编辑都不写入 workspaceDir。
  String? previewRoot;

  /// 实际参与预览 / 构建的项目根。
  String get effectiveProjectRoot => previewRoot ?? workspaceDir;

  /// 构建/预览执行器回调（由 ide_page 或 runner 注入，AI 工具直接调）。
  Future<String> Function({bool openPreview})? onBuildRun;
  Future<String> Function(String prompt)? onAskAiFromIde;

  final List<IdeTab> tabs = [];
  String? activePath;
  bool loadingTree = false;

  final List<String> logs = <String>[];
  List<IdeBuildError> lastErrors = const [];
  bool building = false;
  String? lastPreviewType; // 'web' / 'xml' / 'markdown' / 'text' / 'dart'
  String? lastPreviewHtml;
  String? lastPreviewLayoutXml;
  int previewRevision = 0;

  final List<IdeChange> pendingChanges = <IdeChange>[];

  final Set<String> _expandedPaths = {};

  IdeTab? get activeTab {
    for (final t in tabs) {
      if (t.path == activePath) return t;
    }
    return tabs.isEmpty ? null : tabs.first;
  }

  int get cursorLine {
    final t = activeTab;
    if (t == null) return 1;
    return t.controller.selection.extentIndex + 1;
  }

  String get selectedText => activeTab?.controller.selectedText ?? '';

  /// 绑定到某个对话的工作区（切对话时 root 会变，重新加载树）。
  void bindWorkspace(String dir, {String sessionLabel = ''}) {
    final changed = workspaceDir != dir;
    workspaceDir = dir;
    if (changed && previewRoot != null) closeLessonPreview();
    if (sessionLabel.isNotEmpty) this.sessionLabel = sessionLabel;
    bound = true;
    if (changed) {
      logs.clear();
      lastErrors = const [];
      log('已切换到当前对话工作区：$dir');
    }
    notifyListeners();
    unawaited(refreshTree());
  }

  /// 供外部执行器（IdeRunner）触发 UI 刷新（避免跨类调用 protected notifyListeners）。
  void refreshUi() => notifyListeners();

  void log(String s) {
    final now = DateTime.now().toTimeString().substring(0, 8);
    logs.add('[$now] $s');
    if (logs.length > 400) logs.removeRange(0, logs.length - 400);
    notifyListeners();
  }

  void clearLogs() {
    logs.clear();
    notifyListeners();
  }

  // ---------------- 文件树 ----------------

  Future<List<IdeNode>> _listDir(String dirPath) async {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return const [];
    final entries = <FileSystemEntity>[];
    try {
      await for (final e in dir.list(followLinks: false)) {
        entries.add(e);
      }
    } catch (_) {
      return const [];
    }
    final nodes = <IdeNode>[];
    for (final e in entries) {
      final name = e.path.split('/').last;
      if (name.startsWith('.') && name != '.github') continue;
      // 跳过超大构建缓存目录，避免卡住树
      if (name == 'build' || name == '.gradle' || name == '.dart_tool') continue;
      final isDir = e is Directory;
      nodes.add(IdeNode(
        path: e.path,
        name: name,
        isDir: isDir,
        expanded: _expandedPaths.contains(e.path),
      ));
    }
    nodes.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    // 对已展开目录递归补一层子节点
    for (final n in nodes) {
      if (n.isDir && n.expanded) {
        n.children = await _listDir(n.path);
        n.loaded = true;
      }
    }
    return nodes;
  }

  List<IdeNode> _rootNodes = [];
  List<IdeNode> get rootNodes => _rootNodes;

  Future<void> refreshTree() async {
    if (workspaceDir.isEmpty) return;
    loadingTree = true;
    notifyListeners();
    _rootNodes = await _listDir(workspaceDir);
    loadingTree = false;
    notifyListeners();
  }

  Future<void> toggleDir(IdeNode node) async {
    node.expanded = !node.expanded;
    if (node.expanded) {
      _expandedPaths.add(node.path);
      if (!node.loaded) {
        node.children = await _listDir(node.path);
        node.loaded = true;
      }
    } else {
      _expandedPaths.remove(node.path);
    }
    notifyListeners();
  }

  // ---------------- 打开 / 编辑 / 保存 ----------------

  Future<void> openFile(String path, {bool activate = true}) async {
    for (final t in tabs) {
      if (t.path == path) {
        if (activate) {
          activePath = path;
          notifyListeners();
        }
        return;
      }
    }
    final f = File(path);
    if (!await f.exists()) {
      log('文件不存在：$path');
      return;
    }
    // 二进制文件不进文本编辑器
    final len = await f.length();
    if (len > 2 * 1024 * 1024) {
      log('文件过大（>2MB），不在文本编辑器打开：$path');
      return;
    }
    final bytes = await f.readAsBytes();
    if (bytes.contains(0)) {
      log('二进制文件不支持文本编辑：$path');
      return;
    }
    final text = utf8.decode(bytes, allowMalformed: true);
    final ctrl = CodeLineEditingController.fromText(text);
    ctrl.addListener(() => _onTabChanged(path));
    tabs.add(IdeTab(path: path, controller: ctrl, savedText: text));
    if (activate) activePath = path;
    notifyListeners();
  }

  void _onTabChanged(String path) {
    // 打字时刷新 dirty 圆点与光标行号（轻量通知，不重建树）
    notifyListeners();
  }

  void setActive(String path) {
    if (activePath == path) return;
    activePath = path;
    notifyListeners();
  }

  void closeTab(String path) {
    final idx = tabs.indexWhere((t) => t.path == path);
    if (idx < 0) return;
    tabs[idx].controller.dispose();
    tabs.removeAt(idx);
    if (activePath == path) {
      activePath = tabs.isEmpty ? null : tabs.last.path;
    }
    notifyListeners();
  }

  /// 把课程写到系统临时目录，以预览 Tab 打开，绝不触碰 workspaceDir。
  Future<void> openLessonPreview(
    Map<String, String> files, {
    required String targetFile,
  }) async {
    closeLessonPreview();
    final dir = await Directory.systemTemp.createTemp('cocoon-lesson-');
    previewRoot = dir.path;
    for (final entry in files.entries) {
      final abs = '${dir.path}/${entry.key}';
      final f = File(abs);
      await f.parent.create(recursive: true);
      await f.writeAsString(entry.value);
      final ctrl = CodeLineEditingController.fromText(entry.value);
      ctrl.addListener(() => _onTabChanged(abs));
      tabs.add(IdeTab(
        path: abs,
        controller: ctrl,
        savedText: entry.value,
        isPreviewTab: true,
        displayName: entry.key,
      ));
    }
    activePath = '${dir.path}/$targetFile';
    log('工作区文件已被修改，课程仅临时预览（工作区保持不变）');
    notifyListeners();
  }

  /// 退出临时预览并清理临时目录。
  void closeLessonPreview() {
    final oldRoot = previewRoot;
    if (oldRoot != null) {
      for (final t in tabs.where((t) => t.isPreviewTab).toList()) {
        t.controller.dispose();
        tabs.remove(t);
      }
      previewRoot = null;
      activePath = tabs.isEmpty ? null : tabs.last.path;
      unawaited(() async {
        try {
          await Directory(oldRoot).delete(recursive: true);
        } catch (_) {}
      }());
    }
    notifyListeners();
  }

  Future<void> saveTab(String path) async {
    final idx = tabs.indexWhere((t) => t.path == path);
    if (idx < 0) return;
    final t = tabs[idx];
    final f = File(path);
    await f.parent.create(recursive: true);
    await f.writeAsString(t.controller.text);
    t.savedText = t.controller.text;
    log(t.isPreviewTab ? '已保存临时预览 ${t.name}（不影响工作区）' : '已保存 ${t.name}');
    notifyListeners();
  }

  Future<void> saveAll() async {
    for (final t in tabs) {
      if (t.dirty) await saveTab(t.path);
    }
  }

  /// 读文件：若已在编辑器打开，优先返回未保存的缓冲内容（与界面一致）。
  Future<String?> readContent(String path) async {
    final baseRoot = effectiveProjectRoot;
    final abs = path.startsWith('/')
        ? path
        : '${baseRoot.endsWith('/') ? baseRoot.substring(0, baseRoot.length - 1) : baseRoot}/$path';
    for (final t in tabs) {
      if (t.path == abs) return t.controller.text;
    }
    final f = File(abs);
    if (!await f.exists()) return null;
    return f.readAsString();
  }

  /// 写内容（AI 工具调用入口）：同步更新打开的 Tab，并记入 pendingChanges 供回滚。
  Future<Map<String, dynamic>> writeContent(
    String relOrAbsPath,
    String newText, {
    String? expectedOld,
    bool openInTab = true,
  }) async {
    final abs = _abs(relOrAbsPath);
    final f = File(abs);
    String before = '';
    if (await f.exists()) {
      final raw = await f.readAsString();
      // 若 Tab 开着，以 Tab 为准
      for (final t in tabs) {
        if (t.path == abs) {
          before = t.controller.text;
          break;
        }
      }
      if (before.isEmpty) before = raw;
    }

    if (expectedOld != null && expectedOld.isNotEmpty) {
      if (!before.contains(expectedOld)) {
        return {'ok': false, 'error': '未找到匹配的 old 片段，请先 ide_read_file 确认原文'};
      }
      final count = before.split(expectedOld).length - 1;
      if (count > 1) {
        return {'ok': false, 'error': 'old 片段出现 $count 次（不唯一），请补充更多上下文'};
      }
      newText = before.replaceFirst(expectedOld, newText);
    }

    // 先写磁盘（保证构建与树一致），再同步 Tab 缓冲
    await f.parent.create(recursive: true);
    await f.writeAsString(newText);

    var found = false;
    for (final t in tabs) {
      if (t.path == abs) {
        t.controller.text = newText;
        t.savedText = newText;
        found = true;
        break;
      }
    }
    if (!found && openInTab && newText.length < 2 * 1024 * 1024) {
      final ctrl = CodeLineEditingController.fromText(newText);
      ctrl.addListener(() => _onTabChanged(abs));
      tabs.add(IdeTab(path: abs, controller: ctrl, savedText: newText));
      activePath = abs;
    } else if (openInTab) {
      activePath = abs;
    }

    pendingChanges.add(IdeChange(
      path: abs,
      before: before,
      after: newText,
      time: DateTime.now(),
    ));
    log('AI 更新了 ${abs.split('/').last}');
    await refreshTree();
    notifyListeners();
    return {
      'ok': true,
      'path': abs,
      'lines': newText.split('\n').length,
      'bytes': newText.length,
    };
  }

  /// 回滚 AI 最近的所有改动。
  Future<int> rollbackAiChanges() async {
    var n = 0;
    final seen = <String>{};
    for (final c in pendingChanges.reversed) {
      if (!seen.add(c.path)) continue;
      final f = File(c.path);
      await f.parent.create(recursive: true);
      await f.writeAsString(c.before);
      for (final t in tabs) {
        if (t.path == c.path) {
          t.controller.text = c.before;
          t.savedText = c.before;
        }
      }
      n++;
    }
    pendingChanges.clear();
    log('已回滚 $n 个 AI 改动文件');
    await refreshTree();
    notifyListeners();
    return n;
  }

  void clearPending() {
    pendingChanges.clear();
    notifyListeners();
  }

  String _abs(String p) {
    if (p.startsWith('/')) return p;
    final root = effectiveProjectRoot.endsWith('/')
        ? effectiveProjectRoot.substring(0, effectiveProjectRoot.length - 1)
        : effectiveProjectRoot;
    return '$root/$p';
  }

  /// 返回相对路径（供 AI 回执显示）。
  String relOf(String abs) {
    final root = effectiveProjectRoot;
    if (root.isNotEmpty && abs.startsWith('$root/')) {
      return abs.substring(root.length + 1);
    }
    return abs;
  }

  // ---------------- 预览状态 ----------------

  void showWebPreview(String html) {
    lastPreviewType = 'web';
    lastPreviewHtml = html;
    lastPreviewLayoutXml = null;
    previewRevision++;
    notifyListeners();
  }

  void showLayoutPreview(String layoutXml) {
    lastPreviewType = 'xml';
    lastPreviewLayoutXml = layoutXml;
    lastPreviewHtml = null;
    previewRevision++;
    notifyListeners();
  }

  void showFilePreview(String content, String type) {
    lastPreviewType = type;
    lastPreviewHtml = content;
    lastPreviewLayoutXml = null;
    previewRevision++;
    notifyListeners();
  }

  // ---------------- 工作区辅助 ----------------

  Future<List<File>> findFilesByExt(String ext, {int maxDepth = 5}) async {
    final out = <File>[];
    Future<void> walk(String dir, int depth) async {
      if (depth > maxDepth) return;
      final d = Directory(dir);
      if (!d.existsSync()) return;
      try {
        await for (final e in d.list(followLinks: false)) {
          if (e is File && e.path.endsWith(ext)) {
            out.add(e);
          } else if (e is Directory) {
            final n = e.path.split('/').last;
            if (n == 'build' || n == '.gradle' || n == '.dart_tool') continue;
            await walk(e.path, depth + 1);
          }
        }
      } catch (_) {}
    }
    await walk(effectiveProjectRoot, 0);
    return out;
  }
}

extension _TimeFmt on DateTime {
  String toTimeString() {
    final h = hour.toString().padLeft(2, '0');
    final m = minute.toString().padLeft(2, '0');
    final s = second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }
}

/// 供编辑器复用的上下文菜单（中文）。
SelectionToolbarController buildIdeToolbar() => MobileSelectionToolbarController();