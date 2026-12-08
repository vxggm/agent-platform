// Rust Markdown 解析器 FFI —— 接二代 Operit2 真实解析链（operit-util）。
//
// 【架构】
//   Rust 侧（rust-markdown/）：MarkdownRenderStream::fromContent() → 事件流 JSON
//   本文件：FFI 调 Rust → 事件 JSON 反序列化 → 精简版 Builder → List<MarkdownNodeStable>
//   渲染层 md_node_view.dart 完全不动（吃的还是节点树）。
//
// 【事件→节点 Builder 来源】
//   二代 StreamMarkdownRendererState.dart 的 MarkdownEventNodeBuilder（1111 行）。
//   这里照搬核心路径：startBlock/appendBlock/setBlockPrefix/startInlineStyle/
//   endInlineStyle/startInline/appendInline/complete。
//   砍掉：XML 子流、savepoint/rollback、快照（我们的工具走 ToolPart，不用 XML）。
//
// 【markdownNodeTypeFromLabel】逐字照抄二代 1076-1101 行。
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart' as pffi;

import 'md_node.dart';

/// FFI 绑定（懒加载，失败返回 null → Dart fallback）。
class _MdBindings {
  _MdBindings._(this._lib)
      : parse = _lib.lookupFunction<
            ffi.Pointer<ffi.Int8> Function(ffi.Pointer<ffi.Uint8>, ffi.Int32),
            ffi.Pointer<ffi.Int8> Function(ffi.Pointer<ffi.Uint8>, int)>(
            'markdown_parse_json'),
        free = _lib.lookupFunction<
            ffi.Void Function(ffi.Pointer<ffi.Int8>),
            void Function(ffi.Pointer<ffi.Int8>)>('markdown_free');

  final ffi.DynamicLibrary _lib;
  final ffi.Pointer<ffi.Int8> Function(ffi.Pointer<ffi.Uint8>, int) parse;
  final void Function(ffi.Pointer<ffi.Int8>) free;

  static _MdBindings? _instance;
  static _MdBindings? tryLoad() {
    if (_instance != null) return _instance;
    if (!Platform.isAndroid) return null;
    try {
      final lib = ffi.DynamicLibrary.open('libmarkdown_parser.so');
      _instance = _MdBindings._(lib);
      return _instance;
    } catch (_) {
      return null;
    }
  }
}

