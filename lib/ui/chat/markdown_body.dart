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

import '../../theme/theme_store.dart';
import 'markdown.dart';
import 'math_block.dart';

class MarkdownBody extends StatelessWidget {
  const MarkdownBody({
    super.key,
    required this.data,
    this.selectable = true,
    this.streaming = false,
  });

  final String data;
  final bool selectable;

  /// 【照一代 BetterText 的 streaming 语义（AgentMarkdown.kt:99/137）】
  ///   内容还在生成时为 true：末尾没写完的语法（`**加粗`、未闭合的
  ///   ``` 围栏、`$\frac{`、`[链接](残缺url`）会被**补全或隐藏**，
  ///   而不是把原始符号闪出来、闭合瞬间又跳变。
  ///   这就是一代流式「丝滑感」的真正来源 —— 每个字符出现时的
  ///   形态就是它的最终形态。
  final bool streaming;

  /// 解析结果缓存。
  ///
  /// 【这是「流式卡卡」的根治点】
  ///   之前每次 build 都从头跑 _parse：逐行正则 + 逐字符扫描行内样式。
  ///   流式时页面每 16ms setState 一次，十几条历史消息全部重解析，
  ///   一条长回答就是几万字符 × 十几条 —— UI 线程被解析喂满，
  ///   表现就是「明明 60fps 却一顿一顿」。
  ///
  ///   Flutter 没有 Compose 的 remember，所以自己做一个按文本内容做键的
  ///   LRU：历史消息文本不变 → 永远命中；只有正在流式的那条会 miss。
  static final Map<String, List<Widget>> _cache = <String, List<Widget>>{};
  static const int _cacheMax = 40;

  static List<Widget> _parseCached(String src, bool selectable,
      {bool streaming = false}) {
    // 流式文本每帧都在变，缓存永远 miss 还白占空间 → 直接绕过
    if (streaming) return _parseStatic(src, selectable);
    // 【2026-12-09 深色模式适配】缓存 key 必须带主题指纹：
    //   widget 里固化了构建时的字色（AColors.ink / accent / muted），
    //   只按「selectable + 文本」缓存的话，浅色渲染的黑字在切到深色后
    //   会命中旧缓存，深色底上显示黑字 → 糊成一片。加主题指纹后，
    //   切主题即 miss → 用新色重渲染。
    final themeKey = '${AColors.p.isDark ? 1 : 0}_${AColors.p.accent.value}';
    final key = '${selectable ? 1 : 0}\u0000$themeKey\u0000$src';
    final hit = _cache[key];
    if (hit != null) return hit;

    final blocks = _parseStatic(src, selectable);

    // 超出上限就丢掉最早插入的一批（InsertionOrder 天然近似 LRU）
    if (_cache.length >= _cacheMax) {
      final drop = _cache.keys.take(_cacheMax ~/ 2).toList();
      for (final k in drop) {
        _cache.remove(k);
      }
    }
    _cache[key] = blocks;
    return blocks;
  }

