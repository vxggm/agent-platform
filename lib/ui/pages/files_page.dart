// 工作区文件管理器 —— AI 工作区专用，不是通用系统文件管理器。
//
// 【2026-12-07 推倒重做】旧的用 unified_file_picker 的"选择模式"壳，
//   结果：英文界面（Select files / X / Select）、双层顶栏（外面"文件"+里面
//   "X Select files"）、点 X 直接 pop 整个路由导致 APK 黑屏、点文件黑屏无打开方式。
//   主人明确：这是"专门管 AI 工作区"的，要中文本土化、单顶栏、特殊化。
//
// 【新设计】
//   · 根 = 当前会话的 AI 工作区（WorkspaceStore.current / forSession），
//     默认只在 App 私有工作区目录内浏览，不暴露整个手机目录。
//   · 单顶栏（QScaffold 一套），中文，面包屑路径。
//   · 内置打开方式：
//       文本/代码 → 内置文本编辑器（可改可存）
//       图片     → 内置图片查看器（缩放/左右切换）
//       视频     → 内置视频播放器（外接 video_player 或系统兜底）
//       其它格式 → 转交系统应用（Intent.ACTION_VIEW / url_launcher）
//   · 顶部可切换工作区（多会话工作区下拉）。
//   · 新建文件夹 / 新建文件 / 重命名 / 删除 / 搜索。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../../data/session_store.dart';
import '../../data/workspace_store.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

enum FileKind {
  folder('文件夹'),
  text('文本'),
  code('代码'),
  image('图片'),
  video('视频'),
  audio('音频'),
  archive('压缩包'),
  apk('安装包'),
  other('其他');

  const FileKind(this.label);
  final String label;

  IconData get icon {
    switch (this) {
      case FileKind.folder:
        return Icons.folder_rounded;
      case FileKind.text:
        return Icons.description_outlined;
      case FileKind.code:
        return Icons.code;
      case FileKind.image:
        return Icons.image_outlined;
      case FileKind.video:
        return Icons.movie_outlined;
      case FileKind.audio:
        return Icons.audiotrack_outlined;
      case FileKind.archive:
        return Icons.folder_zip_outlined;
      case FileKind.apk:
        return Icons.android;
      case FileKind.other:
        return Icons.insert_drive_file_outlined;
    }
  }

  Color get color {
    switch (this) {
      case FileKind.folder:
        return const Color(0xFFE8A33D);
      case FileKind.code:
        return const Color(0xFF61AFEF);
      case FileKind.image:
        return const Color(0xFFE8508C);
      case FileKind.video:
        return const Color(0xFFC678DD);
      case FileKind.audio:
        return const Color(0xFF56B6C2);
      case FileKind.archive:
        return const Color(0xFFB4A36B);
      case FileKind.apk:
        return const Color(0xFF98C379);
      default:
        return const Color(0xFF8B93A6);
    }
  }

  static FileKind fromName(String name, {bool isDir = false}) {
    if (isDir) return FileKind.folder;
    final lower = name.toLowerCase();
    final dot = lower.lastIndexOf('.');
    final ext = dot < 0 ? '' : lower.substring(dot + 1);
    const map = <String, FileKind>{
      'txt': FileKind.text,
      'md': FileKind.text,
      'log': FileKind.text,
      'csv': FileKind.text,
      'json': FileKind.code,
      'yaml': FileKind.code,
      'yml': FileKind.code,
      'xml': FileKind.code,
      'kt': FileKind.code,
      'java': FileKind.code,
      'dart': FileKind.code,
      'py': FileKind.code,
      'js': FileKind.code,
      'ts': FileKind.code,
      'c': FileKind.code,
      'cpp': FileKind.code,
      'h': FileKind.code,
      'sh': FileKind.code,
      'jpg': FileKind.image,
      'jpeg': FileKind.image,
      'png': FileKind.image,
      'gif': FileKind.image,
      'webp': FileKind.image,
      'bmp': FileKind.image,
      'mp4': FileKind.video,
      'mkv': FileKind.video,
      'avi': FileKind.video,
      'mov': FileKind.video,
      'webm': FileKind.video,
      'mp3': FileKind.audio,
      'wav': FileKind.audio,
      'flac': FileKind.audio,
      'm4a': FileKind.audio,
      'zip': FileKind.archive,
      'gz': FileKind.archive,
      '7z': FileKind.archive,
      'tar': FileKind.archive,
      'rar': FileKind.archive,
      'apk': FileKind.apk,
    };
    return map[ext] ?? FileKind.other;
  }
}

/// 保留旧模型（其它模块可能引用）。
class FileEntry {
  const FileEntry({
    required this.name,
    this.isDir = false,
    this.sizeBytes = 0,
    this.modifiedLabel,
    this.path,
  });

