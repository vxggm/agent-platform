// 文件页（WORKSPACE / FILES）—— 真正的跨平台文件浏览器。
//
// 【2026-12-07 重做】旧的 files_page 只是个展示壳（entries 由外部传 const []，
// 点不动、目录切不了）。按主人要求换成 pub 库 unified_file_picker 0.1.8：
// 统一 Flutter 界面，面包屑 / 四种视图 / 递归搜索 / 缩略图 / 快捷侧栏 / 权限，
// Android/iOS/桌面全平台一致，不再依赖各平台原生对话框。
//
// 【为什么不改 main.dart 调用】FilesPage 构造签名原样保留（pathSegments/entries/
// 各回调都留作占位），只是 build 内部改用 FilePickerScreen，外部零改动。
import 'package:flutter/material.dart';
import 'package:unified_file_picker/unified_file_picker.dart';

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
      'svg': FileKind.image,
      'mp4': FileKind.video,
      'mkv': FileKind.video,
      'avi': FileKind.video,
      'mov': FileKind.video,
      'mp3': FileKind.audio,
      'wav': FileKind.audio,
      'flac': FileKind.audio,
      'zip': FileKind.archive,
      'gz': FileKind.archive,
      '7z': FileKind.archive,
      'tar': FileKind.archive,
      'apk': FileKind.apk,
    };
    return map[ext] ?? FileKind.other;
  }
}

/// 保留旧模型（其它模块可能引用），新浏览器不再用它渲染。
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

  String get sizeLabel {
    if (isDir) return '';
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    if (sizeBytes < 1024 * 1024 * 1024) {
      return '${(sizeBytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}

class FilesPage extends StatefulWidget {
  const FilesPage({
    super.key,
    this.onBack,
    // 以下参数保留仅为兼容旧调用，新浏览器不再使用。
    this.pathSegments = const [],
    this.entries = const [],
    this.onOpenDir,
    this.onOpenFile,
    this.onJumpTo,
    this.onNewFolder,
    this.onRefresh,
    this.loading = false,
    this.initialDirectory,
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

  /// 首次打开定位的目录（不传则由库记住上次位置 / 落到根）。
  final String? initialDirectory;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  late final FilePickerOptions _options;

  @override
  void initState() {
    super.initState();
    _options = FilePickerOptions(
      mode: FilePickerMode.open,
      type: FilePickerType.any,
      selection: SelectionMode.single,
      showThumbnails: true,
      showShortcutsSidebar: true,
      watchDirectoryChanges: true,
      rememberLastDirectory: true,
      locationKey: 'workspace2_files',
      initialViewMode: FilePickerViewMode.list,
      initialDirectory: widget.initialDirectory,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AColors.paper,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // 自己的顶栏（FilePickerScreen 内部是面包屑+侧栏，不重复大标题）
            Padding(
              padding: const EdgeInsets.fromLTRB(
                QSpace.sm,
                QSpace.sm,
                QSpace.sm,
                QSpace.xs,
              ),
              child: Row(
                children: [
                  if (widget.onBack != null)
                    QIconButton(
                      icon: Icons.arrow_back,
                      onTap: widget.onBack,
                      background: Colors.transparent,
                    ),
                  const SizedBox(width: QSpace.xs),
                  const Expanded(
                    child: Text(
                      '文件',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: AColors.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 真文件浏览器（内嵌，不用模态对话框）
            Expanded(
              child: FilePickerScreen(
                key: ValueKey(_options),
                options: _options,
              ),
            ),
          ],
        ),
      ),
    );
  }
}