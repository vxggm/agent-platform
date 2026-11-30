// Markdown 正文渲染器：把 markdown 源码解析成上面 markdown.dart 里的组件。
//
// 【为什么自己写解析而不是纯用 flutter_markdown】
//   flutter_markdown 的 Table 不支持横向滚动 + 斑马纹 + 列宽约束；
//   代码块也没有语言标签 / 行号 / 复制按钮。这两块恰好是我们对话页里
//   出现频率最高的（AI 爱输出表格和命令），所以：
//     · 表格 / 代码块：自己切块 + 用自己的组件
//     · 其余行内样式（粗斜体、删除线、链接、行内代码）：用 RichText 手工拼
//
// 【解析策略】
//   逐行扫描，按块类型分流：
//     ``` 围栏           → 代码块（收集到闭合围栏）
//     | 开头且第二行是分隔 → 表格（收集连续 | 行）
//     # 开头             → 标题
//     > 开头             → 引用（连续）
//     - / * / + 开头      → 无序列表（支持任务框）
//     1. 开头            → 有序列表
//     --- / *** / ___    → 分割线
//     其他非空           → 段落
//   行内解析 handle：**粗体**、*斜体*、~~删除线~~、`行内代码`、[文字](链接)。
import 'package:flutter/material.dart';

import 'markdown.dart';
import 'math_block.dart';

class MarkdownBody extends StatelessWidget {
  const MarkdownBody({super.key, required this.data, this.selectable = true});