  final String name;
  final bool isDir;
  final int sizeBytes;
  final String? modifiedLabel;
  final String? path;

  FileKind get kind => FileKind.fromName(name, isDir: isDir);

  @override
  String toString() => name;
}

class FilesPage extends StatefulWidget {
  const FilesPage({
    super.key,
    this.onBack,
    this.pathSegments = const [],
    this.entries = const [],
    this.onOpenDir,
    this.onOpenFile,
    this.onJumpTo,
    this.onNewFolder,
    this.onRefresh,
    this.loading = false,
    this.initialDirectory,
    this.sessionId,
  });

  final VoidCallback? onBack;
  final List<String> pathSegments;
  final List<FileEntry> entries;
  final ValueChanged<FileEntry>? onOpenDir;
  final ValueChanged<FileEntry>? onOpenFile;
  final ValueChanged<int>? onJumpTo;
  final VoidCallback? onNewFolder;
  final VoidCallback? onRefresh;
  final bool loading;
  final String? initialDirectory;

  /// 【2026-12-11】当前会话 id：文件页据此定位到该会话的工作区（加号进来时传）。
  final String? sessionId;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  /// Web 或桌面端（Windows/macOS/Linux）：内置查看器不用，转交系统。
  bool get _isDesktop =>
      kIsWeb ||
      (!Platform.isAndroid && !Platform.isIOS);

