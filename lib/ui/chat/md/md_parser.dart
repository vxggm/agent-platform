// Markdown 解析器 —— 输出 Operit2 同构的语义节点树。
//
// 【和 Operit2 的关系（重要）】
//   Operit2 的解析在 Rust（core/crates/foundation/util/src/MarkdownRenderStream.rs），
//   Dart 侧只拿到 `List<MarkdownNodeStable>` 去渲染。
//   我们拿不到 Rust，所以**自己用 Dart 写一份产出同样结构的解析器**：
//     · 输出格式与 Operit2 完全一致（MarkdownNodeStable 树）
//     · 渲染层因此可以 1:1 用 Operit2 那套
//   这就是主人说的「解析不抄，渲染 UI 抄」。
//
// 【为什么必须是树形（而不是我们原来的平铺块）】
//   原来 markdown_body.dart 逐行切块产出 Widget，块之间没有父子关系：
//     · 引用里套代码块 → 做不出（引用内文不再二次解析）
//     · 列表里套列表 → 做不出（没有 children 层级）
//   现在每个块把「自己的内部文本」递归解析成 children，
//   嵌套天然成立。
//
// 【从现有解析器继承的实战经验（不能丢）】
//   现有 markdown_body.dart 踩过的坑，这里全部保留：
//     ① 块级公式优先级最高（公式里有 | 会被表格误拆）
//     ② 代码围栏前面可能粘着正文（「一段代码```python」）
//     ③ 闭合围栏前面也可能粘着内容
//     ④ 流式时围栏可能还没闭合（要容忍）
import 'md_node.dart';

/// 解析 Markdown 源码，产出语义节点树。
///
/// [isStreaming] 为 true 时：
///   · 最后一个节点标记 isStreaming，渲染层会挂流式光标
///   · 未闭合的围栏/公式按「未闭合」处理，不吞后续内容
List<MarkdownNodeStable> parseMarkdownNodes(
  String source, {
  bool isStreaming = false,
}) {
  final parser = _Parser(
    source.replaceAll('\r\n', '\n'),
    isStreaming: isStreaming,
  );
  final nodes = parser.parseBlocks();
  if (isStreaming && nodes.isNotEmpty) {
    // 只有最后一个节点在流式（渲染层据此挂光标）
    final last = nodes.last;
    nodes[nodes.length - 1] = MarkdownNodeStable(
      type: last.type,
      content: last.content,
      isStreaming: true,
      stableKey: last.stableKey,
      children: last.children,
      headerLevel: last.headerLevel,
      sourcePrefix: last.sourcePrefix,
      linkUrl: last.linkUrl,
    );
  }
  return nodes;
}

class _Parser {
  _Parser(this.text, {required this.isStreaming});

  final String text;
  final bool isStreaming;

  /// 节点序号（用于生成 stableKey）。
  ///
  /// 【为什么需要 stableKey】
  ///   渲染层用它做节点级缓存的身份。同一个位置的节点内容变了，
  ///   stableKey 不变 → Flutter 复用同一个 Element → 只 diff 内容，
  ///   不会整棵子树重建。这是流式不卡的关键。
  int _seq = 0;

  String _nextKey() => 'n${_seq++}';

  /// 解析块级结构（顶层）。
  List<MarkdownNodeStable> parseBlocks() {
    final lines = text.split('\n');
    return _parseLines(lines);
  }

