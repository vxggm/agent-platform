// IDE 主界面（全中文，现代化三栏 / 手机侧边抽屉双布局）。
//
// 【入口】对话输入框底栏「</>」按钮（顺序 </> → + → ↑）点开直达本页，
//         自动绑定当前对话的工作区根目录（workspaceDir）。
//
// 【布局】
//   桌面（宽 >= 840）：
//     ┌──────┬──────────────┬───────────────────────┬────────────────┐
//     │ 侧栏 │ 多 Tab 编辑区 │      预览 / 日志       │  ← 可拖拽分隔  │
//     └──────┴──────────────┴───────────────────────┴────────────────┘
//   手机（宽 < 840）：
//     顶栏（☰ 侧边栏 / 项目名 / ▶ 运行 / 打包 / 保存 / ⋮ 菜单）
//     课程引导卡（若选中课程）+ 多 Tab 栏
//     底部切换条：代码 | 实时预览 | 运行日志
import 'dart:io';
import 'dart:math' as math;

import 'package:re_editor/re_editor.dart';
import 'package:split_view/split_view.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../../agent/tool_registry.dart' show TerminalExecutor;
import '../../agent/ide_runner.dart' show IdeRunner, IdeRunResult;
import '../../theme/theme_store.dart';
import 'ide_controller.dart';
import 'ide_editor_extras.dart';
import 'ide_highlight.dart';
import 'ide_preview_view.dart';
import 'ide_sidebar.dart';
import 'ide_safe_write.dart';
import 'ide_templates.dart';

/// 全局共享的 IDE 预览执行器（AI 工具与 IDE 页面共用，关掉页面后 HTTP 服务也在）。
class IdeBridge {
  IdeBridge._();
  static final IdeBridge instance = IdeBridge._();

  IdeRunner? _runner;
  String _boundRoot = '';
  TerminalExecutor? _terminal;
  String _toolchainDir = '';
  void Function(String prompt)? onSendToChat;

  IdeRunner get runner {
    final root = IdeController.instance.workspaceDir;
    if (_runner == null || _boundRoot != root) {
      _runner?.dispose();
      _runner = IdeRunner(
        controller: IdeController.instance,
        terminal: _terminal,
        toolchainDir: _toolchainDir,
      );
      _boundRoot = root;
    }
    return _runner!;
  }

  void attachEnvironment({TerminalExecutor? terminal, String toolchainDir = ''}) {
    _terminal = terminal;
    _toolchainDir = toolchainDir;
    if (_runner != null) {
      _runner?.dispose();
      _runner = null;
    }
  }

  Future<IdeRunResult> run({bool fullApk = false, bool openPreview = true}) {
    return runner.run(fullApkBuild: fullApk, openPreview: openPreview);
  }
}

class IdePage extends StatefulWidget {
  const IdePage({
    super.key,
    required this.workspaceDir,
    required this.onBack,
    this.sessionLabel = '',
    this.terminal,
    this.toolchainDir = '',
    this.onAskAi,
    this.onRequestOpenSidebarTab,
  });

  final String workspaceDir;
  final String sessionLabel;
  final VoidCallback onBack;
  final TerminalExecutor? terminal;
  final String toolchainDir;

  /// 跳回对话发送/填入 AI 指令（携带文件或选区上下文）。
  final void Function(String prompt)? onAskAi;
  final void Function(int tabIndex)? onRequestOpenSidebarTab;

  @override
  State<IdePage> createState() => _IdePageState();
}

class _IdePageState extends State<IdePage> {
  IdeController get c => IdeController.instance;

  IdeLesson? _currentLesson;
  bool _lessonCardCollapsed = false; // 教程卡折叠态：键盘弹起或碰编辑器时自动收起
  int _mobileTab = 0; // 0 代码 / 1 预览 / 2 日志
  bool _showSidebarDesktop = true;
  bool _wordWrap = false;
  double _fontSize = 13.5;

  /// 双指连续缩放：映射到字号重排，CodeEditor 始终铺满容器（画布会延伸）。
  /// 不用 Transform.scale —— 那只缩视觉、不改布局，缩小后四周留死空白。
  double _editorScale = 1.0;
  double _baseScale = 1.0;
  double? _pinchBaseline;
  final Map<int, Offset> _pointers = {};

  /// 实际字号（基准字号 × 缩放倍数）。
  double get _effectiveFontSize => (_fontSize * _editorScale).clamp(6.0, 48.0);
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _logScroll = ScrollController();

  /// 每个 Tab 一个查找控制器（re_editor 官方 example：CodeFindController(ctrl)）。
  final Map<String, CodeFindController> _findCtrls = {};
  final Map<String, IdeContextMenuController> _ctxMenus = {};