  String _root = '';
  String _current = '';
  List<Workspace> _workspaces = const [];
  String _workspaceId = '';
  List<FileSystemEntity> _items = const [];
  bool _loading = true;
  String? _error;
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _boot();
  }

  /// 工作区的可辨识名字：会话工作区用会话标题，手动工作区用自身 name。
  /// 【2026-12-11】之前下拉主标题全是"对话工作区"，没区分度。
  String _displayNameFor(Workspace w) {
    final t = _wsStats[w.id]?.title;
    if (t != null && t.trim().isNotEmpty) return t;
    if (w.name.trim().isNotEmpty && w.name != '对话工作区') return w.name;
    return w.sessionId == null ? (w.name.isEmpty ? '手动工作区' : w.name) : '对话工作区 ${w.id}';
  }

  /// 算全部工作区统计（有上限，避免巨型工作区把 UI 卡死）。
  ///
  /// 【必须是 State 方法】末尾要 setState 刷新 UI。
  /// 【`_WsStat` 必须是顶层类】Dart 不允许类嵌套声明 ——
  ///   上一版把 class 塞进本类里，analyze 过了但 kernel_snapshot 炸，
  ///   8 个平台全挂（run#243 的失败原因）。
  Future<void> _computeAllStats() async {
    for (final w in _workspaces) {
      if (_wsStats.containsKey(w.id)) continue;
      var files = 0;
      var bytes = 0;
      try {
        final dir = Directory(w.path);
        if (await dir.exists()) {
          await for (final e
              in dir.list(recursive: true, followLinks: false)) {
            if (e is File) {
              files++;
              try {
                bytes += await e.length();
              } catch (_) {}
            }
            if (files > 2000) break; // 够用了，别把大工作区扫穿
          }
        }
      } catch (_) {}
      String? title;
      if (w.sessionId != null) title = await _sessionTitleOf(w.sessionId!);
      _wsStats[w.id] = _WsStat(files: files, bytes: bytes, title: title);
    }
    if (mounted) setState(() {});
  }

  Future<void> _boot() async {
    setState(() => _loading = true);
    try {
      await WorkspaceStore.instance.ensureLoaded();
      final support = await getApplicationSupportDirectory();
      await WorkspaceStore.instance.initBase(support.path);
      await WorkspaceStore.instance.ensureLoaded();
      final list = WorkspaceStore.instance.all;
      final cur = list.isEmpty ? null : WorkspaceStore.instance.current;
      // 【2026-12-11】优先定位到当前会话工作区（加号传进来的 initialDirectory /
      // sessionId），否则退回 WorkspaceStore.current。之前跟当前对话对不上。
      Workspace? target;
      if (widget.initialDirectory != null && widget.initialDirectory!.isNotEmpty) {
        for (final w in list) {
          if (w.path == widget.initialDirectory) { target = w; break; }
        }
      }
      target ??= (widget.sessionId != null && widget.sessionId!.isNotEmpty)
          ? list.where((w) => w.sessionId == widget.sessionId).firstOrNull
          : null;
      target ??= cur ?? (list.isEmpty ? null : list.first);
      if (target == null) {
        throw StateError('没有工作区');
      }
      // 【2026-12-12 修 run#284 编译错】target 是 Workspace?，虽然上面 throw
      //   了 null，但 Dart 流分析对 setState 闭包内访问外层局部变量**不做非空提升**
      //   （promotion 不跨闭包），所以 target.id/.path 报 "potentially null"。
      //   进闭包前用 `!` 固化成非空局部变量即可。
      final tgt = target;
      if (!mounted) return;
      setState(() {
        _workspaces = list;
        _workspaceId = tgt.id;
        _root = tgt.path;
        _current = widget.initialDirectory ?? tgt.path;
      });
      await _loadDir();
      // 后台算一次统计，让选择器一打开就有「N 个文件 · 大小」而不是
      // 一片「统计中…」。算完自己 setState。
      unawaited(_computeAllStats());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '工作区加载失败：$e';
        _loading = false;
      });
    }
  }

  Future<void> _switchWorkspace(String id) async {
    await WorkspaceStore.instance.select(id);
    final ws = WorkspaceStore.instance.current;
    if (ws == null || !mounted) return;
    setState(() {
      _workspaceId = id;
      _root = ws.path;
      _current = ws.path;
    });
    await _loadDir();
  }

  Future<void> _loadDir() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final dir = Directory(_current);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final ents = await dir.list(followLinks: false).toList();
      ents.sort((a, b) {
        final ad = a is Directory;
        final bd = b is Directory;
        if (ad != bd) return ad ? -1 : 1;
        return a.path.split(Platform.pathSeparator).last.toLowerCase().compareTo(
            b.path.split(Platform.pathSeparator).last.toLowerCase());
      });
      if (!mounted) return;
      setState(() {
        _items = ents;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '读取失败：$e';
        _loading = false;
      });
    }
  }

  /// 面包屑中每一段的路径。
  List<(String, String)> get _crumbs {
    if (_root.isEmpty || !_current.startsWith(_root)) {
      return [('工作区', _current)];
    }
    final rel = _current.substring(_root.length).replaceAll(r'\', '/');
    final out = <(String, String)>[('工作区', _root)];
    var acc = _root;
    for (final seg in rel.split('/').where((s) => s.isNotEmpty)) {
      acc = '$acc${Platform.pathSeparator}$seg';
      out.add((seg, acc));
    }
    return out;
  }

  bool _insideRoot(String path) {
    if (_root.isEmpty) return false;
    final r = _root.replaceAll(r'\', '/');
    final p = path.replaceAll(r'\', '/');
    return p == r || p.startsWith('$r/');
  }

  void _enter(FileSystemEntity e) {
    if (e is Directory) {
      setState(() => _current = e.path);
      _loadDir();
      return;
    }
    // 【桌面端/Windows/macOS/Linux】内置文本编辑/图片/视频查看在这些平台
    // 体验不好（尤其视频解码），主人定案：全部转交系统文件管理器/默认应用。
    if (_isDesktop) {
      _openExternal(e.path);
      return;
    }
    final kind = FileKind.fromName(e.path.split(Platform.pathSeparator).last);
    switch (kind) {
      case FileKind.text:
      case FileKind.code:
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => TextEditorPage(path: e.path),
        ));
        break;
      case FileKind.image:
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ImageViewerPage(
            paths: _items
                .where((x) => x is File &&
                    FileKind.fromName(x.path.split(Platform.pathSeparator).last) ==
                        FileKind.image)
                .map((x) => x.path)
                .toList(),
            initial: e.path,
          ),
        ));
        break;
      case FileKind.video:
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => VideoViewerPage(path: e.path),
        ));
        break;
      default:
        _openExternal(e.path);
    }
  }

  Future<void> _openExternal(String path) async {
    // 【2026-12-07 修 FileUriExposedException】照 Operit2 的 AndroidFileOpener：
    //   App 私有目录（/data/user/0/.../files/workspaces/...）的 file:// URI 交给
    //   外部应用会直接触发 StrictMode FileUriExposedException 崩溃（主人实测
    //   helloworld.apk → 系统安装器）。正解走原生 MethodChannel，由
    //   OperitOpenFileProvider 生成 content:// URI + 精确读取授权。
    try {
      if (!kIsWeb && Platform.isAndroid) {
        const channel = MethodChannel('workspace2/open_file');
        final ok = await channel.invokeMethod<bool>('open', {'path': path});
        if (ok != true && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('没有找到可以打开该文件的应用')),
          );
        }
        return;
      }
      // 非 Android（桌面/Web）：url_launcher 走系统默认应用，无 FileUriExposed 风险。
      final ok = await launchUrl(Uri.file(path),
          mode: LaunchMode.externalApplication);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有找到可以打开该文件的应用')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('打开失败：$e')),
        );
      }
    }
  }

  Future<void> _create({required bool dir}) async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(dir ? '新建文件夹' : '新建文件'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            hintText: dir ? '文件夹名' : '文件名（含扩展名）',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, ctrl.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    if (name.contains('/') || name.contains('\\')) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('名称不能包含路径分隔符')),
        );
      }
      return;
    }
    final target = '$_current${Platform.pathSeparator}$name';
    try {
      if (dir) {
        await Directory(target).create();
      } else {
        final f = File(target);
        if (await f.exists()) throw StateError('文件已存在');
        await f.writeAsString('');
      }
      await _loadDir();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('创建失败：$e')),
        );
      }
    }
  }

  Future<void> _rename(FileSystemEntity e) async {
    final oldName = e.path.split(Platform.pathSeparator).last;
    final ctrl = TextEditingController(text: oldName);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(context, ctrl.text.trim()),
              child: const Text('保存')),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == oldName) return;
    if (name.contains('/') || name.contains('\\')) return;
    try {
      final target = '$_current${Platform.pathSeparator}$name';
      if (e is Directory) {
        await e.rename(target);
      } else {
        await File(e.path).rename(target);
      }
      await _loadDir();
    } catch (e2) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('重命名失败：$e2')),
        );
      }
    }
  }

  Future<void> _delete(FileSystemEntity e) async {
    final name = e.path.split(Platform.pathSeparator).last;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('删除'),
        content: Text('确定删除「$name」？此操作不可撤销。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (ok != true) return;
    // 只允许删工作区内的东西，防误删
    if (!_insideRoot(e.path)) return;
    try {
      if (e is Directory) {
        await e.delete(recursive: true);
      } else {
        await File(e.path).delete();
      }
      await _loadDir();
    } catch (e2) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('删除失败：$e2')),
        );
      }
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wsName = _workspaces
            .where((w) => w.id == _workspaceId)
            .map((w) => _displayNameFor(w))
            .firstOrNull ??
        'AI 工作区';
    return QScaffold(
      title: '工作区文件',
      subtitle: wsName,
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: Icons.create_new_folder_outlined,
          tooltip: '新建文件夹',
          background: Colors.transparent,
          onTap: () => _create(dir: true),
        ),
        QIconButton(
          icon: Icons.note_add_outlined,
          tooltip: '新建文件',
          background: Colors.transparent,
          onTap: () => _create(dir: false),
        ),
        QIconButton(
          icon: Icons.refresh,
          tooltip: '刷新',
          background: Colors.transparent,
          onTap: _loadDir,
        ),
      ],
      child: Column(
        children: [
          _toolbar(wsName),
          const SizedBox(height: QSpace.sm),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  /// 工作区选择器 —— 替代原来的裸 DropdownButton。
///
/// 【为什么重做】
///   原实现是 `DropdownButton<String>`，只渲染 `w.name`。而所有会话工作区
///   的名字都叫「对话工作区」（见 WorkspaceStore.forSession），所以下拉里
///   一列完全相同的文字 —— 主人原话「一点区分能力都没有」。
///
/// 【区分维度（都是本地可算的，不需要额外索引）】
///   · 会话标题：sessionId → SessionStore 的标题（真正的辨识信息）
///   · 文件数 + 总大小：一眼看出这个工作区是空的还是有东西
///   · 相对时间：最近用过的排前面
///   · 类型徽标：会话专属 / 手动通用
///
/// 【交互】点当前项 → 底部弹层列出全部工作区（带上面这些信息）→ 点一条切换。
Widget _workspaceSelector(String wsName) {
  return GestureDetector(
    onTap: _showWorkspacePicker,
    child: Container(
      padding: const EdgeInsets.symmetric(
          horizontal: QSpace.md, vertical: 9),
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: BorderRadius.circular(QRadius.input),
        border: Border.all(color: AColors.lineSoft),
      ),
      child: Row(
        children: [
          Icon(Icons.folder_special_outlined,
              size: 16, color: AColors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  wsName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AColors.ink),
                ),
                Text(
                  _wsSummary(_currentWorkspace),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: AColors.muted),
                ),
              ],
            ),
          ),
          Text('${_workspaces.length}',
              style: TextStyle(fontSize: 11, color: AColors.faint)),
          const SizedBox(width: 4),
          Icon(Icons.unfold_more, size: 16, color: AColors.muted),
        ],
      ),
    ),
  );
}