  /// 把一段行数组解析成节点列表（递归入口）。
  ///
  /// 【为什么是「行数组」而不是「字符串」】
  ///   嵌套解析时（引用块内部、列表项内部），
  ///   只需要把「去掉前缀后的子行集」递归喂进来，
  ///   不用反复做字符串切分。
  List<MarkdownNodeStable> _parseLines(List<String> lines) {
    final out = <MarkdownNodeStable>[];
    var i = 0;

    while (i < lines.length) {
      final line = lines[i];
      final trimmed = line.trim();

      // ---- 空行：跳过（段落间距由渲染层控制）----
      if (trimmed.isEmpty) {
        i++;
        continue;
      }

      // ---- ① 块级公式（优先级最高，必须在表格之前）----
      //
      // 【为什么最高】
      //   公式内容可能含 `|`（绝对值、集合竖线），
      //   先走表格分支会被拆成单元格。
      final mathResult = _tryParseBlockMath(lines, i);
      if (mathResult != null) {
        out.add(mathResult.node);
        i = mathResult.nextIndex;
        continue;
      }

      // ---- ② 代码围栏 ----
      final fenceResult = _tryParseFence(lines, i);
      if (fenceResult != null) {
        // 围栏前面粘着的零头（如「一段代码```python」）先吐成段落
        if (fenceResult.leadText.isNotEmpty) {
          out.add(_paragraphNode(fenceResult.leadText));
        }
        out.add(fenceResult.node);
        i = fenceResult.nextIndex;
        continue;
      }

      // ---- ③ 标题 ----
      final headingMatch = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(trimmed);
      if (headingMatch != null) {
        final level = headingMatch.group(1)!.length;
        final content = headingMatch.group(2)!.trim();
        out.add(
          MarkdownNodeStable(
            type: MarkdownNodeType.header,
            content: content,
            isStreaming: false,
            stableKey: _nextKey(),
            headerLevel: level,
            children: _parseInline(content),
          ),
        );
        i++;
        continue;
      }

      // ---- ④ 分割线 ----
      if (RegExp(r'^(---+|\*\*\*+|___+)$').hasMatch(trimmed)) {
        out.add(
          MarkdownNodeStable(
            type: MarkdownNodeType.horizontalRule,
            content: trimmed,
            isStreaming: false,
            stableKey: _nextKey(),
          ),
        );
        i++;
        continue;
      }

      // ---- ⑤ 引用块（递归解析内部）----
      final quoteMatch = RegExp(r'^>\s?(.*)$').firstMatch(trimmed);
      if (quoteMatch != null) {
        final quoteLines = <String>[];
        while (i < lines.length) {
          final m = RegExp(r'^>\s?(.*)$').firstMatch(lines[i].trim());
          if (m == null) break;
          quoteLines.add(m.group(1)!);
          i++;
        }
        out.add(
          MarkdownNodeStable(
            type: MarkdownNodeType.blockQuote,
            content: quoteLines.join('\n'),
            isStreaming: false,
            stableKey: _nextKey(),
            // 【嵌套的正解】引用内部再递归解析一次
            children: _parseLines(quoteLines),
          ),
        );
        continue;
      }

      // ---- ⑥ 表格 ----
      final tableResult = _tryParseTable(lines, i);
      if (tableResult != null) {
        out.add(tableResult.node);
        i = tableResult.nextIndex;
        continue;
      }

      // ---- ⑦ 列表项 ----
      final listMatch = RegExp(r'^(\s*)([-*+]|\d+\.)\s+(.*)$').firstMatch(line);
      if (listMatch != null) {
        final indent = listMatch.group(1)!;
        final marker = listMatch.group(2)!;
        final body = listMatch.group(3)!;
        final isOrdered = RegExp(r'^\d+\.$').hasMatch(marker);

        out.add(
          MarkdownNodeStable(
            type: isOrdered
                ? MarkdownNodeType.orderedList
                : MarkdownNodeType.unorderedList,
            content: body,
            isStreaming: false,
            stableKey: _nextKey(),
            // sourcePrefix 同时承载「缩进」和「符号」：
            //   渲染层用它的空格数算缩进，用符号区分有序/无序
            sourcePrefix: '$indent$marker ',
            children: _parseInline(body),
          ),
        );
        i++;
        continue;
      }

      // ---- ⑧ 图片独占一行 ----
      if (RegExp(r'^!\[[^\]]*\]\([^\)]+\)$').hasMatch(trimmed)) {
        out.add(
          MarkdownNodeStable(
            type: MarkdownNodeType.image,
            content: trimmed,
            isStreaming: false,
            stableKey: _nextKey(),
          ),
        );
        i++;
        continue;
      }

      // ---- ⑨ 普通段落：收集到空行或下一个块起点 ----
      final paraLines = <String>[];
      while (i < lines.length) {
        final l = lines[i];
        final t = l.trim();
        if (t.isEmpty) break;
        // 遇到其它块起点就停（保证块边界正确）
        if (_startsKnownBlock(lines, i)) break;
        paraLines.add(l);
        i++;
      }
      if (paraLines.isNotEmpty) {
        final content = paraLines.join('\n').trim();
        if (content.isNotEmpty) {
          out.add(_paragraphNode(content));
        }
      } else {
        // 防御：一行都没收集到也要前进，避免死循环
        i++;
      }
    }
    return out;
  }

