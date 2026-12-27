// AI 与内置 IDE 联动工具（8 个 ide_* 工具，2026-12-26）。
//
// 【联动本质】
//   与 UI 共用 IdeController.instance（同一个实例、同一批 CodeLineEditingController）。
//     · AI 改代码 → 用户眼前的编辑器 Tab 实时刷新，顶部出现「AI 已修改 N 处代码」审阅条
//     · 用户问「帮我看看这个文件 / 修报错」→ AI 先 ide_list_tabs 看用户当前打开和选中了什么
//     · AI 写完代码调 ide_build_run → 实时预览刷新；失败回传 errors → AI 自动修
import 'dart:convert';
import 'dart:io';

import '../ui/ide/ide_controller.dart';
import '../ui/ide/ide_page.dart' show IdeBridge;
import '../ui/ide/ide_safe_write.dart';
import '../ui/ide/ide_templates.dart';
import 'tool_types.dart';

class IdeToolSpecs {
  static const specs = <ToolSpec>[
    ToolSpec(
      'ide_open',
      '打开内置代码编辑器（IDE）并绑定项目目录（默认用当前会话工作区）。action=bind|template_android|template_web|lesson|open_file。template_android/template_web 会在当前工作区生成模板并在 IDE 中打开，随后可调用 ide_build_run 预览。',
      '{"type":"object","properties":{"action":{"type":"string","enum":["bind","template_android","template_web","lesson","open_file"]},"path":{"type":"string","description":"open_file 时的文件相对路径或绝对路径"},"lesson_id":{"type":"integer","description":"lesson 时 1~4 课"}},"required":["action"]}',
    ),
    ToolSpec(
      'ide_list_tabs',
      '获取当前 IDE 状态：当前对话工作区根、打开的标签页、激活文件、光标行号、用户选中的代码、未保存文件、AI 待确认修改数、最近一次报错。用户说「这个文件/这段代码」时先调它定位。',
      '{"type":"object","properties":{}}',
    ),
    ToolSpec(
      'ide_read_file',
      '读取 IDE 项目里的文件内容（优先返回编辑器未保存缓冲，与用户眼前一致）。返回带行号的内容。',
      '{"type":"object","properties":{"path":{"type":"string"},"start_line":{"type":"integer"},"max_lines":{"type":"integer"}},"required":["path"]}',
    ),
    ToolSpec(
      'ide_edit_file',
      '在 IDE 中新建或修改文件。提供 content 整文件写入，或提供 old+new 做精确替换（old 必须唯一）。修改会实时刷新用户眼前的编辑器并出现在「AI 修改审阅条」中，用户可一键撤销。若报错请带 file/line 定位文件。',
      '{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"},"old":{"type":"string"},"new":{"type":"string"},"open_in_tab":{"type":"boolean"}},"required":["path"]}',
    ),
    ToolSpec(
      'ide_save_file',
      '保存编辑器里未保存的缓冲到磁盘。path 省略则保存全部未保存文件。',
      '{"type":"object","properties":{"path":{"type":"string"}}}',
    ),
    ToolSpec(
      'ide_build_run',
      '运行/预览当前 IDE 项目。默认 full_apk=false：Web 项目通过本地 HTTP 服务 0.1 秒实时刷新预览；安卓布局直接解析画出界面预览（不打包签名）；Markdown 渲染预览。若 full_apk=true 则用 aapt2+ecj+d8+apksigner 完整打包 APK（需终端与工具链已就绪）。失败时返回 errors 数组，请用 ide_edit_file 修复后重新调用本工具。',
      '{"type":"object","properties":{"full_apk":{"type":"boolean","description":"是否完整打包 APK，默认 false 走实时预览"},"dex_preview":{"type":"boolean","description":"true 时 ecj+d8 编 dex 并在宿主 Activity 热加载执行游戏逻辑，不打包不签名"}}}',
    ),
    ToolSpec(
      'ide_read_logs',
      '读取 IDE 最近一次构建/运行的日志与错误列表，用于排错。',
      '{"type":"object","properties":{"max_lines":{"type":"integer"}}}',
    ),
    ToolSpec(
      'ide_apply_pending',
      '查看或处理 AI 修改审阅队列：action=status|accept|rollback（status 查看有哪些改动；accept 接受保留；rollback 撤销回滚所有 AI 改动）。',
      '{"type":"object","properties":{"action":{"type":"string","enum":["status","accept","rollback"]}},"required":["action"]}',
    ),
  ];
}

