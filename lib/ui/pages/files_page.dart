// 文件页（WORKSPACE / FILES）。工作区文件浏览器。
//
// 【结构】
//   1. 面包屑路径条（可点击回退任一上级）
//   2. 工具行：新建文件夹 / 排序 / 视图切换
//   3. 文件列表：图标 + 名称 + 大小 + 修改时间
//   4. 空态
//
// 【Q 弹体现】行按压缩放、文件夹展开动画、面包屑胶囊
import 'package:flutter/material.dart';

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

  /// 按扩展名推断类型。名称没有扩展名时靠 isDir 判断。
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
    required this.pathSegments,
    required this.entries,
    this.onOpenDir,
    this.onOpenFile,
    this.onJumpTo,
    this.onNewFolder,
    this.onRefresh,
    this.loading = false,
  });

  final VoidCallback? onBack;

  /// 面包屑：['存储空间', '新项目Agent 更换后端版', 'app']。
  final List<String> pathSegments;
  final List<FileEntry> entries;
  final ValueChanged<FileEntry>? onOpenDir;
  final ValueChanged<FileEntry>? onOpenFile;
  final ValueChanged<int>? onJumpTo;
  final VoidCallback? onNewFolder;
  final VoidCallback? onRefresh;
  final bool loading;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  /// false = 文件夹优先 + 名称升序（默认）。
  bool _bySize = false;

  List<FileEntry> get _sorted {
    final list = <FileEntry>[...widget.entries];
    list.sort((a, b) {
      // 文件夹永远在前
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      if (_bySize) return b.sizeBytes.compareTo(a.sizeBytes);
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '文件',
      subtitle: '${widget.entries.length} 项',
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: _bySize ? Icons.sort : Icons.sort_by_alpha,
          onTap: () => setState(() => _bySize = !_bySize),
          background: Colors.transparent,
          size: 36,
          iconSize: 18,
          tooltip: _bySize ? '按大小排序' : '按名称排序',
        ),
        QIconButton(
          icon: Icons.refresh,
          onTap: widget.onRefresh,
          background: Colors.transparent,
          size: 36,
          iconSize: 18,
        ),
        QIconButton(
          icon: Icons.create_new_folder_outlined,
          onTap: widget.onNewFolder,
          background: Colors.transparent,
          size: 36,
          iconSize: 18,
        ),
      ],
      child: Column(
        children: [
          _breadcrumb(),
          Expanded(
            child: widget.loading
                ? Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AColors.accent,
                      ),
                    ),
                  )
                : _list(),
          ),
        ],
      ),
    );
  }

  // ---------------- 面包屑 ----------------
  Widget _breadcrumb() {
    return SizedBox(
      height: 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
        itemCount: widget.pathSegments.length,
        separatorBuilder: (_, __) => Center(
          child: Icon(Icons.chevron_right, size: 14, color: AColors.faint),
        ),
        itemBuilder: (_, i) {
          final last = i == widget.pathSegments.length - 1;
          return Center(
            child: GestureDetector(
              onTap: () => widget.onJumpTo?.call(i),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: QSpace.md,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: last ? AColors.accentSoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(QRadius.pill),
                ),
                child: Text(
                  widget.pathSegments[i],
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: last ? FontWeight.w600 : FontWeight.w400,
                    color: last ? AColors.accent : AColors.muted,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------------- 列表 ----------------
  Widget _list() {
    final items = _sorted;
    if (items.isEmpty) {
      return const QEmpty(
        icon: Icons.folder_open_outlined,
        text: '这个文件夹是空的',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
        QSpace.page,
        QSpace.sm,
        QSpace.page,
        QSpace.xxl,
      ),
      itemCount: items.length,
      itemBuilder: (_, i) => QStaggeredIn(
        index: i,
        child: Padding(
          padding: const EdgeInsets.only(bottom: QSpace.sm),
          child: _row(items[i]),
        ),
      ),
    );
  }

  Widget _row(FileEntry e) {
    final k = e.kind;
    return QCard(
      padding: EdgeInsets.zero,
      radius: QRadius.button,
      shadow: false,
      onTap: () => e.isDir ? widget.onOpenDir?.call(e) : widget.onOpenFile?.call(e),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: QSpace.md,
          vertical: QSpace.md,
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: k.color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(QRadius.icon),
              ),
              child: Icon(k.icon, size: 18, color: k.color),
            ),
            const SizedBox(width: QSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    e.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: AColors.ink,
                    ),
                  ),
                  Row(
                    children: [
                      if (e.sizeLabel.isNotEmpty) ...[
                        Text(
                          e.sizeLabel,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: AColors.muted,
                          ),
                        ),
                        if (e.modifiedLabel != null)
                          Text(
                            ' · ',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: AColors.faint,
                            ),
                          ),
                      ],
                      if (e.modifiedLabel != null)
                        Text(
                          e.modifiedLabel!,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: AColors.faint,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            Icon(
              e.isDir ? Icons.chevron_right : Icons.more_horiz,
              size: 18,
              color: AColors.faint,
            ),
          ],
        ),
      ),
    );
  }
}