  /// 段落节点。
  MarkdownNodeStable _paragraphNode(String content) {
    return MarkdownNodeStable(
      type: MarkdownNodeType.plainText,
      content: content,
      isStreaming: false,
      stableKey: _nextKey(),
      children: _parseInline(content),
    );
  }

  /// 判断某一行是否是新块的起点（用于截断段落）。
  bool _startsKnownBlock(List<String> lines, int i) {
    final t = lines[i].trim();
    if (t.isEmpty) return true;
    if (t.startsWith(r'$$') || t.startsWith(r'\[')) return true;
    // 【二代规则】行首最多 3 空格 + 至少 3 个反引号
    if (RegExp(r'^ {0,3}`{3,}').hasMatch(lines[i])) return true;
    if (RegExp(r'^#{1,6}\s').hasMatch(t)) return true;
    if (RegExp(r'^(---+|\*\*\*+|___+)$').hasMatch(t)) return true;
    if (RegExp(r'^>\s?').hasMatch(t)) return true;
    if (RegExp(r'^(\s*)([-*+]|\d+\.)\s+').hasMatch(lines[i])) return true;
    if (RegExp(r'^!\[[^\]]*\]\([^\)]+\)$').hasMatch(t)) return true;
    // 表格：本行以 | 行首 且 下一行是分隔行（真源同款）
    if (lines[i].startsWith('|') && i + 1 < lines.length) {
      final next = lines[i + 1].trim();
      if (RegExp(r'^\|[\|\-\:\s]+$').hasMatch(next) && next.contains('-')) {
        return true;
      }
    }
    return false;
  }

  // ============================================================
  // 块级构造：公式 / 围栏 / 表格
  // ============================================================

  /// 块级公式 `$$...$$` 或 `\[...\]`。
  _BlockResult? _tryParseBlockMath(List<String> lines, int start) {
    final first = lines[start].trim();
    final isBracket = first.startsWith(r'\[');
    if (!isBracket && !first.startsWith(r'$$')) return null;

    final open = isBracket ? r'\[' : r'$$';
    final close = isBracket ? r'\]' : r'$$';

    // 单行完整：$$ x=1 $$
    if (first.length > open.length + close.length &&
        first.endsWith(close)) {
      return _BlockResult(
        node: MarkdownNodeStable(
          type: MarkdownNodeType.blockLatex,
          content: first,
          isStreaming: false,
          stableKey: _nextKey(),
        ),
        nextIndex: start + 1,
      );
    }

    // 多行：收集到闭合定界符
    final buf = <String>[first];
    var i = start + 1;
    var closed = false;
    while (i < lines.length) {
      final l = lines[i];
      buf.add(l);
      if (l.trim().endsWith(close)) {
        closed = true;
        i++;
        break;
      }
      i++;
    }
    // 流式中未闭合也算一个公式节点（避免把后面吞成段落）
    if (!closed && !isStreaming && buf.length == 1) return null;

    return _BlockResult(
      node: MarkdownNodeStable(
        type: MarkdownNodeType.blockLatex,
        content: buf.join('\n'),
        isStreaming: false,
        stableKey: _nextKey(),
      ),
      nextIndex: i,
    );
  }