  CodeFindController _findCtrlOf(IdeTab t) {
    return _findCtrls.putIfAbsent(t.path, () => CodeFindController(t.controller));
  }

  /// 每个 Tab 一个上下文菜单控制器（回调绑到该 Tab 的 find/replace 和「问 AI」）。
  IdeContextMenuController _ctxMenuOf(IdeTab t) {
    return _ctxMenus.putIfAbsent(
      t.path,
      () => IdeContextMenuController(
        onFind: () => _findCtrlOf(t).findMode(),
        onReplace: () => _findCtrlOf(t).replaceMode(),
        onAskAi: (selected) {
          if (selected.trim().isEmpty) {
            _goAskAi('请帮我看看当前这个文件写得怎么样，有问题直接帮我改好');
          } else {
            _goAskAi('请帮我解释并修改下面这段代码：\n```\n$selected\n```\n');
          }
        },
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    IdeBridge.instance.attachEnvironment(
      terminal: widget.terminal,
      toolchainDir: widget.toolchainDir,
    );
    // 绑定当前对话工作区（若切到别的对话，这里会换根目录并重新读树）
    c.bindWorkspace(widget.workspaceDir, sessionLabel: widget.sessionLabel);
    _bindOpenCallback();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOpenDefaultFile());
  }

  Future<void> _bindOpenCallback() async {
    c.onAskAiFromIde = (prompt) async {
      _goAskAi(prompt);
      return '已跳回对话并让 AI 处理：$prompt';
    };
  }

  Future<void> _maybeOpenDefaultFile() async {
    if (c.tabs.isNotEmpty) return;
    final root = c.workspaceDir;
    if (root.isEmpty) return;
    // 优先打开项目入口文件
    const candidates = [
      'index.html',
      'res/layout/main.xml',
      'res/layout/activity_main.xml',
    ];
    for (final rel in candidates) {
      final f = File('$root/$rel');
      if (await f.exists()) {
        await c.openFile(f.path);
        return;
      }
    }
    if (c.rootNodes.isEmpty) {
      // 空工作区自动给一个「新手起步」欢迎文件，避免一片空白
      await writeTemplateFiles(root, <String, String>{
        '使用说明.md': '# 欢迎使用内置 IDE\n\n这是**当前对话专属的工作区**。\n\n## 你能做什么\n'
            '1. 点左侧「新手课程」加载第 1 课（你好世界）\n'
            '2. 直接点右上角 ▶「运行预览」查看界面效果\n'
            '3. 回到对话告诉 AI「帮我写一个计数器 App」，AI 会直接在当前工作区创建并修改代码\n',
      });
      await c.refreshTree();
      await c.openFile('$root/使用说明.md');
    } else {
      for (final n in c.rootNodes) {
        if (!n.isDir && (n.path.endsWith('.xml') || n.path.endsWith('.html') || n.path.endsWith('.java') || n.path.endsWith('.md') || n.path.endsWith('.dart'))) {
          await c.openFile(n.path);
          break;
        }
      }
    }
  }

  @override
  void dispose() {
    _logScroll.dispose();
    super.dispose();
  }

  // ---------------- 动作 ----------------

  Future<void> _openFile(String path) async {
    await c.openFile(path);
    if (mounted) setState(() => _mobileTab = 0);
  }

  Future<void> _runPreview({bool fullApk = false}) async {
    setState(() => _mobileTab = 1);
    final res = await IdeBridge.instance.run(fullApk: fullApk, openPreview: true);
    if (mounted && !res.ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.message), duration: const Duration(seconds: 3)),
      );
    }
  }

  Future<void> _loadLesson(IdeLesson lesson) async {
    // 已改过的文件一律不覆盖，整课进系统临时目录预览（工作区保持原样）
    final plan = await planTemplateWrite(c.workspaceDir, lesson.files);
    if (plan.safeToWrite) {
      c.closeLessonPreview();
      await writeTemplateFiles(c.workspaceDir, lesson.files, overwrite: true);
      await c.refreshTree();
      await c.openFile('${c.workspaceDir}/${lesson.targetFile}');
    } else {
      await c.openLessonPreview(lesson.files, targetFile: lesson.targetFile);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('工作区有 ${plan.conflicts.length} 个文件已改动，本次仅临时预览，不会覆盖你的代码'),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    }
    setState(() {
      _currentLesson = lesson;
      _lessonCardCollapsed = false;
      _mobileTab = 0;
    });
    // 加载课程后自动预览一次，像 AIDE 一样一打开就看到界面
    await _runPreview();
  }

  Future<void> _newTemplateProject(bool web) async {
    await writeTemplateFiles(
      c.workspaceDir,
      web ? emptyWebTemplate() : emptyAndroidTemplate(),
      overwrite: false,
    );
    await c.refreshTree();
    setState(() => _currentLesson = null);
    if (web) {
      await c.openFile('${c.workspaceDir}/index.html');
    } else {
      await c.openFile('${c.workspaceDir}/res/layout/main.xml');
    }
    await _runPreview();
  }

  void _goAskAi(String prompt) {
    final full = _contextPrefix() + prompt;
    if (widget.onAskAi != null) {
      widget.onAskAi!(full);
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请返回对话页向 AI 发送此请求')),
        );
      }
    }
  }

  String _contextPrefix() {
    final tab = c.activeTab;
    if (tab == null) return '[来自 IDE · 工作区 ${c.workspaceDir}]\n';
    final sel = c.selectedText;
    var s = '[来自 IDE · 文件 ${c.relOf(tab.path)} · 第 ${c.cursorLine} 行]';
    if (sel.isNotEmpty) {
      s += '\n选中代码：\n```\n$sel\n```\n';
    }
    return '$s\n';
  }

  // ---------------- 加号浮层菜单（照加号面板风格：圆角容器 + 弹性入场 + 分段菜单行） ----------------

  void _showIdeToolsSheet() {
    HapticFeedback.selectionClick();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => _IdeToolsSheet(
        wordWrap: _wordWrap,
        onSelect: (key) {
          Navigator.of(ctx).pop();
          _menuSelected(key);
        },
      ),
    );
  }

  // ---------------- 菜单 / 对话框 ----------------

  Future<void> _newFileDialog() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('新建文件'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: '文件路径（相对当前工作区）', hintText: '例如 res/layout/second.xml'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dctx, ctrl.text.trim()), child: const Text('创建')),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) {
      final full = '${c.workspaceDir}/$name';
      final f = File(full);
      if (!await f.exists()) {
        await f.parent.create(recursive: true);
        await f.writeAsString('');
      }
      await c.refreshTree();
      await _openFile(full);
    }
  }

  void _menuSelected(String key) {
    switch (key) {
      case 'lesson':
        _showLessonSheet();
        break;
      case 'new_android':
        _newTemplateProject(false);
        break;
      case 'new_web':
        _newTemplateProject(true);
        break;
      case 'new_file':
        _newFileDialog();
        break;
      case 'wrap':
        setState(() => _wordWrap = !_wordWrap);
        break;
      case 'font_plus':
        setState(() => _fontSize = (_fontSize + 1).clamp(10.0, 22.0));
        break;
      case 'font_minus':
        setState(() => _fontSize = (_fontSize - 1).clamp(10.0, 22.0));
        break;
      case 'zoom_reset':
        setState(() => _editorScale = 1.0);
        break;
      case 'save_all':
        c.saveAll();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已全部保存')));
        }
        break;
    }
  }

  void _showLessonSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('选择新手课程', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AColors.ink)),
            ),
            ...kIdeLessons.map((l) => ListTile(
                  leading: CircleAvatar(
                    radius: 13,
                    backgroundColor: AColors.accent,
                    child: Text('${l.id}', style: const TextStyle(color: Colors.white, fontSize: 12)),
                  ),
                  title: Text(l.title, style: TextStyle(fontSize: 13, color: AColors.ink)),
                  subtitle: Text(l.subtitle, style: TextStyle(fontSize: 11.5, color: AColors.muted)),
                  trailing: const Text('开始学习', style: TextStyle(fontSize: 12)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _loadLesson(l);
                  },
                )),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  // ---------------- 构建页面 ----------------

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 840;
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AColors.paper,
      drawer: wide
          ? null
          : Drawer(
              width: 300,
              child: SafeArea(
                child: AnimatedBuilder(
                  animation: c,
                  builder: (context, _) => IdeSidebar(
                    controller: c,
                    onOpenFile: _openFile,
                    onLoadLesson: (l) async {
                      Navigator.pop(context);
                      await _loadLesson(l);
                    },
                    onAskAi: (p) {
                      Navigator.pop(context);
                      _goAskAi(p);
                    },
                  ),
                ),
              ),
            ),
      appBar: AppBar(
        backgroundColor: AColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        toolbarHeight: 50,
        // 返回键已去掉：改到底部「问 AI」旁的「返回聊天」按钮（不挤占汉堡菜单位置）。
        automaticallyImplyLeading: false,
        title: Row(
          children: [
            if (wide)
              IconButton(
                tooltip: _showSidebarDesktop ? '收起侧边栏' : '展开侧边栏',
                icon: Icon(Icons.view_sidebar_outlined, size: 20, color: AColors.ink),
                onPressed: () => setState(() => _showSidebarDesktop = !_showSidebarDesktop),
              )
            else
              Builder(
                builder: (ctx) => IconButton(
                  tooltip: '打开文件树侧边栏',
                  icon: Icon(Icons.menu, size: 21, color: AColors.ink),
                  onPressed: () => Scaffold.of(ctx).openDrawer(),
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    widget.sessionLabel.isNotEmpty ? widget.sessionLabel : '代码编辑器',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AColors.ink),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    c.workspaceDir.split('/').last,
                    style: TextStyle(fontSize: 10.5, color: AColors.muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '运行预览',
            onPressed: c.building ? null : () => _runPreview(),
            icon: c.building
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(Icons.play_arrow_rounded, color: Colors.green.shade600, size: 25),
          ),
          IconButton(
            tooltip: '保存当前文件',
            onPressed: () {
              final t = c.activeTab;
              if (t != null) c.saveTab(t.path);
            },
            icon: Icon(Icons.save_outlined, size: 20, color: AColors.ink),
          ),
          IconButton(
            tooltip: '更多功能',
            icon: Icon(Icons.add_circle_outline, size: 23, color: AColors.ink),
            onPressed: _showIdeToolsSheet,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: AColors.lineSoft),
        ),
      ),
      body: Column(
        children: [
          // AI 修改审阅条（AI 在对话里改了代码时出现）
          AnimatedBuilder(
            animation: c,
            builder: (_, __) {
              if (c.pendingChanges.isEmpty) return const SizedBox.shrink();
              return Material(
                color: AColors.accentSoft.withValues(alpha: 0.6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    children: [
                      Icon(Icons.auto_awesome, size: 15, color: AColors.accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'AI 已修改 ${c.pendingChanges.length} 处代码',
                          style: TextStyle(fontSize: 11.5, color: AColors.ink, fontWeight: FontWeight.w600),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                        onPressed: () async {
                          await c.rollbackAiChanges();
                        },
                        child: Text('一键撤销', style: TextStyle(fontSize: 11, color: Colors.redAccent)),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4)),
                        onPressed: c.clearPending,
                        child: Text('保留改动', style: TextStyle(fontSize: 11, color: AColors.accent)),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          Expanded(child: wide ? _buildDesktopBody() : _buildMobileBody()),
          _buildStatusBar(),
        ],
      ),
    );
  }

  // ---------------- 桌面三栏（SplitView 可拖拽） ----------------

  Widget _buildDesktopBody() {
    final left = IdeSidebar(
      controller: c,
      onOpenFile: _openFile,
      onLoadLesson: _loadLesson,
      onAskAi: _goAskAi,
      onCollapse: () => setState(() => _showSidebarDesktop = false),
    );

    final right = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: IdePreviewView(
            controller: c,
            onNextLesson: _currentLesson != null
                ? () {
                    final next = kIdeLessons.where((l) => l.id == _currentLesson!.id + 1).toList();
                    if (next.isNotEmpty) _loadLesson(next.first);
                  }
                : null,
          ),
        ),
        SizedBox(
          height: 180,
          child: _buildLogsPanel(compact: true),
        ),
      ],
    );

    final editor = _buildEditorArea(showLessonCard: true);

    if (!_showSidebarDesktop) {
      return SplitView(
        viewMode: SplitViewMode.Horizontal,
        controller: SplitViewController(weights: const [0.6, 0.4]),
        indicator: SplitIndicator(viewMode: SplitViewMode.Horizontal),
        children: [editor, right],
      );
    }

    return SplitView(
      viewMode: SplitViewMode.Horizontal,
      gripSize: 6,
      controller: SplitViewController(
        weights: const [0.19, 0.43, 0.38],
        limits: [
          WeightLimit(min: 0.14, max: 0.3),
          WeightLimit(min: 0.25, max: 0.6),
          WeightLimit(min: 0.2, max: 0.55),
        ],
      ),
      indicator: SplitIndicator(viewMode: SplitViewMode.Horizontal),
      children: [left, editor, right],
    );
  }

  // ---------------- 手机单列 + 底部三态切换 ----------------

  Widget _buildMobileBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_currentLesson != null && _mobileTab == 0 && MediaQuery.viewInsetsOf(context).bottom <= 100)
          _buildLessonCard(),
        if (_mobileTab == 0 && MediaQuery.viewInsetsOf(context).bottom <= 100) _buildTabBar(),
        Expanded(
          child: IndexedStack(
            index: _mobileTab,
            children: [
              _buildEditorOnly(),
              IdePreviewView(
                controller: c,
                onNextLesson: _currentLesson != null
                    ? () {
                        final next = kIdeLessons.where((l) => l.id == _currentLesson!.id + 1).toList();
                        if (next.isNotEmpty) _loadLesson(next.first);
                      }
                    : null,
              ),
              _buildLogsPanel(),
            ],
          ),
        ),
        Container(
          height: 44,
          decoration: BoxDecoration(
            color: AColors.surface,
            border: Border(top: BorderSide(color: AColors.lineSoft, width: 0.8)),
          ),
          child: Row(
            children: [
              Expanded(child: _bottomTabBtn(0, Icons.code, '代码')),
              Expanded(child: _bottomTabBtn(1, Icons.smartphone_outlined, '实时预览')),
              Expanded(child: _bottomTabBtn(2, Icons.article_outlined, '日志')),
              InkWell(
                onTap: () => _runPreview(fullApk: true),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Icon(Icons.android, size: 16, color: AColors.teal),
                      const SizedBox(width: 4),
                      Text('打包 APK', style: TextStyle(fontSize: 11, color: AColors.teal, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _bottomTabBtn(int idx, IconData icon, String label) {
    final active = _mobileTab == idx;
    return InkWell(
      onTap: () => setState(() => _mobileTab = idx),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 14, color: active ? AColors.accent : AColors.muted),
              const SizedBox(width: 4),
              Text(label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: active ? FontWeight.w700 : FontWeight.normal,
                    color: active ? AColors.accent : AColors.muted,
                  )),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------- 课程引导卡（中文） ----------------

  Widget _buildLessonCard() {
    final l = _currentLesson!;
    // 键盘弹起时自动收成细条，把高度全让给编辑器
    final keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 100;
    final collapsed = _lessonCardCollapsed || keyboardUp;
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: collapsed ? _buildLessonCardBar(l, keyboardUp) : _buildLessonCardFull(l),
    );
  }

  /// 收起态：一行细条，键盘弹起时把全部高度让给编辑器。
  Widget _buildLessonCardBar(IdeLesson l, bool keyboardUp) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 2),
      decoration: BoxDecoration(
        color: const Color(0xFF3478F6),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Row(
        children: [
          Icon(Icons.school_outlined, size: 14, color: Colors.white),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              l.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
          ),
          if (!keyboardUp)
            InkWell(
              onTap: () => setState(() => _lessonCardCollapsed = false),
              child: const Padding(
                padding: EdgeInsets.all(2),
                child: Icon(Icons.expand_more, size: 15, color: Colors.white70),
              ),
            ),
          const SizedBox(width: 4),
          InkWell(
            onTap: () => setState(() => _currentLesson = null),
            child: const Padding(
              padding: EdgeInsets.all(2),
              child: Icon(Icons.close, size: 14, color: Colors.white70),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLessonCardFull(IdeLesson l) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 8, 10, 4),
      decoration: BoxDecoration(
        color: const Color(0xFF3478F6),
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${l.title} · ${l.subtitle}',
                    style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
              ),
              InkWell(
                onTap: () => setState(() => _currentLesson = null),
                child: const Icon(Icons.close, color: Colors.white70, size: 16),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(l.guide, style: const TextStyle(color: Colors.white, fontSize: 11.5, height: 1.45)),
          const SizedBox(height: 8),
          Row(
            children: [
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF2B6CB0),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  minimumSize: Size.zero,
                ),
                onPressed: () => _runPreview(),
                icon: const Icon(Icons.play_arrow, size: 15),
                label: const Text('运行预览', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(l.tip, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 10)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------- 编辑区 ----------------

  Widget _buildEditorArea({required bool showLessonCard}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showLessonCard && _currentLesson != null) _buildLessonCard(),
        if (MediaQuery.viewInsetsOf(context).bottom <= 100) _buildTabBar(),
        Expanded(child: _buildEditorOnly()),
      ],
    );
  }

  Widget _buildTabBar() {
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        if (c.tabs.isEmpty) return const SizedBox(height: 32);
        return Container(
          height: 33,
          color: AColors.surfaceAlt,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: c.tabs.length,
            itemBuilder: (_, i) {
              final t = c.tabs[i];
              final active = c.activeTab?.path == t.path;
              return InkWell(
                onTap: () => c.setActive(t.path),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: active ? AColors.surface : Colors.transparent,
                    border: Border(
                      top: BorderSide(
                        color: active ? AColors.accent : Colors.transparent,
                        width: 2,
                      ),
                      right: BorderSide(color: AColors.lineSoft, width: 0.5),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        IdeHighlight.fileIcon(t.path),
                        size: 13,
                        color: IdeHighlight.fileIconColor(t.path, AColors.muted),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        t.name + (t.dirty ? ' ●' : ''),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: t.dirty ? AColors.accent : (active ? AColors.ink : AColors.muted),
                          fontWeight: active ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        onTap: () {
                          // 先清掉本 Tab 的查找/菜单控制器引用，再关 Tab
                          _findCtrls.remove(t.path)?.dispose();
                          _ctxMenus.remove(t.path);
                          c.closeTab(t.path);
                        },
                        child: Icon(Icons.close, size: 12, color: AColors.faint),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  // ---------------- 双指连续缩放（Listener 自己数触点，不抢 CodeEditor 单指滚动） ----------------

  double _pinchDistance() {
    final pts = _pointers.values.toList();
    if (pts.length < 2) return 0;
    final dx = pts[0].dx - pts[1].dx;
    final dy = pts[0].dy - pts[1].dy;
    return math.sqrt(dx * dx + dy * dy);
  }

  void _onPinchPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 2) {
      _baseScale = _editorScale;
      _pinchBaseline = _pinchDistance();
    }
  }

  void _onPinchPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length < 2) return;
    final d = _pinchDistance();
    final base = _pinchBaseline;
    if (base == null || base < 1) {
      _pinchBaseline = d;
      return;
    }
    final next = (_baseScale * d / base).clamp(0.6, 3.0);
    if ((next - _editorScale).abs() > 0.001) {
      setState(() => _editorScale = next);
    }
  }

  void _onPinchPointerUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2) _pinchBaseline = null;
    if (_pointers.length == 1) {
      // 剩下一指时把基准重置，避免继续拖动触发缩放
      _pinchBaseline = null;
    }
  }

  Widget _buildEditorOnly() {
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) {
        final t = c.activeTab;
        if (t == null) {
          return _emptyEditorWelcome();
        }
        final dark = Theme.of(context).brightness == Brightness.dark;
        return Column(
          children: [
            Expanded(
              child: Listener(
                onPointerDown: (e) {
                  if (e.kind == PointerDeviceKind.touch) {
                    setState(() => _lessonCardCollapsed = true);
                  }
                  _onPinchPointerDown(e);
                },
                onPointerMove: _onPinchPointerMove,
                onPointerUp: _onPinchPointerUp,
                onPointerCancel: _onPinchPointerUp,
                child: Container(
                  color: dark ? const Color(0xFF282C34) : Colors.white,
                  child: CodeEditor(
                    key: ValueKey(t.path),
                    controller: t.controller,
                    findController: _findCtrlOf(t),
                    findBuilder: ideFindBuilder,
                    toolbarController: MobileSelectionToolbarController(
                      builder: ({
                        required BuildContext context,
                        required TextSelectionToolbarAnchors anchors,
                        required CodeLineEditingController controller,
                        required VoidCallback onDismiss,
                        required VoidCallback onRefresh,
                      }) {
                        // 系统横条同款：选中项上方浮出紧凑胶囊，全选后紧跟 AI 选项。
                        // builder 返回的 widget 会被 _SelectionToolbarWrapper 用
                        // CompositedTransformFollower 跟随 toolbarLayerLink，
                        // 所以这里用 Centered 定位在锚点上方，不再自行 Positioned。
                        final sel = controller.selectedText;
                        return Center(
                          child: Transform.translate(
                            offset: const Offset(0, -46),
                            child: Material(
                              elevation: 8,
                              color: const Color(0xFF2B2D30),
                              borderRadius: BorderRadius.circular(24),
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _selectionBarBtn('复制', () {
                                      controller.copy();
                                      onDismiss();
                                    }),
                                    _selectionBarBtn('全选', () {
                                      controller.selectAll();
                                      onDismiss();
                                    }),
                                    _selectionBarBtn(sel.trim().isEmpty ? '问 AI' : '问 AI 解释', () {
                                      onDismiss();
                                      _ctxMenuOf(t).onAskAi?.call(sel);
                                    }, highlight: true),
                                    _selectionBarBtn('查找', () {
                                      onDismiss();
                                      _findCtrlOf(t).findMode();
                                    }),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    autofocus: false,
                    wordWrap: _wordWrap,
                    onChanged: (_) {
                      // dirty 圆点已在 controller listener 里触发
                    },
                    style: IdeHighlight.style(
                      path: t.path,
                      dark: dark,
                      backgroundColor: dark ? const Color(0xFF282C34) : Colors.white,
                      textColor: dark ? const Color(0xFFABB2BF) : const Color(0xFF24292F),
                      accentColor: AColors.accent,
                      lineColor: AColors.line,
                      fontSize: _effectiveFontSize,
                    ),
                    indicatorBuilder: (context, editingController, chunkController, notifier) {
                      return Row(
                        children: [
                          DefaultCodeLineNumber(
                            controller: editingController,
                            notifier: notifier,
                            textStyle: TextStyle(fontSize: (_effectiveFontSize - 2).clamp(5.0, 46.0), color: AColors.faint),
                          ),
                          Container(width: 1, color: AColors.lineSoft),
                        ],
                      );
                    },
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ),
            ),
            // 编辑器底部快捷操作条（中文）
            Container(
              height: 32,
              color: AColors.surfaceAlt,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Text(IdeHighlight.languageLabel(t.path),
                      style: TextStyle(fontSize: 10.5, color: AColors.muted)),
                  const SizedBox(width: 12),
                  TextButton(
                    style: TextButton.styleFrom(minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2)),
                    onPressed: () => c.saveTab(t.path),
                    child: Text(t.dirty ? '保存（未保存）' : '保存', style: TextStyle(fontSize: 10.5, color: AColors.accent)),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2)),
                    onPressed: () => _findCtrlOf(t).findMode(),
                    child: Text('查找', style: TextStyle(fontSize: 10.5, color: AColors.muted)),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2)),
                    onPressed: () => _goAskAi('请帮我看看当前这个文件写得怎么样，有问题直接帮我改好'),
                    child: Text('问 AI', style: TextStyle(fontSize: 10.5, color: AColors.muted)),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(minimumSize: Size.zero, padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2)),
                    onPressed: widget.onBack,
                    child: Text('返回聊天', style: TextStyle(fontSize: 10.5, color: AColors.accent, fontWeight: FontWeight.w600)),
                  ),
                  const Spacer(),
                  if (c.lastErrors.isNotEmpty)
                    Text('${c.lastErrors.length} 个错误', style: const TextStyle(fontSize: 10.5, color: Colors.redAccent)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _emptyEditorWelcome() {
    return Container(
      color: AColors.surface,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.code_rounded, size: 48, color: AColors.accent.withValues(alpha: 0.5)),
          const SizedBox(height: 14),
          Text('代码编辑器', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AColors.ink)),
          const SizedBox(height: 6),
          Text('当前工作区：\n${c.workspaceDir}',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: AColors.muted)),
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: AColors.accent),
                onPressed: () => _loadLesson(kIdeLessons.first),
                icon: const Icon(Icons.school_outlined, size: 16),
                label: const Text('开始新手第一课'),
              ),
              OutlinedButton.icon(
                onPressed: () => _newTemplateProject(true),
                icon: const Icon(Icons.language, size: 16),
                label: const Text('新建网页项目'),
              ),
              OutlinedButton.icon(
                onPressed: () => _newTemplateProject(false),
                icon: const Icon(Icons.android, size: 16),
                label: const Text('新建安卓项目'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------- 日志面板 ----------------

  Widget _buildLogsPanel({bool compact = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 30,
          color: AColors.surfaceAlt,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Icon(Icons.terminal, size: 13, color: AColors.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text('运行日志', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AColors.ink)),
              ),
              InkWell(
                onTap: () => _runPreview(fullApk: true),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text('完整打包 APK', style: TextStyle(fontSize: 10.5, color: AColors.teal)),
                ),
              ),
              InkWell(
                onTap: c.clearLogs,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(Icons.delete_sweep_outlined, size: 14, color: AColors.muted),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: AnimatedBuilder(
            animation: c,
            builder: (context, _) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (_logScroll.hasClients) {
                  _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
                }
              });
              return Container(
                color: const Color(0xFF1E1F22),
                child: ListView.builder(
                  controller: _logScroll,
                  padding: const EdgeInsets.all(8),
                  itemCount: c.logs.isEmpty ? 1 : c.logs.length,
                  itemBuilder: (_, i) {
                    if (c.logs.isEmpty) {
                      return const Text('暂无日志。点右上角 ▶ 运行预览查看输出。',
                          style: TextStyle(fontSize: 11, color: Colors.grey));
                    }
                    final line = c.logs[i];
                    final isErr = line.contains('失败') || line.contains('error') || line.contains('Error') || line.contains('IDE_ERROR');
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        line,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: compact ? 10 : 11,
                          height: 1.4,
                          color: isErr ? const Color(0xFFFF6B6B) : const Color(0xFFD4D4D4),
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ---------------- 状态栏（VS Code 风格） ----------------

  Widget _buildStatusBar() {
    return Container(
      height: 24,
      color: AColors.accent,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          Icon(Icons.code, size: 12, color: Colors.white),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              '${c.activeTab != null ? IdeHighlight.languageLabel(c.activeTab!.path) : "就绪"} · 行 ${c.cursorLine}',
              style: const TextStyle(fontSize: 10.5, color: Colors.white),
            ),
          ),
          Flexible(
            child: Text(
              c.workspaceDir,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10, color: Colors.white70),
            ),
          ),
        ],
      ),
    );
  }
}

/// IDE 加号浮层菜单 —— 照加号面板（chat_tools_sheet）同款：
///   圆角16容器 + 弹簧入场 + 10.5sp 段标题 + 28dp 圆角8图标底 + 12.5sp 标题 + 10.5sp 副标题
///   逐项错峰入场，彻底替换系统 PopupMenuButton 的大字丑菜单。
/// 选中横条按钮（系统工具栏同款紧凑胶囊，AI 项高亮）。
Widget _selectionBarBtn(String label, VoidCallback onTap, {bool highlight = false}) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (highlight) ...[
              Icon(Icons.auto_awesome, size: 14, color: AColors.accent),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: highlight ? FontWeight.w600 : FontWeight.w400,
                color: highlight ? AColors.accent : Colors.white,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _IdeToolsSheet extends StatefulWidget {
  const _IdeToolsSheet({required this.wordWrap, required this.onSelect});
  final bool wordWrap;
  final void Function(String key) onSelect;

  @override
  State<_IdeToolsSheet> createState() => _IdeToolsSheetState();
}

class _IdeToolsSheetState extends State<_IdeToolsSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  )..forward();

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = _anim.value.clamp(0.0, 1.08);
    final s = (0.90 + 0.10 * t).clamp(0.2, 1.06);
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, child) => Opacity(
        opacity: (t / 0.22).clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, 10.0 * (1.0 - t)),
          child: Transform.scale(
            scale: s,
            alignment: Alignment.bottomCenter,
            child: child,
          ),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.only(
          left: 10,
          right: 10,
          bottom: MediaQuery.of(context).padding.bottom + 10,
        ),
        child: Material(
          color: AColors.surface,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 460),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _label('项目'),
                  _row(0, Icons.school_outlined, '新手课程', '加载课程示例（已改动文件只临时预览）', 'lesson'),
                  _row(1, Icons.android_outlined, '新建安卓界面模板', '创建 AndroidManifest + res/layout/main.xml', 'new_android'),
                  _row(2, Icons.language, '新建网页模板（0 构建）', '创建 index.html，点 ▶ 瞬间刷新', 'new_web'),
                  _row(3, Icons.note_add_outlined, '新建文件', '在当前工作区新建任意路径文件', 'new_file'),
                  const SizedBox(height: 5),
                  Divider(height: 1, color: AColors.line.withValues(alpha: 0.45)),
                  const SizedBox(height: 5),
                  _label('编辑'),
                  _row(4, Icons.wrap_text, widget.wordWrap ? '关闭自动换行' : '开启自动换行', '切换长行是否折行显示', 'wrap'),
                  _row(5, Icons.zoom_in, '增大字号', '当前字号基础上 +1', 'font_plus'),
                  _row(6, Icons.zoom_out, '减小字号', '当前字号基础上 -1', 'font_minus'),
                  _row(7, Icons.aspect_ratio, '重置双指缩放', '把双指缩放倍数归回 1.0', 'zoom_reset'),
                  const SizedBox(height: 5),
                  Divider(height: 1, color: AColors.line.withValues(alpha: 0.45)),
                  const SizedBox(height: 5),
                  _label('保存'),
                  _row(8, Icons.save_outlined, '全部保存', '保存所有未保存的编辑器标签', 'save_all'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _label(String label) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.35,
            color: AColors.muted.withValues(alpha: 0.72),
          ),
        ),
      );

  Widget _row(int index, IconData icon, String title, String subtitle, String key) {
    final start = (0.06 + index * 0.035).clamp(0.0, 0.45);
    final end = (start + 0.50).clamp(0.1, 1.0);
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, child) {
        final localT = Curves.easeOutCubic.transform(
          ((_anim.value - start) / (end - start)).clamp(0.0, 1.0),
        );
        return Opacity(
          opacity: localT,
          child: Transform.translate(
            offset: Offset(0, (1.0 - localT) * 7.0),
            child: child,
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(9),
            onTap: () {
              HapticFeedback.selectionClick();
              widget.onSelect(key);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: AColors.surfaceAlt,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Center(child: Icon(icon, size: 15, color: AColors.muted)),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: AColors.ink)),
                        Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10.5, color: AColors.muted.withValues(alpha: 0.78))),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, size: 16, color: AColors.muted.withValues(alpha: 0.65)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}