class IdeToolHandler {
  IdeToolHandler({this.defaultWorkspaceDir = '', this.terminal, this.toolchainDir = ''});

  final String defaultWorkspaceDir;

  final dynamic terminal;
  final String toolchainDir;

  String _s(Map<String, dynamic> a, String k) => (a[k] == null ? '' : '${a[k]}').trim();

  Future<void> _ensureBound() async {
    final c = IdeController.instance;
    if (c.workspaceDir.isEmpty && defaultWorkspaceDir.isNotEmpty) {
      c.bindWorkspace(defaultWorkspaceDir);
    }
  }

  Future<String> run(String name, Map<String, dynamic> a) async {
    await _ensureBound();
    final c = IdeController.instance;
    try {
      switch (name) {
        case 'ide_open':
          return await _open(a);
        case 'ide_list_tabs':
          return _listTabs();
        case 'ide_read_file':
          return await _readFile(a);
        case 'ide_edit_file':
          return await _editFile(a);
        case 'ide_save_file':
          return await _saveFile(a);
        case 'ide_build_run':
          return await _buildRun(a);
        case 'ide_read_logs':
          final max = int.tryParse(_s(a, 'max_lines')) ?? 80;
          final lines = c.logs.length > max ? c.logs.sublist(c.logs.length - max) : c.logs;
          return jsonEncode({'ok': true, 'logs': lines, 'errors': c.lastErrors.map((e) => e.toJson()).toList()});
        case 'ide_apply_pending':
          return await _pending(a);
        default:
          return jsonEncode({'ok': false, 'error': '未知 IDE 工具 $name'});
      }
    } catch (e) {
      return jsonEncode({'ok': false, 'error': '$e'});
    }
  }

  Future<String> _open(Map<String, dynamic> a) async {
    final c = IdeController.instance;
    final action = _s(a, 'action').isEmpty ? 'bind' : _s(a, 'action');
    switch (action) {
      case 'bind':
        await c.refreshTree();
        return jsonEncode({'ok': true, 'workspace': c.workspaceDir, 'hint': 'IDE 已绑定当前对话工作区，可用 ide_edit_file 写入代码再调 ide_build_run'});
      case 'template_android':
        await writeTemplateFiles(c.workspaceDir, emptyAndroidTemplate(), overwrite: false);
        await c.refreshTree();
        await c.openFile('${c.workspaceDir}/res/layout/main.xml');
        return jsonEncode({'ok': true, 'workspace': c.workspaceDir, 'opened': 'res/layout/main.xml'});
      case 'template_web':
        final webFiles = emptyWebTemplate();
        final webPlan = await planTemplateWrite(c.workspaceDir, webFiles);
        if (webPlan.safeToWrite) {
          c.closeLessonPreview();
          await writeTemplateFiles(c.workspaceDir, webFiles, overwrite: true);
          await c.refreshTree();
          await c.openFile('${c.workspaceDir}/index.html');
        } else {
          await c.openLessonPreview(webFiles, targetFile: 'index.html');
        }
        return jsonEncode({
          'ok': true,
          'workspace': c.workspaceDir,
          'opened': 'index.html',
          'preview_only': !webPlan.safeToWrite,
        });
      case 'lesson':
        final id = a['lesson_id'] is int ? a['lesson_id'] as int : int.tryParse(_s(a, 'lesson_id')) ?? 1;
        final lesson = kIdeLessons.firstWhere(
          (l) => l.id == id,
          orElse: () => kIdeLessons.first,
        );
        final plan = await planTemplateWrite(c.workspaceDir, lesson.files);
        if (plan.safeToWrite) {
          c.closeLessonPreview();
          await writeTemplateFiles(c.workspaceDir, lesson.files, overwrite: true);
          await c.refreshTree();
          await c.openFile('${c.workspaceDir}/${lesson.targetFile}');
        } else {
          await c.openLessonPreview(lesson.files, targetFile: lesson.targetFile);
        }
        return jsonEncode({
          'ok': true,
          'lesson': lesson.title,
          'opened': lesson.targetFile,
          'preview_only': !plan.safeToWrite,
          'conflicts': plan.conflicts,
        });
      case 'open_file':
        final p = _s(a, 'path');
        if (p.isEmpty) return jsonEncode({'ok': false, 'error': '缺少 path'});
        final abs = p.startsWith('/') ? p : '${c.workspaceDir}/$p';
        await c.openFile(abs);
        return jsonEncode({'ok': true, 'opened': abs});
      default:
        return jsonEncode({'ok': false, 'error': '不支持的 action=$action'});
    }
  }