  /// 代码围栏 —— 1:1 照二代 `StreamMarkdownFencedCodeBlockPlugin` 的规则。
  ///
  /// 【二代真源 StreamMarkdownPlugin.rs:17-147 的关键点】
  ///   ① 开围栏：行首最多 3 个空格 + 至少 3 个反引号 + info string
  ///   ② 闭围栏：行首最多 3 个空格 + 反引号数 **>= 开围栏数** + 只剩空白
  ///   ③ 闭合行若有多余字符（如 ```` x`、`    ````）→ 算**代码内容**，
  ///      不能提前闭合（这正是以前代码块「断裂/后面格式全乱」的根因）
  ///   ④ 支持 4 个以上反引号（code 里含 ``` 时用 ```` 包裹）
  _FenceResult? _tryParseFence(List<String> lines, int start) {
    final raw = lines[start];

    // 开围栏：^( {0,3})(`{3,})(.*)$
    final opening = RegExp(r'^( {0,3})(`{3,})(.*)$').firstMatch(raw);
    if (opening == null) return null;
    final fenceLen = opening.group(2)!.length;
    final info = opening.group(3)!.trim();
    final indent = opening.group(1)!;

    // info string 里若还有反引号，不算合法开围栏
    if (info.contains('`')) return null;

    final leadText = ''; // 严格真源：围栏必须在行首（前导空格算缩进）
    final buf = <String>['$indent${'`' * fenceLen}$info'];
    var i = start + 1;
    var closed = false;
    while (i < lines.length) {
      final l = lines[i];
      // 闭围栏判定：indent(≤3) + 反引号(>=fenceLen) + 纯空白
      final cm = RegExp(r'^( {0,3})(`+)([ \t\r]*)$').firstMatch(l);
      if (cm != null && cm.group(2)!.length >= fenceLen) {
        closed = true;
        i++;
        break;
      }
      buf.add(l);
      i++;
    }
    if (!closed) {
      // 流式未闭合：保留已有内容（渲染层 parseCodeFence 会兜底）
      buf.add('`');
    }
    buf.add('`' * fenceLen);

