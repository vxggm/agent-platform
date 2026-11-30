// 协议信封清洗。
//
// 【这个文件解决什么问题】
//   后端（和工具调用框架）在正文里夹了一堆「给机器看」的标记：
//     <tool_result_Dhi8 name="edit_file" status="success">
//       <content>...<file-diff path="..."><![CDATA[ ... ]]></file-diff></content>
//     </tool_result_Dhi8>
//     <tool_call>{...}</tool_call>
//     <||DSML||parameter name="...">
//   这些如果原样渲染，用户看到的就是一整屏 XML/CDATA —— 截图里那坨
//   "神秘格式" 就是它。原版 Kotlin 用 stripProtocolWrappers() 处理
//   （见 app/src/main/java/.../ui/AgentChatMessages.kt:194-247），
//   这里按同一思路用 Dart 重写。
//
// 【清洗原则：保守】
//   绝不按「删掉看起来像 JSON 的内容」这种激进规则来 —— 那会吃掉正文。
//   只在「标记确实成对/确实是从标记开始到结尾」时才剥离。
//   理由和原版一致：流式阶段文本是逐块累加的，激进删除会让用户
//   先看到字、随后整块消失（闪烁）。
// 纯文本处理，不依赖 Flutter 控件。

/// 需要整体剥除的标签名（成对出现时连内容一起删）。
///
/// 【为什么这几个】
///   · tool_result_xxx：工具执行结果信封（后端回填给模型看的）
///   · tool_call / function_call：模型发起的工具调用
///   · function_result / function_response：OpenAI 老格式
///   · tool_use：Claude 格式
///   · file-diff：文件 diff 信封（里面包 CDATA）
///   · content：上面几个的子信封
const List<String> _kEnvelopeTags = <String>[
  'tool_result_[A-Za-z0-9_]+',
  'tool_result',
  'tool_call',
  'function_call',
  'function_result',
  'function_response',
  'tool_use',
  'file-diff',
  'fileDiff',
];

/// 成对信封：`<tag ...> ... </tag ...>`，非贪婪匹配到最近的闭合。
final List<RegExp> _pairRes = [
  for (final t in _kEnvelopeTags)
    RegExp(
      // (?is) 模拟：s = 让 . 匹配换行，i = 忽略大小写
      '<($t)\\b[^>]*>.*?</\\1\\s*>',
      caseSensitive: false,
      dotAll: true,
    ),
];

/// 未闭合信封：从开标签一路吃到结尾。
///
/// 【为什么直接吃到结尾】
///   原版注释写得很清楚：走到这一步还剩下的 `<tool_call>` 必然没有闭合标签
///   （完整块已在前面被移除），从这里往后全是协议载荷，不是人话。
final List<RegExp> _openRes = [
  for (final t in _kEnvelopeTags)
    RegExp('<($t)\\b[^>]*>.*\$', caseSensitive: false, dotAll: true),
];

/// DSML 标签：`<||DSML||xxx>`、`</||DSML||xxx>`、`<|DSML|xxx>`。
///
/// 【为什么正则长这样】
///   实际形态有三种前缀：`<`、`</` + 一根或两根竖线。
///   `<\/?\|*DSML\|*[^>]*>` 覆盖全部，且不会误伤普通的 `<div>`。
final RegExp _dsmlRe = RegExp(r'</?\|*DSML\|*[^>]*>', caseSensitive: false);

/// 独立的 CDATA 段（有些信封被剥掉后 CDATA 还残留）。
final RegExp _cdataRe =
    RegExp(r'<!\[CDATA\[.*?\]\]>', dotAll: true);

/// 单独成行的落单闭合标签，如 `</content>`、`</tool_result_Dhi8>`。
final RegExp _danglingCloseRe = RegExp(
  r'^[ \t]*</[A-Za-z_][A-Za-z0-9_.:-]*[ \t]*>[ \t]*$',
  multiLine: true,
);

/// 单独成行的落单开标签（无属性无内容），如 `<content>` alone。
final RegExp _danglingOpenRe = RegExp(
  r'^[ \t]*<[A-Za-z_][A-Za-z0-9_.:-]*[ \t]*>[ \t]*$',
  multiLine: true,
);

/// 连续 3 个以上换行压成 2 个（保留段落感，不产生大片空白）。
final RegExp _blankRunRe = RegExp(r'\n[ \t]*\n[ \t]*(?:\n[ \t]*)+');

/// 剥离协议信封，返回可以直接给人看/渲染 markdown 的文本。
///
/// 顺序与 Kotlin 原版一致：
///   1) 成对信封（最外层先死，内层随之消失）
///   2) 未闭合信封（吃到结尾）
///   3) DSML 标签
///   4) CDATA 残留
///   5) 落单标签行
///   6) 压空行
String stripProtocolWrappers(String text) {
  if (text.trim().isEmpty) return '';
  // 围栏保护：AI 若在 ``` 里演示 tool_call 格式，那段是给用户看的，不能剥。
  final segs = text.split('```');
  if (segs.length == 1) return _cleanSegment(text);
  final sb = StringBuffer();
  for (var i = 0; i < segs.length; i++) {
    if (i.isOdd) {
      sb.write('```');
      sb.write(segs[i]);
      if (i < segs.length - 1) sb.write('```');
    } else {
      sb.write(_cleanSegment(segs[i]));
    }
  }
  return sb.toString();
}

/// 单段清洗（真正的剥离逻辑）。
String _cleanSegment(String text) {
  var out = text;

  // 1) 成对信封。循环剥，因为可能嵌套多层（tool_result 里含 file-diff）。
  //    上限 8 轮防御性写法，避免病态输入导致长时间循环。
  for (var round = 0; round < 8; round++) {
    var changed = false;
    for (final re in _pairRes) {
      final next = out.replaceAll(re, '');
      if (next.length != out.length) {
        out = next;
        changed = true;
      }
    }
    if (!changed) break;
  }

  // 2) 未闭合信封：从标签开始吃到结尾。
  for (final re in _openRes) {
    out = out.replaceAll(re, '');
  }

  // 3) DSML 标记
  out = out.replaceAll(_dsmlRe, '');

  // 4) 残留 CDATA
  out = out.replaceAll(_cdataRe, '');

  // 5) 落单标签行
  out = out.replaceAll(_danglingCloseRe, '');
  out = out.replaceAll(_danglingOpenRe, '');

  // 6) 压空行 + 去首尾空白
  out = out.replaceAll(_blankRunRe, '\n\n').trim();

  return out;
}

// 判断文本里是否还残留明显协议痕迹（调试/兜底用）。
bool hasProtocolResidue(String text) {
  if (text.trim().isEmpty) return false;
  if (RegExp(r'<[A-Za-z_]+[^>]*\b(name|status|path)="[^"]*"')
      .hasMatch(text)) {
    return true;
  }
  if (text.contains('<![CDATA[')) return true;
  if (text.contains('DSML')) return true;
  if (RegExp(r'</?(tool_call|tool_result|function_call|file-diff|content)\b')
      .hasMatch(text)) {
    return true;
  }
  return false;
}

/// 把「需要渲染成一行的」文本压成纯文本预览（消息定位器/复制按钮用）。
String toPlainPreview(String raw, {int max = 120}) {
  final s = stripProtocolWrappers(raw).replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.length <= max ? s : '${s.substring(0, max)}…';
}