Workspace? get _currentWorkspace =>
    _workspaces.where((w) => w.id == _workspaceId).firstOrNull;

/// 一个工作区的摘要行：类型 · N 个文件 · 大小 · 相对时间。
String _wsSummary(Workspace? w) {
  if (w == null) return '未选择';
  final stat = _wsStats[w.id];
  if (stat == null) {
    return w.sessionId == null ? '通用工作区' : '会话专属 · 统计中…';
  }
  final kind = w.sessionId == null ? '通用' : '会话专属';
  final parts = <String>[
    kind,
    '${stat.files} 个文件',
    if (stat.bytes > 0) _fmtBytes(stat.bytes),
    _fmtAgo(w.createdAt),
  ];
  return parts.join(' · ');
}

String _fmtBytes(int b) {
  if (b >= 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)}MB';
  if (b >= 1024) return '${(b / 1024).toStringAsFixed(0)}KB';
  return '${b}B';
}

String _fmtAgo(int ms) {
  if (ms <= 0) return '';
  final d =
      DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (d.inDays >= 30) return '${(d.inDays / 30).floor()}月前';
  if (d.inDays >= 1) return '${d.inDays}天前';
  if (d.inHours >= 1) return '${d.inHours}小时前';
  if (d.inMinutes >= 1) return '${d.inMinutes}分钟前';
  return '刚刚';
}

