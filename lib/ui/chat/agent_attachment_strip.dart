// AI 宿主附件卡片条（对话结尾显示）。
// 图片 → 持久化缩略图（直接读宿主文件，关 App 不空白），点开放大详情（可下载到 Download）。
// 其它文件 → 文件芯片，点击用系统"其他应用打开"（我们的 App 也会作为"发送给 AI"出现）。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ai/agent_attachment.dart';
import '../../theme/theme_store.dart';

class AgentAttachmentStrip extends StatelessWidget {
  const AgentAttachmentStrip({required this.attachments});
  final List<AgentAttachment> attachments;

  @override
  Widget build(BuildContext context) {
    final images = attachments.where((a) => a.isImage).toList();
    final files = attachments.where((a) => !a.isImage).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (images.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final a in images)
                _ImageThumb(att: a),
            ],
          ),
        if (files.isNotEmpty)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final a in files)
                _FileChip(att: a),
            ],
          ),
      ],
    );
  }
}

/// 持久化图片缩略图：直接 FileImage(宿主路径)，关 App 重开不空白。
class _ImageThumb extends StatelessWidget {
  const _ImageThumb({required this.att});
  final AgentAttachment att;

  @override
  Widget build(BuildContext context) {
    final file = File(att.path);
    final exists = file.existsSync();
    return GestureDetector(
      onTap: exists ? () => _openViewer(context, att) : null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 120,
          height: 120,
          color: AColors.surfaceAlt,
          child: exists
              ? Image.file(
                  file,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined),
                )
              : const Icon(Icons.broken_image_outlined, color: AColors.muted),
        ),
      ),
    );
  }

  void _openViewer(BuildContext context, AgentAttachment att) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => _AttachmentViewer(att: att),
    ));
  }
}

/// 文件芯片：点击用系统"其他应用打开"。
class _FileChip extends StatelessWidget {
  const _FileChip({required this.att});
  final AgentAttachment att;

  @override
  Widget build(BuildContext context) {
    final size = att.sizeBytes;
    final sizeText = size > 0
        ? (size >= 1048576
            ? '${(size / 1048576).toStringAsFixed(1)}MB'
            : '${(size / 1024).toStringAsFixed(0)}KB')
        : '';
    return ActionChip(
      avatar: const Icon(Icons.insert_drive_file_outlined, size: 16),
      label: Text(
        sizeText.isEmpty ? att.name : '${att.name} · $sizeText',
        style: const TextStyle(fontSize: 12),
        overflow: TextOverflow.ellipsis,
      ),
      onPressed: () => _openWith(context, att),
    );
  }

  Future<void> _openWith(BuildContext context, AgentAttachment att) async {
    if (!att.exists) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('文件不存在')));
      return;
    }
    const ch = MethodChannel('workspace2/open_file');
    try {
      await ch.invokeMethod<bool>('open', {'path': att.path});
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('打开失败：$e')));
    }
  }
}

/// 附件放大详情页：全屏看图 + 下载到 Download 目录按钮。
class _AttachmentViewer extends StatelessWidget {
  const _AttachmentViewer({required this.att});
  final AgentAttachment att;

  Future<void> _download(BuildContext context) async {
    try {
      final src = File(att.path);
      final dl = Directory('/storage/emulated/0/Download');
      if (!dl.existsSync()) return;
      final dst = File('${dl.path}/${att.name}');
      await src.copy(dst.path);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已保存到 Download/${att.name}')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(att.name, style: const TextStyle(fontSize: 14)),
        actions: [
          IconButton(
            icon: const Icon(Icons.download),
            tooltip: '下载到 Download',
            onPressed: () => _download(context),
          ),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          maxScale: 6,
          child: Image.file(File(att.path)),
        ),
      ),
    );
  }
}