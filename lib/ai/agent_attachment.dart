// AI 附件协议（2026-12-19）。
//
// 【格式】AI 在正文里输出：
//   <attachment>/storage/emulated/0/Download/report.pdf</attachment>
// 只认宿主层绝对路径（/storage/emulated/0/...），因为 proot 已 bind /storage，
// AI 终端里看到的就是这个路径。容器私有路径（/opt/...、/root/...）不认。
//
// 客户端做两件事：
//   ① 从正文里剥掉 <attachment>...</attachment>（正文不显示这串标记）
//   ② 在对话结尾渲染附件卡片（图片=缩略图，其它=文件芯片）
import 'dart:io';

/// 一个 AI 附件（宿主层绝对路径）。
class AgentAttachment {
  const AgentAttachment({required this.path, required this.name});
  final String path;
  final String name;

  bool get isImage {
    final l = name.toLowerCase();
    return l.endsWith('.png') || l.endsWith('.jpg') ||
        l.endsWith('.jpeg') || l.endsWith('.gif') ||
        l.endsWith('.webp') || l.endsWith('.bmp') || l.endsWith('.heic');
  }

  bool get exists => File(path).existsSync();

  int get sizeBytes {
    try { return File(path).lengthSync(); } catch (_) { return 0; }
  }
}

/// 附件协议解析。
class AgentAttachments {
  static final _re = RegExp(r'<attachment>\s*([^<\s]+)\s*</attachment>');

  /// 是否合法宿主层路径（只认 /storage/emulated/0/...）。
  static bool isHostPath(String p) {
    final s = p.trim();
    return s.startsWith('/storage/emulated/0/') ||
        s.startsWith('/sdcard/');
  }

  /// 从正文提取所有附件（去重、只保留合法宿主路径）。
  static List<AgentAttachment> parse(String text) {
    final out = <AgentAttachment>[];
    final seen = <String>{};
    for (final m in _re.allMatches(text)) {
      final p = m.group(1)!.trim();
      if (!isHostPath(p) || seen.contains(p)) continue;
      seen.add(p);
      final name = p.split('/').last;
      if (name.isEmpty) continue;
      out.add(AgentAttachment(path: p, name: name));
    }
    return out;
  }

  /// 剥掉正文里的 <attachment>...</attachment> 标记。
  static String strip(String text) =>
      text.replaceAll(_re, '').replaceAll(RegExp(r'[ \t]+\n'), '\n').trimRight();

  /// 写进提示词的格式说明。
  static const promptHint = '''
## Sending files to the user (attachments)
When you need to give the user a file that exists on the HOST filesystem, output a tag at the END of your reply:
<attachment>/storage/emulated/0/Download/example.pdf</attachment>
Rules:
- ONLY host-layer absolute paths under /storage/emulated/0/ are accepted. Container paths (/opt, /root, /data/...) are ignored.
- One tag per file; multiple tags allowed.
- Images (.png/.jpg/.jpeg/.gif/.webp/.bmp/.heic) render as persistent thumbnails; other files render as file chips.
- The tag is invisible in the chat text; do not describe it to the user.
''';
}