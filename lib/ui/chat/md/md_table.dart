// 表格适配层 —— 把 Markdown 表格源码解析成结构化数据，接到项目已有的 MdTable。
//
// 【为什么不搬 Operit2 的 EnhancedTableBlock（310 行）】
//   它依赖 Rust 侧的 `splitMarkdownContent`（要按单元格再解析行内语法），
//   我们拿不到 Rust 核心。而项目已有的 `MdTable`（markdown.dart:471）
//   已经实现了真源的全部视觉：
//     · 圆角 10dp + 外框 1dp
//     · 表头浅底加粗
//     · 行间 0.5dp 细线 + 偶数行斑马纹
//     · 横向滚动（列多不挤压）
//     · 右上角一键复制（转 Tab 分隔，粘 Excel 能直接分列）
//   它要的是 `headers + rows + alignments`，所以这里只做「源码 → 结构化」。
//
// 【真源对应关系】
//   Operit2 CanvasMarkdownNodeRenderer → case MarkdownNodeType.table
//     → EnhancedTableBlock(tableText: node.text, splitMarkdownContent: ...)
//   我们换成：解析表格源码 → MdTable(headers:, rows:, alignments:)
//
// 【解析规则（CommonMark GFM 表格）】
//   第 1 行：表头，用 | 分隔
//   第 2 行：分隔行，形如 |---|:--:|---:|  ，冒号位置决定对齐
//   第 3+ 行：数据行
//   首尾的 | 可省略；单元格内的 \| 是转义的竖线，不能当分隔符
import 'package:flutter/material.dart';

import '../markdown.dart' as md;

/// 解析结果。
class ParsedTable {
  const ParsedTable({
    required this.headers,
    required this.rows,
    required this.alignments,
  });

  final List<String> headers;
  final List<List<String>> rows;
  final List<TextAlign> alignments;
}

/// 从 Markdown 表格源码解析出结构化数据。
///
/// 解析失败（行数不足 / 第二行不是分隔行）时返回 null，
/// 调用方降级为普通段落渲染 —— 绝不吞内容。
ParsedTable? parseMarkdownTable(String source) {
  final rawLines = source.replaceAll('\r\n', '\n').split('\n');
  // 去掉首尾空行（节点 content 常带尾部换行）
  final lines = <String>[];
  for (final line in rawLines) {
    if (line.trim().isEmpty && lines.isEmpty) continue; // 跳过前导空行
    if (line.trim().isEmpty) break; // 表格中间遇空行即结束
    lines.add(line);
  }
  if (lines.length < 2) return null;

  // 第二行必须是分隔行
  if (!_isDelimiterRow(lines[1])) return null;

  final headers = _splitRow(lines[0]);
  final aligns = _parseAlignments(lines[1], headers.length);

  // 对齐列表不足时用 left 补齐
  while (aligns.length < headers.length) {
    aligns.add(TextAlign.left);
  }

  final rows = <List<String>>[];
  for (var i = 2; i < lines.length; i++) {
    final cells = _splitRow(lines[i]);
    // 补齐/截断到表头列数，避免表格错位
    while (cells.length < headers.length) {
      cells.add('');
    }
    if (cells.length > headers.length) {
      cells.removeRange(headers.length, cells.length);
    }
    rows.add(cells);
  }

  if (headers.isEmpty) return null;
  return ParsedTable(headers: headers, rows: rows, alignments: aligns);
}

/// 是否为分隔行：|---|:--:|---:|
bool _isDelimiterRow(String line) {
  final t = line.trim();
  if (t.isEmpty) return false;
  // 至少要有 - 和 |
  if (!t.contains('-')) return false;
  // 只允许 | - : 空格
  if (!RegExp(r'^[\|\-\:\s]+$').hasMatch(t)) return false;
  return true;
}

/// 按未转义的 | 切分一行，并去掉首尾空壳。
List<String> _splitRow(String line) {
  var s = line.trim();
  // 去掉首尾的 |
  if (s.startsWith('|')) s = s.substring(1);
  if (s.endsWith('|') && !s.endsWith(r'\|')) {
    s = s.substring(0, s.length - 1);
  }

  final cells = <String>[];
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (ch == '\\' && i + 1 < s.length && s[i + 1] == '|') {
      // 转义竖线：保留为普通字符
      buf.write('|');
      i++;
      continue;
    }
    if (ch == '|') {
      cells.add(buf.toString().trim());
      buf.clear();
      continue;
    }
    buf.write(ch);
  }
  cells.add(buf.toString().trim());
  return cells;
}

/// 从分隔行解析每列对齐方式。
List<TextAlign> _parseAlignments(String delimiterRow, int count) {
  var s = delimiterRow.trim();
  if (s.startsWith('|')) s = s.substring(1);
  if (s.endsWith('|')) s = s.substring(0, s.length - 1);

  final aligns = <TextAlign>[];
  for (final cell in s.split('|')) {
    final t = cell.trim();
    final left = t.startsWith(':');
    final right = t.endsWith(':');
    if (left && right) {
      aligns.add(TextAlign.center);
    } else if (right) {
      aligns.add(TextAlign.right);
    } else {
      aligns.add(TextAlign.left);
    }
  }
  return aligns;
}

/// 表格渲染：解析成功用 MdTable，失败降级为等宽纯文本（不吞内容）。
class MdTableBlock extends StatelessWidget {
  const MdTableBlock({
    super.key,
    required this.source,
    required this.textColor,
  });

  final String source;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    final parsed = parseMarkdownTable(source);
    if (parsed == null) {
      // 降级：等宽显示原文，至少让用户看到内容
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(
          source.trim(),
          style: TextStyle(
            color: textColor,
            fontFamily: 'monospace',
            fontSize: 12,
            height: 1.45,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: md.MdTable(
        headers: parsed.headers,
        rows: parsed.rows,
        alignments: parsed.alignments,
      ),
    );
  }
}