  final String data;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final blocks = _parse(data);
    if (blocks.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < blocks.length; i++)
          Padding(
            padding: EdgeInsets.only(
              // 块间距 12dp；首块不留上边距，避免气泡顶部过空
              top: i == 0 ? 0 : kBlockSpacing,
            ),
            child: blocks[i],
          ),
      ],
    );
  }

  // ============================================================
  // 块级解析
  // ============================================================
  List<Widget> _parse(String src) {
    final lines = src.replaceAll('\r\n', '\n').split('\n');
    final out = <Widget>[];
    var i = 0;

    while (i < lines.length) {
      final line = lines[i];
      final trimmed = line.trim();

      // 空行跳过
      if (trimmed.isEmpty) {
        i++;
        continue;
      }

      // --- 块级公式：$$ ... $$ 或 \[ ... \] ---
      //
      // 【为什么必须放在表格之前】
      //   公式内容里可能含 `|`（如集合 \{x \mid x>0\}、绝对值 |x|），
      //   若先走表格分支会被拆成单元格。公式优先级必须最高。
      if (trimmed.startsWith(r'$$') || trimmed.startsWith(r'\[')) {
        final isBracket = trimmed.startsWith(r'\[');
        final open = isBracket ? r'\[' : r'$$';
        final close = isBracket ? r'\]' : r'$$';

        // 单行完整形式：$$ x=1 $$
        if (trimmed.length > open.length + close.length &&
            trimmed.endsWith(close)) {
          out.add(MdMathBlock(tex: trimmed));
          i++;
          continue;
        }

        // 多行形式：收集到闭合定界符
        final buf = <String>[trimmed];
        var closed = trimmed.endsWith(close) && trimmed.length > open.length;
        i++;
        while (i < lines.length && !closed) {
          final l = lines[i];
          buf.add(l);
          if (l.trim().endsWith(close)) closed = true;
          i++;
        }
        out.add(MdMathBlock(tex: buf.join('\n')));
        continue;
      }

      // --- 代码围栏 ---
      if (trimmed.startsWith('```')) {
        final lang = trimmed.substring(3).trim();
        final buf = <String>[];
        i++;
        while (i < lines.length && !lines[i].trim().startsWith('```')) {
          buf.add(lines[i]);
          i++;
        }
        if (i < lines.length) i++; // 跳过闭合围栏
        out.add(MdCodeBlock(
          code: buf.join('\n'),
          language: lang.isEmpty ? null : lang,
        ));
        continue;
      }

      // --- 表格：当前行以 | 开头，且下一行是分隔行 ---
      if (trimmed.startsWith('|') &&
          i + 1 < lines.length &&
          _isTableSeparator(lines[i + 1])) {
        final headers = _splitRow(trimmed);
        final aligns = _parseAligns(lines[i + 1]);
        i += 2;
        final rows = <List<String>>[];
        while (i < lines.length && lines[i].trim().startsWith('|')) {
          rows.add(_splitRow(lines[i].trim()));
          i++;
        }
        out.add(MdTable(headers: headers, rows: rows, alignments: aligns));
        continue;
      }

      // --- 独立图片：整行只有一个 ![alt](url) ---
      //
      // 【为什么必须单独处理】
      //   之前 md 解析器只认代码块/表格/标题/列表，
      //   AI 输出 `![示意图](https://...)` 时会被当成普通段落，
      //   整串 markdown 源码原样显示出来 —— 这就是「图片渲染不了」。
      //   MdImage 组件早就写好了，只是没被调用。
      final imgOnly = RegExp(r'^!\[([^\]]*)\]\(([^)\s]+)(?:\s+"([^"]*)")?\)$')
          .firstMatch(trimmed);
      if (imgOnly != null) {
        out.add(MdImage(
          url: imgOnly.group(2)!,
          alt: imgOnly.group(1) ?? '',
        ));
        i++;
        continue;
      }

      // --- 标题 ---
      final h = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(trimmed);
      if (h != null) {
        final level = h.group(1)!.length;
        out.add(_InlineText(
          text: h.group(2)!,
          base: headingStyle(level),
          selectable: selectable,
        ));
        i++;
        continue;
      }

      // --- 分割线 ---
      if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(trimmed)) {
        out.add(const MdDivider());
        i++;
        continue;
      }

      // --- 引用（连续 > 行合并） ---
      if (trimmed.startsWith('>')) {
        final buf = <String>[];
        while (i < lines.length && lines[i].trim().startsWith('>')) {
          buf.add(lines[i].trim().replaceFirst(RegExp(r'^>\s?'), ''));
          i++;
        }
        out.add(MdQuote(
          child: _InlineText(
            text: buf.join('\n'),
            base: quoteStyle,
            selectable: selectable,
          ),
        ));
        continue;
      }

      // --- 无序列表（含任务框） ---
      if (RegExp(r'^[-*+]\s+').hasMatch(trimmed)) {
        final items = <Widget>[];
        while (i < lines.length && RegExp(r'^[-*+]\s+').hasMatch(lines[i].trim())) {
          var content = lines[i].trim().replaceFirst(RegExp(r'^[-*+]\s+'), '');
          final task = RegExp(r'^\[([ xX])\]\s+(.*)$').firstMatch(content);
          if (task != null) {
            final checked = task.group(1)!.toLowerCase() == 'x';
            content = task.group(2)!;
            items.add(Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MdTaskBox(checked: checked),
                  Expanded(
                    child: _InlineText(
                      text: content,
                      base: bodyStyle,
                      selectable: selectable,
                    ),
                  ),
                ],
              ),
            ));
          } else {
            items.add(Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const MdBullet(),
                  Expanded(
                    child: _InlineText(
                      text: content,
                      base: bodyStyle,
                      selectable: selectable,
                    ),
                  ),
                ],
              ),
            ));
          }
          i++;
        }
        out.add(Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: items,
        ));
        continue;
      }

      // --- 有序列表 ---
      if (RegExp(r'^\d+\.\s+').hasMatch(trimmed)) {
        final items = <Widget>[];
        var n = 1;
        while (i < lines.length && RegExp(r'^\d+\.\s+').hasMatch(lines[i].trim())) {
          final content =
              lines[i].trim().replaceFirst(RegExp(r'^\d+\.\s+'), '');
          items.add(Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MdBullet(ordered: true, index: n),
                Expanded(
                  child: _InlineText(
                    text: content,
                    base: bodyStyle,
                    selectable: selectable,
                  ),
                ),
              ],
            ),
          ));
          n++;
          i++;
        }
        out.add(Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: items,
        ));
        continue;
      }

      // --- 段落：收集到空行或下一个「确实有分支认领」的块起始 ---
      //
      // 【⚠️ 这里是上一版卡死黑屏的根因，务必看清楚】
      //   旧写法 break 条件是「看起来像块」的宽松前缀判断
      //   （t.startsWith('#') / startsWith('|') / 正则 ^[-*+]\s+ 等），
      //   但上游的分支判定比它严格得多（比如表格还要求下一行是分隔行、
      //   标题要求 # 后有空格）。于是出现这种行：
      //     |           ← 像表格，但没有分隔行，表格分支不认领
      //     #标题       ← 像标题，但 # 后没空格，标题分支不认领
      //     -abc        ← 像列表，但 - 后没空格，列表分支不认领
      //   段落的 while 立刻 break → buf 为空 → 既不产出 Widget 也不 i++
      //   → 外层 while 的 i 原地不动 → UI 线程死循环 → 一渲染就黑屏卡死。
      //
      //   现在改成：break 条件由 _startsKnownBlock() 统一判定，
      //   它和上游每个分支的判定逻辑一一对应；并且最后加了「保底吃掉一行」，
      //   保证任何输入下 i 都必然推进，结构上不可能再死循环。
      final buf = <String>[];
      while (i < lines.length) {
        if (_startsKnownBlock(lines, i)) break;
        buf.add(lines[i]);
        i++;
      }
      if (buf.isEmpty) {
        // 保底：这一行不属于任何已知块，也要强行消费掉，绝不允许 i 不前进
        buf.add(lines[i]);
        i++;
      }
      out.add(_InlineText(
        text: buf.join('\n'),
        base: bodyStyle,
        selectable: selectable,
      ));
    }
    return out;
  }

  /// 判断 lines[i] 是否真的是「另一个分支会认领的块起始」。
  ///
  /// 【为什么必须精确】见上面段落分支的注释：这个函数一旦比上游分支宽松，
  /// 就会出现「A break 了但 B 不接」的空档，直接把主线程锁死。
  /// 所以这里的每个条件都必须与 _parse 里的分支判定逐字对齐。
  static bool _startsKnownBlock(List<String> lines, int i) {
    final t = lines[i].trim();

    // 空行：段落结束
    if (t.isEmpty) return true;

    // 块级公式：与上游分支同条件
    if (t.startsWith(r'$$') || t.startsWith(r'\[')) return true;

    // 代码围栏
    if (t.startsWith('```')) return true;

    // 表格：必须以 | 开头 **且** 下一行是分隔行，与上游分支完全同条件
    if (t.startsWith('|') &&
        i + 1 < lines.length &&
        _isTableSeparator(lines[i + 1])) {
      return true;
    }

    // 独立图片：整行只有一个 ![alt](url)
    if (RegExp(r'^!\[([^\]]*)\]\(([^)\s]+)(?:\s+"([^"]*)")?\)$')
        .hasMatch(t)) {
      return true;
    }

    // 标题：必须是 1~6 个 # 后面跟空白
    if (RegExp(r'^#{1,6}\s+').hasMatch(t)) return true;

    // 分割线：整行只有 - * _
    if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(t)) return true;

    // 引用
    if (t.startsWith('>')) return true;

    // 无序列表：- * + 后必须跟空白
    if (RegExp(r'^[-*+]\s+').hasMatch(t)) return true;

    // 有序列表：数字 + 点 + 空白
    if (RegExp(r'^\d+\.\s+').hasMatch(t)) return true;

    return false;
  }

  static bool _isTableSeparator(String line) {
    final t = line.trim();
    if (!t.startsWith('|')) return false;
    // 只允许 | : - 空格
    if (!RegExp(r'^[\|\:\-\s]+$').hasMatch(t)) return false;
    return t.contains('-');
  }

  static List<String> _splitRow(String line) {
    var t = line.trim();
    if (t.startsWith('|')) t = t.substring(1);
    if (t.endsWith('|')) t = t.substring(0, t.length - 1);
    return t.split('|').map((e) => e.trim()).toList();
  }

  static List<TextAlign> _parseAligns(String line) {
    return _splitRow(line).map((cell) {
      final c = cell.trim();
      final left = c.startsWith(':');
      final right = c.endsWith(':');
      if (left && right) return TextAlign.center;
      if (right) return TextAlign.right;
      return TextAlign.left;
    }).toList();
  }
}