  String _listTabs() {
    final c = IdeController.instance;
    return jsonEncode({
      'ok': true,
      'workspace_dir': c.workspaceDir,
      'active_file': c.activePath == null ? null : c.relOf(c.activePath!),
      'cursor_line': c.cursorLine,
      'selected_text': c.selectedText,
      'pending_ai_changes': c.pendingChanges.length,
      'tabs': c.tabs.map((t) => {
            'path': c.relOf(t.path),
            'dirty': t.dirty,
            'active': c.activeTab?.path == t.path,
            'lines': t.controller.text.split('\n').length,
          }).toList(),
      'last_errors': c.lastErrors.map((e) => e.toJson()).toList(),
    });
  }

  Future<String> _readFile(Map<String, dynamic> a) async {
    final c = IdeController.instance;
    final p = _s(a, 'path');
    final content = await c.readContent(p);
    if (content == null) return jsonEncode({'ok': false, 'error': '文件不存在：$p'});
    final lines = content.split('\n');
    final start = (int.tryParse(_s(a, 'start_line')) ?? 1).clamp(1, lines.length);
    final maxLines = (int.tryParse(_s(a, 'max_lines')) ?? 500).clamp(1, 5000);
    final end = (start + maxLines - 1).clamp(start, lines.length);
    final buf = StringBuffer();
    for (var i = start; i <= end; i++) {
      buf.writeln('${i.toString().padLeft(4, ' ')} | ${lines[i - 1]}');
    }
    return jsonEncode({'ok': true, 'path': p, 'total_lines': lines.length, 'from': start, 'to': end, 'content': buf.toString()});
  }

  Future<String> _editFile(Map<String, dynamic> a) async {
    final c = IdeController.instance;
    final p = _s(a, 'path');
    if (p.isEmpty) return jsonEncode({'ok': false, 'error': 'path 不能为空'});
    final old = a['old'] as String?;
    final hasNew = a.containsKey('new');
    final hasContent = a.containsKey('content');
    String targetText;
    if (old != null && old.isNotEmpty) {
      targetText = hasNew ? '${a['new']}' : '';
      final res = await c.writeContent(p, targetText, expectedOld: old, openInTab: a['open_in_tab'] != false);
      return jsonEncode(res);
    }
    if (hasContent) {
      targetText = '${a['content']}';
    } else {
      return jsonEncode({'ok': false, 'error': '请提供 content（整文件）或 old + new（局部替换）'});
    }
    final res = await c.writeContent(p, targetText, openInTab: a['open_in_tab'] != false);
    return jsonEncode(res);
  }

  Future<String> _saveFile(Map<String, dynamic> a) async {
    final c = IdeController.instance;
    final p = _s(a, 'path');
    if (p.isEmpty) {
      await c.saveAll();
      return jsonEncode({'ok': true, 'saved': 'all'});
    }
    final abs = p.startsWith('/') ? p : '${c.workspaceDir}/$p';
    await c.saveTab(abs);
    return jsonEncode({'ok': true, 'saved': p});
  }

  Future<String> _buildRun(Map<String, dynamic> a) async {
    final full = a['full_apk'] == true || '${a['full_apk']}' == 'true';
    final dex = a['dex_preview'] == true || '${a['dex_preview']}' == 'true';
    final res = await IdeBridge.instance.run(fullApk: full, dexPreview: dex, openPreview: true);
    return jsonEncode(res.toJson());
  }

  Future<String> _pending(Map<String, dynamic> a) async {
    final c = IdeController.instance;
    final action = _s(a, 'action');
    if (action == 'rollback') {
      final n = await c.rollbackAiChanges();
      return jsonEncode({'ok': true, 'rolled_back': n});
    }
    if (action == 'accept') {
      await c.saveAll();
      c.clearPending();
      return jsonEncode({'ok': true, 'accepted': true});
    }
    final items = c.pendingChanges.map((p) => {
          'path': c.relOf(p.path),
          'time': p.time.toIso8601String(),
        }).toList();
    return jsonEncode({'ok': true, 'count': items.length, 'changes': items});
  }
}