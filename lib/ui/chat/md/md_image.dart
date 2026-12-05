// 图片适配层 —— 把 Markdown 图片语法接到项目已有的 MdImage。
//
// 【真源对应关系】
//   Operit2 MarkdownImageRenderer（111 行）+ MarkdownRemoteImage（390 行）
//     → 支持本地文件、网络 URL、缩放预览
//   我们用项目已有的 MdImage（markdown.dart:795），它已经有：
//     · 网络图片加载 + 占位
//     · 点击放大预览
//     · 失败兜底
//
// 【为什么解析出 url/alt 而不是整段传】
//   MdImage 要的是拆好的 `url` 和 `alt`，
//   而节点 content 是完整的 `![alt](url)` 语法，需要剥壳。
import 'package:flutter/material.dart';

import '../markdown.dart' as md;
import '../../../theme/theme_store.dart';

/// 从 `![alt](url)` 或裸 url 里解析出两部分。
class ParsedImage {
  const ParsedImage({required this.url, required this.alt});

  final String url;
  final String alt;
}

/// 解析图片语法。
///
/// 支持三种写法（AI 输出中都会出现）：
///   1. `![alt](https://...)`           标准 Markdown
///   2. `![alt](https://... "标题")`    带标题（丢掉标题）
///   3. `https://...png`                裸 URL（模型偶尔直接甩链接）
ParsedImage parseImageMarkdown(String source) {
  final raw = source.trim();
  if (raw.isEmpty) return const ParsedImage(url: '', alt: '');

  final match =
      RegExp(r'^!\[([^\]]*)\]\(\s*([^\s\)]+)(?:\s+"[^"]*")?\s*\)$')
          .firstMatch(raw);
  if (match != null) {
    return ParsedImage(
      url: match.group(2)!.trim(),
      alt: match.group(1)!.trim(),
    );
  }

  // 裸 URL 兜底
  return ParsedImage(url: raw, alt: '');
}

/// 图片渲染：url 为空或语法不合法时降级为文字。
class MdImageBlock extends StatelessWidget {
  const MdImageBlock({
    super.key,
    required this.markdown,
    required this.textColor,
  });

  final String markdown;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    final parsed = parseImageMarkdown(markdown);
    if (parsed.url.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(
          markdown,
          style: TextStyle(color: AColors.muted, fontSize: 12),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: md.MdImage(
          url: parsed.url,
          alt: parsed.alt,
        ),
      ),
    );
  }
}