/// 点当前项弹出工作区选择器（底部弹层，带统计与会话标题）。
Future<void> _showWorkspacePicker() async {
  // 先把统计算好，弹层里直接显示，避免打开时一片「统计中…」
  await _computeAllStats();
  if (!mounted) return;
  final picked = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: AColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(QRadius.sheet)),
    ),
    builder: (_) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: QSpace.sm),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: AColors.lineSoft,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
          const SizedBox(height: QSpace.md),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
            child: Row(
              children: [
                Text('切换工作区',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AColors.ink)),
                const Spacer(),
                Text('${_workspaces.length} 个',
                    style: TextStyle(fontSize: 11.5, color: AColors.faint)),
              ],
            ),
          ),
          const SizedBox(height: QSpace.sm),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(
                  horizontal: QSpace.page, vertical: QSpace.xs),
              itemCount: _workspaces.length,
              itemBuilder: (_, i) {
                final w = _workspaces[i];
                final selected = w.id == _workspaceId;
                final stat = _wsStats[w.id];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(QRadius.input),
                    onTap: () => Navigator.of(context).pop(w.id),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: QSpace.md, vertical: 10),
                      decoration: BoxDecoration(
                        color: selected
                            ? AColors.accent.withValues(alpha: 0.10)
                            : AColors.surfaceAlt.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(QRadius.input),
                        border: Border.all(
                          color: selected
                              ? AColors.accent.withValues(alpha: 0.45)
                              : AColors.lineSoft.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            w.sessionId == null
                                ? Icons.folder_outlined
                                : Icons.chat_bubble_outline,
                            size: 18,
                            color: selected
                                ? AColors.accent
                                : AColors.muted,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  w.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: selected
                                        ? AColors.accent
                                        : AColors.ink,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _wsSummary(w),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      color: AColors.muted),
                                ),
                                // 会话标题（真正的辨识信息）
                                if (w.sessionId != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      '会话：${_wsStats[w.id]?.title ?? w.sessionId}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 10,
                                          color: AColors.faint),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (stat != null && stat.files > 0)
                            Text('${stat.files}',
                                style: TextStyle(
                                    fontSize: 11, color: AColors.faint)),
                          if (selected) ...[
                            const SizedBox(width: 6),
                            Icon(Icons.check,
                                size: 15, color: AColors.accent),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: QSpace.sm),
        ],
      ),
    ),
  );
  if (picked != null && picked != _workspaceId) {
    await _switchWorkspace(picked);
  }
  }