  @override
  Widget build(BuildContext context) {
    final src = streaming ? _completeStreaming(data) : data;
    final blocks = _parseCached(src, selectable, streaming: streaming);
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
  // 流式尾块补全（照一代 BetterText MarkdownStreamParser 语义）
  // ============================================================

  /// 把源文本里**未闭合**的语法补全闭合，让流式渲染的每个字符
  /// 出现时就是最终形态，而不是「先显示 `**`，闭合瞬间跳成粗体」。
  ///
  /// 【只补不改】
  ///   所有动作都是在**末尾追加闭合标记**或**剥掉残缺链接**，
  ///   绝不改动已有内容 —— 流完之后的正式渲染（streaming=false）
  ///   依然吃原文。
  static String _completeStreaming(String src) {
    if (src.isEmpty) return src;
    var out = src;

    // ---- 1. 代码围栏 ```：奇偶配对 ----
    if ('```'.allMatches(out).length.isOdd) {
      out = '$out\n```';
    }

    // ---- 2. 块级公式 $$：奇偶配对 ----
    if (r'$$'.allMatches(out).length.isOdd) {
      out = '$out\n' + r'$$';
    }

    // ---- 3. 行内标记线性扫描 ----
    //
    // 【为什么扫完再补，而不是边扫边改】
    //   多个未闭合标记可能嵌套（`**${...` ），必须按「后开先闭」
    //   逆序补，才能让每一层都正确闭合。
    var inFence = false;
    final open = <String>[];
    var i = 0;
    while (i < out.length) {
      if (out.startsWith('```', i)) {
        inFence = !inFence;
        i += 3;
        continue;
      }
      if (inFence) {
        i++;
        continue;
      }
      final c = out[i];

      // 行内代码：连续反引号长度必须首尾一致（与 _buildSpans 同规则）
      if (c == '`') {
        var j = i;
        while (j < out.length && out[j] == '`') {
          j++;
        }
        final n = j - i;
        if (n >= 3) {
          inFence = !inFence;
          i = j;
          continue;
        }
        // 找「恰好 n 个」的收尾
        var k = j;
        var found = -1;
        while (k < out.length) {
          if (out[k] == '`') {
            var e = k;
            while (e < out.length && out[e] == '`') {
              e++;
            }
            if (e - k == n) {
              found = k;
              break;
            }
            k = e;
            continue;
          }
          k++;
        }
        if (found >= 0) {
          i = found + n;
        } else {
          open.add('`' * n);
          i = j;
        }
        continue;
      }

      // 粗体 / 斜体 / 删除线（** __ * _ ~~）
      if (c == '*' || c == '_' || c == '~') {
        final mark =
            (i + 1 < out.length && out[i + 1] == c) ? '$c$c' : c;
        final end = out.indexOf(mark, i + mark.length);
        if (end > i) {
          i = end + mark.length;
        } else {
          open.add(mark);
          i += mark.length;
        }
        continue;
      }

      // 行内公式 \$...\$（不跨行才算，与 _buildSpans 同规则）
      if (c == r'$') {
        final end = out.indexOf(r'$', i + 1);
        if (end > i && !out.substring(i + 1, end).contains('\n')) {
          i = end + 1;
        } else {
          open.add(r'$');
          i++;
        }
        continue;
      }

      i++;
    }

    // 逆序补闭合（后开先闭）
    for (final m in open.reversed) {
      out += m;
    }

    // ---- 4. 残缺链接：[文字](url 没等到 ) —— 剥掉（隐藏语义） ----
    //
    // 【为什么剥而不是补 】
    //   补个 ) 会得到一个指向半截 URL 的死链，用户一点就 404；
    //   一代 BetterText 对这种情况是隐藏，这里对齐。
    out = out.replaceFirst(RegExp(r'\[[^\]\n]*\]\([^)\n]*$'), '');

    return out;
  }

  // ============================================================
  // 列表解析相关（嵌套支持）
  // ============================================================

  /// 列表行正则：前导空白 + 标记 + 内容。
  ///
  /// 捕获组：1 = 前导空白，2 = 标记（- * + 或 1. / 2)），3 = 内容。
  /// 【注意用未 trim 的原始行匹配】——
  ///   层级完全靠捕获组 1 的长度还原，trim 一次信息就没了。
  static final RegExp _listRe = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$');

  /// 按缩进把扁平节点表建成树，再渲染成 Widget。
  ///
  /// 【算法：缩进栈】
  ///   用一个「最后一次出现该缩进的节点」栈：
  ///     遇到 indent > 栈顶缩进 → 挂到栈顶节点的 children，入栈
  ///     遇到 indent == 栈顶缩进 → 同级，把栈顶换成当前节点
  ///     遇到 indent < 栈顶缩进  → 弹栈直到找到合适层级
  ///   这是所有 markdown 解析器处理嵌套列表的标准做法，
  ///   好处是对「2 空格」「4 空格」「混合 tab」都自适应。
  static Widget _renderListTree(List<_ListNode> flat, bool selectable) {
    final roots = _buildListTree(flat);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final n in roots) _renderListNode(n, selectable, 0),
      ],
    );
  }

  static List<_ListNode> _buildListTree(List<_ListNode> flat) {
    final roots = <_ListNode>[];
    // 栈里存 (节点, 它的缩进)，栈底永远是第一个根节点
    final stack = <_ListNode>[];

    for (final node in flat) {
      // 弹栈：找到第一个缩进严格小于当前节点的祖先
      while (stack.isNotEmpty && stack.last.indent >= node.indent) {
        stack.removeLast();
      }
      if (stack.isEmpty) {
        roots.add(node);
      } else {
        stack.last.children.add(node);
      }
      stack.add(node);
    }
    return roots;
  }

  /// 渲染单个节点（含递归渲染子节点）。
  ///
  /// 缩进规则：每层 14dp（比正文行高略小，视觉上收得紧一些）；
  /// 项目符号用 MdBullet 统一画，任务框用 MdTaskBox。
  static Widget _renderListNode(
    _ListNode node,
    bool selectable,
    int depth,
  ) {
    // 防御性深度上限：真遇到病态输入（几万层缩进）也不会把栈撑爆
    if (depth > 8) {
      return _InlineText(
        text: node.content,
        base: bodyStyle,
        selectable: selectable,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: depth * 14.0,
            bottom: 3,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (node.isTask)
                MdTaskBox(checked: node.checked)
              else
                MdBullet(ordered: node.ordered, index: node.ordinal),
              Expanded(
                child: _InlineText(
                  text: node.content,
                  base: bodyStyle,
                  selectable: selectable,
                ),
              ),
            ],
          ),
        ),
        for (final child in node.children)
          _renderListNode(child, selectable, depth + 1),
      ],
    );
  }

  static List<Widget> _parseStatic(String src, bool selectable) {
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
      //
      // 【为什么不能只判「行首是 ```」】
      //   AI 极爱这么写：
      //       一段稍微长一点的代码```python
      //       def f(): ...
      //       ```
      //   反引号前面粘了半句正文。旧逻辑只认行首，于是这一行进不了围栏分支，
      //   _startsKnownBlock 也不认它 → 整段 python 被段落分支当普通文字吞掉，
      //   源码里的 ``` 原样露在气泡里 —— 就是主人截图那个样子。
      //
      //   现在：只要本行**含有** ``` 且后面跟的是合理的语言标签，就当围栏起点，
      //   把前面的零头单独渲染成一段正文。
      //
      // 【为什么还要校验标签形态】
      //   不然正文里一句「用 ``` 三个反引号包裹」也会被当成开围栏，
      //   把后面整段正文吞进代码块。合法标签只可能是 python / c++ / bash 这类。
      final fence = _parseFence(trimmed);
      if (fence != null) {
        // 围栏前面的零头（如「一段稍微长一点的代码」）先吐成一段正文
        if (fence.fenceAt > 0) {
          final lead = trimmed.substring(0, fence.fenceAt).trim();
          if (lead.isNotEmpty) {
            out.add(_InlineText(
              text: lead,
              base: bodyStyle,
              selectable: selectable,
            ));
          }
        }

        // A 类：开闭同行，直接出一个代码块
        if (fence.inlineClosed) {
          out.add(MdCodeBlock(
            code: fence.inlineCode,
            language: fence.lang.isEmpty ? null : fence.lang,
          ));
          i++;
          continue;
        }

        // B / C 类：往下收集到闭合围栏
        final buf = <String>[];
        if (fence.inlineCode.isNotEmpty) buf.add(fence.inlineCode);
        i++;
        // 闭合判定放宽成 contains：AI 也常写「代码结束```」
        while (i < lines.length && !lines[i].contains('```')) {
          buf.add(lines[i]);
          i++;
        }
        if (i < lines.length) {
          // 闭合行前面可能还有零头，一并算进代码里（宁可多留不可丢）
          final closeLine = lines[i];
          final closeAt = closeLine.indexOf('```');
          final tail = closeLine.substring(0, closeAt).trimRight();
          if (tail.isNotEmpty) buf.add(tail);
          i++;
        }
        out.add(MdCodeBlock(
          code: buf.join('\n'),
          language: fence.lang.isEmpty ? null : fence.lang,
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

      // --- 列表（无序 / 有序 / 任务框，支持任意层级嵌套） ---
      //
      // 【为什么重写：之前缩进被彻底丢弃】
      //   旧实现用 lines[i].trim() 后匹配 ^[-*+]\s+，
      //   trim 把缩进吃掉了，于是
      //     - 父项
      //       - 子项
      //   两行都被当成同级，渲染成扁平的圆点列 —— 这就是
      //   主人说的「输出格式无法嵌套」。
      //
      //   现做法：用**未 trim 的原始行**量出前导空格数作为层级，
      //   先收集成扁平节点表，再按缩进栈递归建树。
      //   制表符统一按 4 空格折算（tab 宽度不固定，必须先归一）。
      if (_listRe.hasMatch(line)) {
        final nodes = <_ListNode>[];
        var orderedCounter = <int, int>{}; // 缩进 → 当前序号

        while (i < lines.length) {
          final raw = lines[i];
          final m = _listRe.firstMatch(raw);
          if (m != null) {
            final indentWidth =
                m.group(1)!.replaceAll('\t', '    ').length;
            final marker = m.group(2)!;
            final isOrdered = !RegExp(r'^[-*+]$').hasMatch(marker);
            var content = m.group(3)!;

            // 任务框：- [ ] / - [x]
            var isTask = false;
            var checked = false;
            final task =
                RegExp(r'^\[([ xX])\]\s+(.*)$').firstMatch(content);
            if (task != null) {
              isTask = true;
              checked = task.group(1)!.toLowerCase() == 'x';
              content = task.group(2)!;
            }

            // 有序列表的序号按「同缩进层级」独立计数
            final ordinal = isOrdered
                ? (orderedCounter[indentWidth] =
                    (orderedCounter[indentWidth] ?? 0) + 1)
                : 0;

            nodes.add(_ListNode(
              indent: indentWidth,
              ordered: isOrdered,
              ordinal: ordinal,
              content: content,
              isTask: isTask,
              checked: checked,
            ));
            i++;
            continue;
          }

          // 空行：列表结束
          if (raw.trim().isEmpty) break;

          // 续行：缩进更深、且不是另一个块的开头 → 并入上一项
          //   （markdown 常见的「列表项里换行继续写」）
          if (RegExp(r'^\s+').hasMatch(raw) &&
              nodes.isNotEmpty &&
              !_startsKnownBlock(lines, i)) {
            nodes.last.content = '${nodes.last.content} ${raw.trim()}';
            i++;
            continue;
          }

          break;
        }

        out.add(_renderListTree(nodes, selectable));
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
    //
    // ⚠ 直接调 _parseFence，不再自己写一份判断。
    //   两边判定必须**逐字一致**：一旦这里比上游宽或窄，就会出现
    //   「段落 break 了但没人接」的空档 —— 轻则内容被吞，
    //   重则 buf 为空、i 不推进，主线程死循环黑屏。
    if (_parseFence(t) != null) return true;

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

    // 嵌套列表：原始行（未 trim）能匹配 _listRe 也算块起始。
    // ⚠ 这一条必须加：上面两条用的是 trim 后的文本，只认顶层；
    //   嵌套子项（有前导空格）会漏判，然后被段落分支当成普通文字吃掉。
    if (_listRe.hasMatch(t)) return true;

    return false;
  }

  /// 判断一行是否是「开围栏」，是则返回解析结果。
  ///
  /// 【为什么抽成函数】
  ///   `_parseStatic` 的分支判定和 `_startsKnownBlock` 的 break 判定
  ///   必须**逐字一致**。之前两边各写一遍，改了一个忘了另一个，
  ///   就直接出现「上游不认领、这里认领」的空档 → 内容被吞或死循环。
  ///   现在两边都调它，物理上不可能跑偏。
  ///
  /// 【三种合法形态】
  ///   A. 同行闭合：```python print(1)```
  ///   B. 纯开围栏：```   或   ```python
  ///   C. 开围栏 + 同行首行代码：```python import os
  /// 其余（正文里只是「提到」反引号）一律不认领。
  ///
  /// 【为什么允许围栏前面有正文】
  ///   AI 极爱写「一段稍微长一点的代码```python」这种，反引号粘在
  ///   半句话后面。只认行首就会让整段代码被当普通文字吞掉 —— 主人
  ///   截图看到的就是这个。允许前缀，把前缀单独渲染成一段正文。
  static _Fence? _parseFence(String trimmed) {
    final fenceAt = trimmed.indexOf('```');
    if (fenceAt < 0) return null;

    final rest = trimmed.substring(fenceAt + 3).trim();

    // 语言标签：只认 ASCII 形态（python / c++ / bash / c# / .env …）
    const labelPat = r'^([A-Za-z0-9_+\-.#]{1,20})(?:\s+|$)';

    /// 取「标签 + 后面剩下的代码」。
    /// 没有合法标签时整段都算代码（宁可把 `x` 当代码，也别把整行吞掉）。
    (String, String) splitLabel(String s) {
      final m = RegExp(labelPat).firstMatch(s);
      if (m == null) return ('', s.trim());
      return (m.group(1)!, s.substring(m.end).trim());
    }

    final closeIdx = rest.indexOf('```');
    if (closeIdx >= 0) {
      // A：同行闭合   ```python print(1)```
      final (lang, code) = splitLabel(rest.substring(0, closeIdx).trim());
      return _Fence(
        fenceAt: fenceAt,
        lang: lang,
        inlineCode: code,
        inlineClosed: true,
      );
    }

    if (rest.isEmpty) {
      // B：裸围栏   ```
      return _Fence(
        fenceAt: fenceAt,
        lang: '',
        inlineCode: '',
        inlineClosed: false,
      );
    }

    // C：标签 + 可能的首行代码   ```python import os
    final (lang, code) = splitLabel(rest);
    if (lang.isEmpty) return null; // 不像标签 → 正文里只是提到反引号
    return _Fence(
      fenceAt: fenceAt,
      lang: lang,
      inlineCode: code,
      inlineClosed: false,
    );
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

/// 代码围栏的解析结果（`_parseFence` 返回值）。
class _Fence {
  const _Fence({
    required this.fenceAt,
    required this.lang,
    required this.inlineCode,
    required this.inlineClosed,
  });

  /// 反引号在这一行里的起始下标（>0 说明前面粘着正文，要先单独渲染）。
  final int fenceAt;

  /// 语言标签（可能为空字符串）。
  final String lang;

  /// 围栏后同一行里的代码（A / C 类会有，B 类为空）。
  final String inlineCode;

  /// 开闭是否在同一行（A 类 true，B / C 类 false）。
  final bool inlineClosed;
}

/// 列表节点（解析期中间结构）。
///
/// 【为什么要先收集再建树】
///   Markdown 的嵌套靠「缩进宽度」隐式表达，没有闭合标记。
///   逐行扫描时无法预先知道某节点有没有子节点，
///   所以先铺平成带 indent 的节点表，再按缩进栈一次性建树。
///   这样任意深度都能正确嵌套，也不依赖固定的 2/4 空格约定。
class _ListNode {
  _ListNode({
    required this.indent,
    required this.ordered,
    required this.ordinal,
    required this.content,
    required this.isTask,
    required this.checked,
  });

  /// 前导空格宽度（tab 已折算成 4 空格）。
  final int indent;

  /// true = 有序列表，false = 无序列表。
  final bool ordered;

  /// 有序列表在本层级内的序号（从 1 开始）。
  final int ordinal;

  /// 该项正文（已剥掉标记与任务框）。
  String content;

  /// 是否任务框项。
  final bool isTask;

  /// 任务框是否勾选。
  final bool checked;

  /// 子节点（解析阶段为空，建树阶段填充）。
  final List<_ListNode> children = <_ListNode>[];
}

/// 行内样式渲染：粗体 / 斜体 / 删除线 / 行内代码 / 链接。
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
      //
      // 【这里是「AI 回答整块代码被吞进行内代码」的根因，务必看懂】
      //   旧逻辑只做了一件事：从 i 往后找**下一个**反引号当收尾。
      //   于是 AI 写「示例：```python」这种（正文里先说一句，再用三反引号开围栏）
      //   会命中下面这条灾难链：
      //     · 正文 `示例：` 里的那个单反引号被当成行内代码的**开头**
      //     · indexOf('`', i+1) 找到了围栏的**第一个**反引号当收尾
      //     · 于是 `python` 被判成行内代码（截图里正是这个样子）
      //     · 剩下的两个反引号 + 整段代码，继续被后面的逻辑当行内代码吃
      //   → 整块 python 代码变成一行灰底的行内代码，缩进/换行全丢。
      //
      // 【正确做法：实测反引号**连续长度**】
      //   Markdown 规范里行内代码的定界符是「N 个连续反引号」，
      //   收尾必须是「同样 N 个」。所以：
      //     · 数出开头连续反引号个数 n
      //     · n >= 3 立刻放弃（那是块级围栏，交给上层 _parseStatic 处理）
      //     · 收尾必须也是恰好 n 个连续反引号
      //   这样单反引号永远不可能"跨过"三反引号围栏。
      if (src[i] == '`') {
        // 数开头连续反引号
        var openEnd = i;
        while (openEnd < src.length && src[openEnd] == '`') {
          openEnd++;
        }
        final n = openEnd - i;

        // n >= 3 = 代码围栏，不是行内代码。原样输出，别吞。
        if (n >= 3) {
          buf.write(src.substring(i, openEnd));
          i = openEnd;
          continue;
        }

        // 找「恰好 n 个」的收尾
        var j = openEnd;
        var closeAt = -1;
        while (j < src.length) {
          if (src[j] == '`') {
            var k = j;
            while (k < src.length && src[k] == '`') {
              k++;
            }
            // 连续长度必须与开头一致
            if (k - j == n) {
              closeAt = j;
              break;
            }
            j = k; // 长度不符，跳过这一整段反引号
            continue;
          }
          j++;
        }

        if (closeAt > openEnd) {
          flush();
          spans.add(TextSpan(
            text: src.substring(openEnd, closeAt),
            style: inlineCodeStyle,
          ));
          i = closeAt + n;
          continue;
        }

        // 没有配对的收尾：把开头的反引号当普通字符写出去，
        // 绝不能"什么都不做"就 i++ —— 那样会丢掉字符。
        buf.write(src.substring(i, openEnd));
        i = openEnd;
        continue;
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