/// 用 Rust 解析。返回 null = 不可用（Dart fallback）。
///
/// [isStreaming] 为 true 时把最后一个节点标为流式（渲染层据此挂打字机光标），
/// 与 Dart 版 parseMarkdownNodes 的语义保持一致。
List<MarkdownNodeStable>? parseMarkdownNodesRust(
  String source, {
  bool isStreaming = false,
}) {
  final b = _MdBindings.tryLoad();
  if (b == null) return null;
  final bytes = utf8.encode(source);
  final ptr = pffi.malloc<ffi.Uint8>(bytes.length + 1);
  try {
    for (var i = 0; i < bytes.length; i++) {
      ptr[i] = bytes[i];
    }
    ptr[bytes.length] = 0;
    final resultPtr = b.parse(ptr, bytes.length);
    if (resultPtr == ffi.nullptr) return null;
    try {
      final json = resultPtr.cast<pffi.Utf8>().toDartString();
      final events = jsonDecode(json) as List;
      final nodes = _eventsToNodes(events);
      if (isStreaming && nodes.isNotEmpty) {
        // 只有最后一个节点在流式（照 Dart 版语义）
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
    } finally {
      b.free(resultPtr);
    }
  } catch (_) {
    // Rust 解析异常一律 fallback 到 Dart，绝不崩 App
    return null;
  } finally {
    pffi.malloc.free(ptr);
  }
}

// ---------------- 事件 → 节点（照搬二代 Builder 核心路径）----------------

class _Event {
  _Event(this.type, this.map);
  final String type;
  final Map<String, dynamic> map;

  String? get value => map['value'] as String?;
  int? get blockId => map['blockId'] as int?;
  int? get inlineId => map['inlineId'] as int?;
  String? get nodeType => map['nodeType'] as String?;
  int? get headerLevel => map['headerLevel'] as int?;
}

/// 逐字照抄二代 markdownNodeTypeFromLabel（1076-1101）。
MarkdownNodeType _nodeTypeFromLabel(String? label) {
  switch (label) {
    case null:
      return MarkdownNodeType.plainText;
    case 'Header':
      return MarkdownNodeType.header;
    case 'BlockQuote':
      return MarkdownNodeType.blockQuote;
    case 'CodeBlock':
      return MarkdownNodeType.codeBlock;
    case 'OrderedList':
      return MarkdownNodeType.orderedList;
    case 'UnorderedList':
      return MarkdownNodeType.unorderedList;
    case 'HorizontalRule':
      return MarkdownNodeType.horizontalRule;
    case 'BlockLatex':
      return MarkdownNodeType.blockLatex;
    case 'Table':
      return MarkdownNodeType.table;
    case 'XmlBlock':
      return MarkdownNodeType.xmlBlock;
    case 'Image':
      return MarkdownNodeType.image;
    case 'Bold':
      return MarkdownNodeType.bold;
    case 'Italic':
      return MarkdownNodeType.italic;
    case 'InlineCode':
      return MarkdownNodeType.inlineCode;
    case 'Link':
      return MarkdownNodeType.link;
    case 'Strikethrough':
      return MarkdownNodeType.strikethrough;
    case 'Underline':
      return MarkdownNodeType.underline;
    case 'InlineLatex':
      return MarkdownNodeType.inlineLatex;
    case 'HtmlBreak':
      return MarkdownNodeType.htmlBreak;
    case 'FootnoteReference':
      return MarkdownNodeType.footnoteReference;
    case 'FootnoteDefinition':
      return MarkdownNodeType.footnoteDefinition;
    default:
      return MarkdownNodeType.plainText;
  }
}

/// 可变节点（照搬二代 MutableMarkdownNode 的精简版）。
class _MutNode {
  _MutNode(this.type, this.key, {this.headerLevel, this.linkUrl});
  MarkdownNodeType type;
  final String key;
  final int? headerLevel;
  String? linkUrl;
  String sourcePrefix = '';
  final StringBuffer content = StringBuffer();
  final List<_MutNode> children = <_MutNode>[];

  MarkdownNodeStable toStable() => MarkdownNodeStable(
        type: type,
        content: content.toString(),
        isStreaming: false,
        stableKey: key,
        headerLevel: headerLevel,
        sourcePrefix: sourcePrefix,
        linkUrl: linkUrl,
        children: [for (final c in children) c.toStable()],
      );
}

class _Builder {
  final List<_MutNode> nodes = <_MutNode>[];
  final Map<int, _MutNode> blocks = <int, _MutNode>{};
  final Map<String, _MutNode> inlines = <String, _MutNode>{};
  final Map<String, String> pendingInlineKeys = <String, String>{};
  final Map<int, List<_MutNode>> styleStacks = <int, List<_MutNode>>{};

  String _ikey(int b, int i) => '$b/$i';

  void startBlock(int id, String? label, int? level) {
    final node = _MutNode(_nodeTypeFromLabel(label), 'block-$id',
        headerLevel: level);
    nodes.add(node);
    blocks[id] = node;
  }

  void appendBlock(int id, String text) {
    blocks[id]?.content.write(text);
  }

  void setBlockPrefix(int id, String prefix) {
    final b = blocks[id];
    if (b != null) b.sourcePrefix = prefix;
  }

  void startInlineStyle(int bid, int iid, String? label, String? url) {
    final block = blocks[bid];
    if (block == null) return;
    final stack = styleStacks.putIfAbsent(bid, () => <_MutNode>[]);
    final parent = stack.isEmpty ? block : stack.last;
    final node =
        _MutNode(_nodeTypeFromLabel(label), 'block-$bid-style-$iid', linkUrl: url);
    parent.children.add(node);
    stack.add(node);
  }

  void endInlineStyle(int bid, int iid) {
    final stack = styleStacks[bid];
    if (stack != null && stack.isNotEmpty) stack.removeLast();
  }

  void startInline(int bid, int iid, String? label) {
    final block = blocks[bid];
    if (block == null) return;
    final key = _ikey(bid, iid);
    pendingInlineKeys[key] = label ?? 'PlainText';
  }

  void appendInline(int bid, int iid, String text) {
    final block = blocks[bid];
    if (block == null) return;
    final key = _ikey(bid, iid);
    final label = pendingInlineKeys[key];
    if (label == null) return;
    var node = inlines[key];
    if (node == null) {
      final stack = styleStacks[bid];
      final parent = (stack == null || stack.isEmpty) ? block : stack.last;
      node = _MutNode(_nodeTypeFromLabel(label), 'block-$bid-inline-$iid');
      parent.children.add(node);
      inlines[key] = node;
    }
    node.content.write(text);
  }

  void complete() {
    // 二代在这里 finalize 未闭合的 inline/latex；精简版节点已即时创建，无需额外动作。
  }

  List<MarkdownNodeStable> toNodes() => [for (final n in nodes) n.toStable()];
}

List<MarkdownNodeStable> _eventsToNodes(List<dynamic> raw) {
  final b = _Builder();
  for (final item in raw) {
    if (item is! Map) continue;
    final e = _Event(item['type'] ?? '', Map<String, dynamic>.from(item));
    switch (e.type) {
      case 'reset':
        return const [];
      case 'markdownBlockStart':
        if (e.blockId != null) {
          b.startBlock(e.blockId!, e.nodeType, e.headerLevel);
        }
        break;
      case 'markdownBlockChunk':
        if (e.blockId != null && e.value != null) {
          b.appendBlock(e.blockId!, e.value!);
        }
        break;
      case 'markdownBlockPrefix':
        if (e.blockId != null && e.value != null) {
          b.setBlockPrefix(e.blockId!, e.value!);
        }
        break;
      case 'markdownInlineStyleStart':
        if (e.blockId != null && e.inlineId != null) {
          b.startInlineStyle(e.blockId!, e.inlineId!, e.nodeType, e.value);
        }
        break;
      case 'markdownInlineStyleEnd':
        if (e.blockId != null && e.inlineId != null) {
          b.endInlineStyle(e.blockId!, e.inlineId!);
        }
        break;
      case 'markdownInlineStart':
        if (e.blockId != null && e.inlineId != null) {
          b.startInline(e.blockId!, e.inlineId!, e.nodeType);
        }
        break;
      case 'markdownInlineChunk':
        if (e.blockId != null && e.inlineId != null && e.value != null) {
          b.appendInline(e.blockId!, e.inlineId!, e.value!);
        }
        break;
      case 'completed':
        b.complete();
        break;
      // 'chunk' / 'markdownBlockEnd' / 'savepoint' / 'rollback' 精简版忽略
    }
  }
  return b.toNodes();
}