Widget _toolbar(String wsName) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _workspaceSelector(wsName),
          const SizedBox(height: QSpace.sm),
          // 面包屑（单顶栏，不再有外面一层"文件"+里面一层"Select files"）
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < _crumbs.length; i++) ...[
                  if (i > 0) Icon(Icons.chevron_right, size: 14, color: AColors.faint),
                  GestureDetector(
                    onTap: () {
                      setState(() => _current = _crumbs[i].$2);
                      _loadDir();
                    },
                    child: Text(
                      _crumbs[i].$1,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: i == _crumbs.length - 1
                            ? AColors.accent
                            : AColors.muted,
                        fontWeight: i == _crumbs.length - 1
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    // 【2026-12-07】目录切换过渡：内容用 AnimatedSwitcher 淡入+微缩放，
    // 主人吐槽"一点过渡动画都没有"。
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1.0).animate(anim),
          child: child,
        ),
      ),
      child: _bodyContent(),
    );
  }

  Widget _bodyContent() {
    if (_loading) {
      return const Center(
        key: ValueKey('loading'),
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (_error != null) {
      return QEmpty(
        key: const ValueKey('error'),
        icon: Icons.error_outline,
        text: _error!,
        action: QButton(
          label: '重试',
          onTap: _boot,
          style: QButtonStyle.tonal,
        ),
      );
    }
    // 搜索过滤
    final q = _searchCtrl.text.trim().toLowerCase();
    final shown = q.isEmpty
        ? _items
        : _items
            .where((e) => e.path
                .split(Platform.pathSeparator)
                .last
                .toLowerCase()
                .contains(q))
            .toList();
    if (shown.isEmpty) {
      return QEmpty(
        key: ValueKey('empty-${_current}-$q'),
        icon: Icons.folder_off_outlined,
        text: q.isEmpty ? '这个工作区是空的' : '没有匹配的文件',
      );
    }
    return ListView.separated(
      key: ValueKey(_current), // 目录切换时整列表重建 → AnimatedSwitcher 过渡
      padding: const EdgeInsets.fromLTRB(
        QSpace.page,
        0,
        QSpace.page,
        QSpace.xxl,
      ),
      itemCount: shown.length,
      separatorBuilder: (_, __) => Divider(height: 1, color: AColors.lineSoft),
      itemBuilder: (_, i) => _StaggerIn(
        index: i,
        child: _row(shown[i]),
      ),
    );
  }

  Widget _row(FileSystemEntity e) {
    final isDir = e is Directory;
    final name = e.path.split(Platform.pathSeparator).last;
    final kind = FileKind.fromName(name, isDir: isDir);
    return InkWell(
      onTap: () => _enter(e),
      onLongPress: () => _showActions(e),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: kind.color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(kind.icon, size: 22, color: kind.color),
            ),
            const SizedBox(width: QSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AColors.ink),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    isDir
                        ? '文件夹'
                        : '${kind.label} · ${_sizeOf(e as File)}',
                    style: TextStyle(fontSize: 11, color: AColors.faint),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: Icon(Icons.more_vert, size: 18, color: AColors.muted),
              onPressed: () => _showActions(e),
            ),
          ],
        ),
      ),
    );
  }

  void _showActions(FileSystemEntity e) {
    final name = e.path.split(Platform.pathSeparator).last;
    showModalBottomSheet(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('$name',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AColors.ink)),
            ),
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('打开'),
              onTap: () {
                Navigator.pop(context);
                _enter(e);
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('重命名'),
              onTap: () {
                Navigator.pop(context);
                _rename(e);
              },
            ),
            // 【2026-12-07】文件搬运：复制 / 移动到指定目录
            ListTile(
              leading: const Icon(Icons.content_copy_outlined),
              title: const Text('复制到…'),
              onTap: () {
                Navigator.pop(context);
                _transfer(e, move: false);
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outlined),
              title: const Text('移动到…'),
              onTap: () {
                Navigator.pop(context);
                _transfer(e, move: true);
              },
            ),
            if (e is! Directory)
              ListTile(
                leading: const Icon(Icons.share_outlined),
                title: const Text('用其他应用打开'),
                onTap: () {
                  Navigator.pop(context);
                  _openExternal(e.path);
                },
              ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: AColors.danger),
              title: Text('删除', style: TextStyle(color: AColors.danger)),
              onTap: () {
                Navigator.pop(context);
                _delete(e);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 复制 / 移动文件到目标目录（主人：「连文件搬运都做不到吗」）。
  Future<void> _transfer(FileSystemEntity e, {required bool move}) async {
    final srcName = e.path.split(Platform.pathSeparator).last;
    // 选目标目录：只允许工作区内（防止把工作区文件搬到系统目录）
    final picker = await showDialog<String>(
      context: context,
      builder: (_) => _DirPickerDialog(root: _root, current: _current),
    );
    if (picker == null || picker.isEmpty) return;
    if (!_insideRoot(picker)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('只能搬运到当前工作区内')),
        );
      }
      return;
    }
    final dest = '$picker${Platform.pathSeparator}$srcName';
    if (dest == e.path) return;
    try {
      if (e is Directory) {
        if (move) {
          await e.rename(dest);
        } else {
          await _copyDir(e, Directory(dest));
        }
      } else {
        final f = File(e.path);
        if (move) {
          await f.rename(dest);
        } else {
          await f.copy(dest);
        }
      }
      await _loadDir();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(move ? '已移动到 $dest' : '已复制到 $dest')),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${move ? '移动' : '复制'}失败：$err')),
        );
      }
    }
  }

  Future<void> _copyDir(Directory src, Directory dst) async {
    await dst.create(recursive: true);
    await for (final ent in src.list(followLinks: false)) {
      final name = ent.path.split(Platform.pathSeparator).last;
      final target = '${dst.path}${Platform.pathSeparator}$name';
      if (ent is Directory) {
        await _copyDir(ent, Directory(target));
      } else if (ent is File) {
        await ent.copy(target);
      }
    }
  }

  String _sizeOf(File f) {
    try {
      final n = f.lengthSync();
      if (n < 1024) return '$n B';
      if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
      if (n < 1024 * 1024 * 1024) {
        return '${(n / 1024 / 1024).toStringAsFixed(1)} MB';
      }
      return '${(n / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
    } catch (_) {
      return '';
    }
  }
}