    return _FenceResult(
      node: MarkdownNodeStable(
        type: MarkdownNodeType.codeBlock,
        // content 存完整围栏源码，MdCodeBlock 自己再解析
        content: buf.join('\n'),
        isStreaming: !closed,
        stableKey: _nextKey(),
      ),
      leadText: leadText,
      nextIndex: i,
    );
  }

  /// 表格：1:1 照二代 `StreamMarkdownTablePlugin` 的规则。
  ///
  /// 【二代真源 StreamMarkdownPlugin.rs:811-918】
  ///   ① 表格行**必须以 `|` 行首**（允许前导空格？真源不允许，只有行首 `|`）
  ///   ② 第二行是分隔行（`| --- | :---: |`）才认定是表格
  ///   ③ 后续行必须继续以 `|` 开头；遇到 `$`/`` ` ``/`#`/`>`/`*`/`-`/`+`
  ///      等块起点就结束，避免把后面的正文吞进表格
  _BlockResult? _tryParseTable(List<String> lines, int start) {
    if (start + 1 >= lines.length) return null;
    final header = lines[start];
    // 【关键修正】必须是行首 `|`（真源 at_start_of_line && c == '|'）
    if (!header.startsWith('|')) return null;

    final delimiter = lines[start + 1].trim();
    if (!delimiter.startsWith('|')) return null;
    // 分隔行只由 | - : 和空白组成，且至少有一个 -
    if (!RegExp(r'^\|[\|\-\:\s]+$').hasMatch(delimiter)) return null;
    if (!delimiter.contains('-')) return null;

    final buf = <String>[header, lines[start + 1]];
    var i = start + 2;
    while (i < lines.length) {
      final l = lines[i];
      if (!l.startsWith('|')) break; // 真源：非 | 行首即结束
      buf.add(l);
      i++;
    }

    return _BlockResult(
      node: MarkdownNodeStable(
        type: MarkdownNodeType.table,
        content: buf.join('\n'),
        isStreaming: false,
        stableKey: _nextKey(),
      ),
      nextIndex: i,
    );
  }

  // ============================================================
  // 行内解析：产出 children（这层让嵌套成立）
  // ============================================================

  /// 把一段文字解析成行内节点列表。
  ///
  /// 支持的语法（按扫描顺序）：
  ///   `**粗体**`  `*斜体*`  `~~删除线~~`  `<u>下划线</u>`
  ///   `` `行内代码` ``  `[文字](链接)`  `![alt](url)`
  ///   `$公式$` / `\(公式\)`
  ///
  /// 【为什么用「扫描 + 递归」而不是正则替换】
  ///   嵌套（粗体里套行内代码、链接里套粗体）要求语法树，
  ///   正则替换只能做一层。这里用「找到最外层的一对标记 → 递归解析内部」。
  List<MarkdownNodeStable> _parseInline(String text) {
    if (text.isEmpty) return const [];

    final out = <MarkdownNodeStable>[];
    final buf = StringBuffer();

    void flushText() {
      if (buf.isEmpty) return;
      out.add(
        MarkdownNodeStable(
          type: MarkdownNodeType.plainText,
          content: buf.toString(),
          isStreaming: false,
          stableKey: _nextKey(),
        ),
      );
      buf.clear();
    }

    var i = 0;
    while (i < text.length) {
      final rest = text.substring(i);

      // ---- 行内代码 `code`（优先级最高，内部不再解析）----
      if (rest.startsWith('`')) {
        final end = rest.indexOf('`', 1);
        if (end > 0) {
          flushText();
          out.add(
            MarkdownNodeStable(
              type: MarkdownNodeType.inlineCode,
              content: rest.substring(1, end),
              isStreaming: false,
              stableKey: _nextKey(),
            ),
          );
          i += end + 1;
          continue;
        }
        // 未闭合（流式中）：当普通字符
        buf.write('`');
        i++;
        continue;
      }

      // ---- 行内公式 $...$ 或 \(...\) ----
      if (rest.startsWith(r'\(')) {
        final end = rest.indexOf(r'\)', 2);
        if (end > 0) {
          flushText();
          out.add(
            MarkdownNodeStable(
              type: MarkdownNodeType.inlineLatex,
              content: rest.substring(0, end + 2),
              isStreaming: false,
              stableKey: _nextKey(),
            ),
          );
          i += end + 2;
          continue;
        }
      }
      if (rest.startsWith(r'$') && !rest.startsWith(r'$$')) {
        final end = rest.indexOf(r'$', 1);
        if (end > 0) {
          final inner = rest.substring(1, end);
          // 防「价格 $5 和 $10」误判：必须有 LaTeX 特征
          if (_looksLikeLatex(inner)) {
            flushText();
            out.add(
              MarkdownNodeStable(
                type: MarkdownNodeType.inlineLatex,
                content: rest.substring(0, end + 1),
                isStreaming: false,
                stableKey: _nextKey(),
              ),
            );
            i += end + 1;
            continue;
          }
        }
      }

      // ---- 图片 ![alt](url) ----
      if (rest.startsWith('![')) {
        final m = RegExp(r'^!\[([^\]]*)\]\(([^\)]+)\)').firstMatch(rest);
        if (m != null) {
          flushText();
          out.add(
            MarkdownNodeStable(
              type: MarkdownNodeType.image,
              content: m.group(0)!,
              isStreaming: false,
              stableKey: _nextKey(),
              children: [
                MarkdownNodeStable(
                  type: MarkdownNodeType.plainText,
                  content: m.group(1) ?? '',
                  isStreaming: false,
                  stableKey: _nextKey(),
                ),
              ],
              linkUrl: m.group(2),
            ),
          );
          i += m.group(0)!.length;
          continue;
        }
      }

      // ---- 链接 [文字](url) ----
      if (rest.startsWith('[')) {
        final m = RegExp(r'^\[([^\]]*)\]\(([^\)]+)\)').firstMatch(rest);
        if (m != null) {
          flushText();
          out.add(
            MarkdownNodeStable(
              type: MarkdownNodeType.link,
              content: m.group(1) ?? '',
              isStreaming: false,
              stableKey: _nextKey(),
              linkUrl: m.group(2),
              // 【嵌套】链接文字内部还能再解析（粗体链接等）
              children: _parseInline(m.group(1) ?? ''),
            ),
          );
          i += m.group(0)!.length;
          continue;
        }
      }

      // ---- 粗体 **text** ----
      if (rest.startsWith('**')) {
        final end = rest.indexOf('**', 2);
        if (end > 0) {
          flushText();
          out.add(
            MarkdownNodeStable(
              type: MarkdownNodeType.bold,
              content: rest.substring(2, end),
              isStreaming: false,
              stableKey: _nextKey(),
              children: _parseInline(rest.substring(2, end)),
            ),
          );
          i += end + 2;
          continue;
        }
        buf.write('**');
        i += 2;
        continue;
      }

      // ---- 删除线 ~~text~~ ----
      if (rest.startsWith('~~')) {
        final end = rest.indexOf('~~', 2);
        if (end > 0) {
          flushText();
          out.add(
            MarkdownNodeStable(
              type: MarkdownNodeType.strikethrough,
              content: rest.substring(2, end),
              isStreaming: false,
              stableKey: _nextKey(),
              children: _parseInline(rest.substring(2, end)),
            ),
          );
          i += end + 2;
          continue;
        }
        buf.write('~~');
        i += 2;
        continue;
      }

      // ---- 下划线 <u>text</u> ----
      if (rest.startsWith('<u>')) {
        final end = rest.indexOf('</u>', 3);
        if (end > 0) {
          flushText();
          out.add(
            MarkdownNodeStable(
              type: MarkdownNodeType.underline,
              content: rest.substring(3, end),
              isStreaming: false,
              stableKey: _nextKey(),
              children: _parseInline(rest.substring(3, end)),
            ),
          );
          i += end + 4;
          continue;
        }
      }

      // ---- 斜体 *text*（** 已在上方处理，这里只处理单星）----
      if (rest.startsWith('*') && !rest.startsWith('**')) {
        final end = rest.indexOf('*', 1);
        if (end > 0) {
          flushText();
          out.add(
            MarkdownNodeStable(
              type: MarkdownNodeType.italic,
              content: rest.substring(1, end),
              isStreaming: false,
              stableKey: _nextKey(),
              children: _parseInline(rest.substring(1, end)),
            ),
          );
          i += end + 1;
          continue;
        }
      }

      // ---- 换行 ----
      if (rest.startsWith('\n')) {
        flushText();
        out.add(
          MarkdownNodeStable(
            type: MarkdownNodeType.htmlBreak,
            content: '\n',
            isStreaming: false,
            stableKey: _nextKey(),
          ),
        );
        i++;
        continue;
      }

      buf.write(text[i]);
      i++;
    }

    flushText();
    return out;
  }

  /// 粗判是否像 LaTeX（防止「$5 和 $10」被当公式）。
  bool _looksLikeLatex(String s) {
    final t = s.trim();
    if (t.isEmpty) return false;
    if (t.contains('\\')) return true; // 含反斜杠命令，如 \frac
    if (t.contains('^') || t.contains('_')) return true;
    if (RegExp(r'[A-Za-z0-9\)\]]\s*[=<>]\s*[A-Za-z0-9\(\[]').hasMatch(t)) {
      return true;
    }
    return false;
  }
}

/// 块级解析的返回结果（节点 + 下一个扫描位置）。
class _BlockResult {
  const _BlockResult({required this.node, required this.nextIndex});

  final MarkdownNodeStable node;
  final int nextIndex;
}

/// 围栏解析结果（额外带「围栏前粘连的正文」）。
class _FenceResult {
  const _FenceResult({
    required this.node,
    required this.leadText,
    required this.nextIndex,
  });

  final MarkdownNodeStable node;
  final String leadText;
  final int nextIndex;
}