/// 行内样式渲染：粗体 / 斜体 / 删除线 / 行内代码 / 链接。
///
/// 用 TextSpan 手工拼：段落之间保留换行（softWrap），
/// 整块可选（selectable）时用 SelectableText.rich。
class _InlineText extends StatelessWidget {
  const _InlineText({
    required this.text,
    required this.base,
    required this.selectable,
  });

  final String text;
  final TextStyle base;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final spans = _buildSpans(text, base);
    if (!selectable) {
      return Text.rich(TextSpan(children: spans), style: base);
    }
    return SelectableText.rich(TextSpan(children: spans), style: base);
  }

  /// 行内解析。顺序很重要：先匹配 `行内代码`，再匹配链接、粗体、斜体、删除线，
  /// 否则 `**\`code\`**` 这类嵌套会被拆错。
  static List<InlineSpan> _buildSpans(String src, TextStyle base) {
    final spans = <InlineSpan>[];
    final buf = StringBuffer();

    void flush() {
      if (buf.isEmpty) return;
      spans.add(TextSpan(text: buf.toString()));
      buf.clear();
    }

    var i = 0;
    while (i < src.length) {
      // 行内代码 `xxx`
      if (src[i] == '`') {
        final end = src.indexOf('`', i + 1);
        if (end > i) {
          flush();
          spans.add(TextSpan(
            text: src.substring(i + 1, end),
            style: inlineCodeStyle,
          ));
          i = end + 1;
          continue;
        }
      }

      // 粗体 **xxx** 或 __xxx__
      if (i + 1 < src.length &&
          ((src[i] == '*' && src[i + 1] == '*') ||
              (src[i] == '_' && src[i + 1] == '_'))) {
        final mark = src.substring(i, i + 2);
        final end = src.indexOf(mark, i + 2);
        if (end > i + 1) {
          flush();
          final inner = src.substring(i + 2, end);
          spans.add(TextSpan(
            children: _buildSpans(
              inner,
              base.copyWith(fontWeight: FontWeight.bold),
            ),
          ));
          i = end + 2;
          continue;
        }
      }

      // 删除线 ~~xxx~~
      if (i + 1 < src.length && src[i] == '~' && src[i + 1] == '~') {
        final end = src.indexOf('~~', i + 2);
        if (end > i + 1) {
          flush();
          final inner = src.substring(i + 2, end);
          spans.add(TextSpan(
            children: _buildSpans(
              inner,
              base.copyWith(decoration: TextDecoration.lineThrough),
            ),
          ));
          i = end + 2;
          continue;
        }
      }

      // 斜体 *xxx* 或 _xxx_（避开已处理的 **）
      if (src[i] == '*' || src[i] == '_') {
        final mark = src[i];
        final end = src.indexOf(mark, i + 1);
        if (end > i + 1) {
          flush();
          final inner = src.substring(i + 1, end);
          spans.add(TextSpan(
            children: _buildSpans(
              inner,
              base.copyWith(fontStyle: FontStyle.italic),
            ),
          ));
          i = end + 1;
          continue;
        }
      }

      // 链接 [text](url)
      if (src[i] == '[') {
        final closeBracket = src.indexOf(']', i + 1);
        if (closeBracket > i &&
            closeBracket + 1 < src.length &&
            src[closeBracket + 1] == '(') {
          final closeParen = src.indexOf(')', closeBracket + 2);
          if (closeParen > closeBracket) {
            flush();
            final label = src.substring(i + 1, closeBracket);
            spans.add(TextSpan(
              text: label,
              style: linkStyle,
            ));
            i = closeParen + 1;
            continue;
          }
        }
      }

      // 行内公式 \( ... \)
      //
      // 【注意 r'\' 是非法的】
      //   Dart 的原始字符串（raw string）不允许以反斜杠结尾，
      //   写 r'\' 会让解析器认为字符串未闭合，后续整个文件括号全乱。
      //   所以这里用普通字符串 '\\' 表示单个反斜杠。
      if (src[i] == '\\' && i + 1 < src.length && src[i + 1] == '(') {
        final end = src.indexOf(r'\)', i + 2);
        if (end > i + 1) {
          flush();
          final tex = src.substring(i, end + 2);
          if (looksLikeLatex(extractLatex(tex))) {
            spans.add(MdInlineMath.spanOf(tex, fontSize: base.fontSize));
          } else {
            spans.add(TextSpan(text: tex, style: base));
          }
          i = end + 2;
          continue;
        }
      }

      // 行内公式 $ ... $
      //
      // 【为什么要做 looksLikeLatex 判定】
      //   正文里常有「价格 $5 到 $10」这种，如果无脑配对，
      //   「5 到 」会被当成公式渲染成乱码。所以配对成功后还要看
      //   内容像不像数学式，不像就原样保留美元符号。
      if (src[i] == r'$') {
        final end = src.indexOf(r'$', i + 1);
        if (end > i + 1) {
          final inner = src.substring(i + 1, end);
          // 排除跨行、超长（一行内价格区间误判的典型是跨段）
          if (!inner.contains('\n') &&
              inner.length <= 200 &&
              looksLikeLatex(inner)) {
            flush();
            spans.add(MdInlineMath.spanOf(inner, fontSize: base.fontSize));
            i = end + 1;
            continue;
          }
        }
      }

      buf.write(src[i]);
      i++;
    }
    flush();
    return spans;
  }
}