// ============================================================
// 顶层辅助类（_WsStat 必须是顶层 —— Dart 不允许类嵌套）
// ============================================================

/// 单个工作区的统计（文件数 / 字节数 / 会话标题）。
class _WsStat {
  _WsStat({required this.files, required this.bytes, this.title});
  final int files;
  final int bytes;
  final String? title;
}

/// 缓存：工作区 id → 统计。打开选择器时按需算一次。
final Map<String, _WsStat> _wsStats = {};

/// 从 SessionStore 索引取会话标题；取不到返回 null。
///
/// 【为什么要三层兜底】
///   ① 索引里 id 精确匹配（正常情况）
///   ② _safeId 后匹配（会话 id 含特殊字符时目录名被换过）
///   ③ 直接读 `<sessions>/<safeId>/meta.json`（索引可能落后于分片落盘）
Future<String?> _sessionTitleOf(String sessionId) async {
  try {
    final metas = await SessionStore.list();
    for (final m in metas) {
      if (m.id == sessionId) {
        final t = m.title.trim();
        return t.isEmpty || t == '新对话' ? null : t;
      }
    }
    // ② 安全化 id 匹配
    final safe = sessionId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    for (final m in metas) {
      if (m.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_') == safe) {
        final t = m.title.trim();
        return t.isEmpty || t == '新对话' ? null : t;
      }
    }
    // ③ 直接读会话目录的 meta.json
    final base = await getApplicationSupportDirectory();
    final metaFile = File('${base.path}/sessions/$safe/meta.json');
    if (await metaFile.exists()) {
      final j = jsonDecode(await metaFile.readAsString());
      final t = '${j['title'] ?? ''}'.trim();
      if (t.isNotEmpty && t != '新对话') return t;
    }
  } catch (_) {}
  return null;
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// 目标目录选择器（限定在工作区根内浏览）。
class _DirPickerDialog extends StatefulWidget {
  const _DirPickerDialog({required this.root, required this.current});
  final String root;
  final String current;

  @override
  State<_DirPickerDialog> createState() => _DirPickerDialogState();
}

class _DirPickerDialogState extends State<_DirPickerDialog> {
  late String _dir = widget.current;
  List<Directory> _subs = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final d = Directory(_dir);
      if (!await d.exists()) await d.create(recursive: true);
      final ents = await d
          .list(followLinks: false)
          .where((e) => e is Directory)
          .cast<Directory>()
          .toList();
      ents.sort((a, b) => a.path.compareTo(b.path));
      if (!mounted) return;
      setState(() {
        _subs = ents;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool get _canUp =>
      _dir != widget.root && _dir.startsWith(widget.root);

  @override
  Widget build(BuildContext context) {
    final rel = _dir.length > widget.root.length
        ? _dir.substring(widget.root.length)
        : '';
    return AlertDialog(
      title: const Text('选择目标目录'),
      content: SizedBox(
        width: double.maxFinite,
        height: 320,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '工作区$rel',
              style: TextStyle(fontSize: 11.5, color: AColors.muted),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 8),
            if (_canUp)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.arrow_upward, size: 18),
                title: const Text('上一级', style: TextStyle(fontSize: 13)),
                onTap: () {
                  final parent = _dir.substring(0, _dir.lastIndexOf(Platform.pathSeparator));
                  if (parent.length >= widget.root.length) {
                    setState(() => _dir = parent);
                    _load();
                  }
                },
              ),
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : _subs.isEmpty
                      ? Center(
                          child: Text('（没有子文件夹）',
                              style: TextStyle(
                                  fontSize: 12, color: AColors.faint)),
                        )
                      : ListView.builder(
                          itemCount: _subs.length,
                          itemBuilder: (_, i) {
                            final d = _subs[i];
                            final name =
                                d.path.split(Platform.pathSeparator).last;
                            return ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.folder_outlined,
                                  size: 18),
                              title: Text(name,
                                  style: const TextStyle(fontSize: 13)),
                              trailing: const Icon(
                                  Icons.chevron_right_rounded,
                                  size: 16),
                              onTap: () {
                                setState(() => _dir = d.path);
                                _load();
                              },
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _dir),
          child: const Text('选这个目录'),
        ),
      ],
    );
  }
}

/// 列表项逐项错峰入场（真源 _menuRow 的 start=0.06+index*0.035 节奏）。
class _StaggerIn extends StatefulWidget {
  const _StaggerIn({required this.index, required this.child});
  final int index;
  final Widget child;

  @override
  State<_StaggerIn> createState() => _StaggerInState();
}

class _StaggerInState extends State<_StaggerIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
  );

  @override
  void initState() {
    super.initState();
    final delay = (widget.index.clamp(0, 12)) * 28;
    Future<void>.delayed(Duration(milliseconds: delay), () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        final t = Curves.easeOutCubic.transform(_c.value);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, (1 - t) * 8),
            child: child,
          ),
        );
      },
    );
  }
}

// ============================================================
// 文本 / 代码编辑器
// ============================================================
class TextEditorPage extends StatefulWidget {
  const TextEditorPage({super.key, required this.path});
  final String path;

  @override
  State<TextEditorPage> createState() => _TextEditorPageState();
}

class _TextEditorPageState extends State<TextEditorPage> {
  late final TextEditingController _ctrl;
  String _original = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController();
    _load();
  }

  Future<void> _load() async {
    try {
      final f = File(widget.path);
      final raw = await f.readAsString();
      if (!mounted) return;
      setState(() {
        _original = raw;
        _ctrl.text = raw;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _original = '无法读取文件：$e';
        _ctrl.text = _original;
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    try {
      await File(widget.path).writeAsString(_ctrl.text);
      if (!mounted) return;
      setState(() => _original = _ctrl.text);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已保存')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存失败：$e')),
        );
      }
    }
  }

  bool get _dirty => _ctrl.text != _original;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.path.split(Platform.pathSeparator).last;
    return Scaffold(
      backgroundColor: AColors.paper,
      appBar: AppBar(
        title: Text(name, style: TextStyle(fontSize: 15, color: AColors.ink)),
        backgroundColor: AColors.surface,
        iconTheme: IconThemeData(color: AColors.ink),
        actions: [
          if (_dirty)
            TextButton(onPressed: _save, child: const Text('保存')),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : Padding(
              padding: const EdgeInsets.all(12),
              child: TextField(
                controller: _ctrl,
                maxLines: null,
                expands: true,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  color: AColors.ink,
                  height: 1.5,
                ),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.all(8),
                ),
              ),
            ),
    );
  }
}

// ============================================================
// 图片查看器（支持缩放 + 左右切换）
// ============================================================
class ImageViewerPage extends StatefulWidget {
  const ImageViewerPage({
    super.key,
    required this.paths,
    required this.initial,
  });
  final List<String> paths;
  final String initial;

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  late final PageController _page;
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.paths.indexOf(widget.initial);
    if (_index < 0) _index = 0;
    _page = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.paths.isEmpty) {
      return const Scaffold(body: Center(child: Text('没有图片')));
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          '${_index + 1} / ${widget.paths.length}',
          style: const TextStyle(fontSize: 14, color: Colors.white),
        ),
      ),
      body: PageView.builder(
        controller: _page,
        itemCount: widget.paths.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (_, i) => InteractiveViewer(
          minScale: 0.5,
          maxScale: 5,
          child: Center(
            child: Image.file(
              File(widget.paths[i]),
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const Padding(
                padding: EdgeInsets.all(24),
                child: Text('图片加载失败',
                    style: TextStyle(color: Colors.white70)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================
// 视频播放器
// ============================================================
class VideoViewerPage extends StatefulWidget {
  const VideoViewerPage({super.key, required this.path});
  final String path;

  @override
  State<VideoViewerPage> createState() => _VideoViewerPageState();
}

class _VideoViewerPageState extends State<VideoViewerPage> {
  VideoPlayerController? _ctrl;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final c = VideoPlayerController.file(File(widget.path));
      await c.initialize();
      if (!mounted) {
        await c.dispose();
        return;
      }
      setState(() {
        _ctrl = c;
        _loading = false;
      });
      await c.play();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '视频无法播放：$e\n可尝试「用其他应用打开」';
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.path.split(Platform.pathSeparator).last;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(name,
            style: const TextStyle(fontSize: 14, color: Colors.white)),
        actions: [
          if (_error != null)
            IconButton(
              icon: const Icon(Icons.open_in_new, color: Colors.white),
              onPressed: () => launchUrl(
                Uri.file(widget.path),
                mode: LaunchMode.externalApplication,
              ),
            ),
        ],
      ),
      body: Center(
        child: _loading
            ? const CircularProgressIndicator()
            : _error != null
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error!,
                        style: const TextStyle(color: Colors.white70)),
                  )
                : AspectRatio(
                    aspectRatio: _ctrl!.value.aspectRatio,
                    child: VideoPlayer(_ctrl!),
                  ),
      ),
      floatingActionButton: _ctrl == null
          ? null
          : FloatingActionButton(
              onPressed: () {
                setState(() {
                  if (_ctrl!.value.isPlaying) {
                    _ctrl!.pause();
                  } else {
                    _ctrl!.play();
                  }
                });
              },
              child: Icon(
                _ctrl!.value.isPlaying ? Icons.pause : Icons.play_arrow,
              ),
            ),
    );
  }
}