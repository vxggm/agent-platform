// Markdown 语义节点树 —— 移植自 Operit2（Flutter）的 MarkdownNodeGrouper。
//
// 【真源】
//   Operit2-2.0.0-preview.44/apps/flutter/app/lib/ui/common/markdown/
//     MarkdownNodeGrouper.dart
//
// 【为什么整体移植这套数据结构（而不是继续用我们原来的平铺块）】
//   我们原来的 markdown_body.dart 是「逐行切块 → 平铺 List<Widget>」：
//     · 块与块之间没有父子关系 → **嵌套天生做不到**
//       （引用里套代码块、列表里套列表、列表里套表格全都渲染不出来）
//     · 每个块直接产出 Widget → 无法做「只重建变化的那个节点」的增量刷新
//     · 流式时整棵树重建 → 打字机光标每帧跳
//
//   Operit2 这套是**树形语义节点**（MarkdownNodeStable 带 children），
//   Flutter 原生实现，和我们技术栈完全一致，可以 1:1 移植。
//
// 【移植时改了什么】
//   1. 配色：Operit2 用 Theme.colorScheme，我们换成 AColors（本项目主题）
//   2. XML 块（xmlBlock / MarkdownXmlChildStable）：不移植 —— 那是 Operit2
//      的 Rust 核心工具协议渲染，我们的工具调用走 ToolPart，已有独立 UI
//   3. 移除对 Rust 侧的依赖（无）
//
// 【保留原样的部分】
//   · enum MarkdownNodeType 全部 21 个类型（保持语义一致，方便对照源码）
//   · MarkdownNodeStable 的 == / hashCode（渲染层靠它做节点级缓存命中判断，
//     写错会导致流式时每个节点都判定为「变了」→ 全量重建 → 卡顿）
//   · MarkdownNodeGrouper 抽象（把连续节点合并成一行/一块的策略）
import 'dart:async';

import 'package:flutter/material.dart';

/// XML 直接子节点（Operit2 工具协议用，我们保留结构但不使用）。
///
/// 保留它的原因是 `MarkdownNodeStable` 的 == / hashCode 引用了它，
/// 删掉会破坏与真源的字段对齐，将来要接 XML 渲染时也省得改结构。
class MarkdownXmlChildStable {
  const MarkdownXmlChildStable({
    required this.index,
    required this.tagName,
    required this.attributes,
    required this.body,
    required this.isClosed,
  });

  final int index;
  final String? tagName;
  final Map<String, String>? attributes;
  final String body;
  final bool isClosed;
}

typedef MarkdownNodePredicate = bool Function(MarkdownNodeStable node);

typedef MarkdownNodeRangeMergeRender = List<Widget> Function({
  required int startIndex,
  required int endIndexInclusive,
  required String renderInstanceKeyPrefix,
  required MarkdownNodePredicate shouldRenderNode,
});

/// 一段连续源码区间，由某个合并策略拥有。
class MarkdownMergeMatch {
  const MarkdownMergeMatch({
    required this.startIndex,
    required this.endIndexInclusive,
    required this.stableKey,
  });

  final int startIndex;
  final int endIndexInclusive;
  final String stableKey;
}

/// 把多个 Markdown 节点合成一行「逻辑行」的策略（如表格多行合并）。
///
/// 【为什么需要这个抽象】
///   表格在源码里是「表头行 + 分隔行 + 数据行」多个独立节点，
///   但渲染时必须是一个整体（横向滚动 + 列宽统一）。
///   合并策略让渲染层可以先问「这里要不要合并」，再决定怎么画。
abstract class MarkdownNodeMergeRender {
  const MarkdownNodeMergeRender();

  MarkdownMergeMatch? match({
    required List<MarkdownNodeStable> nodes,
    required int startIndex,
    required int endIndexInclusive,
  });

  Widget renderMerge({
    required MarkdownMergeMatch match,
    required List<MarkdownNodeStable> nodes,
    required String rendererId,
    required Color textColor,
    required String renderInstanceKey,
  });
}

/// 不合并任何节点（每个节点独立渲染）。
class NoopMarkdownNodeMergeRender extends MarkdownNodeMergeRender {
  const NoopMarkdownNodeMergeRender();

  @override
  MarkdownMergeMatch? match({
    required List<MarkdownNodeStable> nodes,
    required int startIndex,
    required int endIndexInclusive,
  }) {
    return null;
  }

  @override
  Widget renderMerge({
    required MarkdownMergeMatch match,
    required List<MarkdownNodeStable> nodes,
    required String rendererId,
    required Color textColor,
    required String renderInstanceKey,
  }) {
    throw StateError('NoopMarkdownNodeMergeRender cannot render a match.');
  }
}

sealed class MarkdownGroupedItem {
  const MarkdownGroupedItem();
}

class MarkdownSingleItem extends MarkdownGroupedItem {
  const MarkdownSingleItem(this.index);

  final int index;
}

class MarkdownGroupItem extends MarkdownGroupedItem {
  const MarkdownGroupItem({
    required this.startIndex,
    required this.endIndexInclusive,
    required this.stableKey,
  });

  final int startIndex;
  final int endIndexInclusive;
  final String stableKey;
}

/// 节点类型（与 Operit2 真源一一对应，共 20 个业务类型）。
///
/// 【为什么不裁剪】
///   枚举是渲染层 switch 的穷尽性依据。裁掉任何一个类型，
///   将来模型输出那种语法时就会走进 default 分支显示成纯文本，
///   而不是正确的样式。保留全集，未实现的类型先走 default 兜底。
enum MarkdownNodeType {
  plainText,
  header,
  blockQuote,
  codeBlock,
  orderedList,
  unorderedList,
  horizontalRule,
  blockLatex,
  table,
  xmlBlock,
  image,
  bold,
  italic,
  inlineCode,
  link,
  strikethrough,
  underline,
  inlineLatex,
  htmlBreak,
  footnoteReference,
  footnoteDefinition,
}

/// 一个语义节点（树形，children 承载嵌套）。
///
/// 【== 和 hashCode 必须逐字段写全】
///   渲染层用 `cached.node == node` 判断「这个节点变没变」，
///   相等就直接复用上次的 Widget：
///     · 相等判太松 → 内容变了还复用旧 Widget → 界面不更新
///     · 相等判太严 → 内容没变也判定变了 → 每帧全量重建 → 流式卡顿
///   所以这里完全照抄真源，一个字段都不能漏。
class MarkdownNodeStable {
  const MarkdownNodeStable({
    required this.type,
    required this.content,
    required this.isStreaming,
    this.stableKey = '',
    this.children = const <MarkdownNodeStable>[],
    this.headerLevel,
    this.sourcePrefix = '',
    this.linkUrl,
    this.xmlTagName,
    this.xmlAttributes,
    this.xmlBody,
    this.xmlChildren = const <MarkdownXmlChildStable>[],
    this.xmlIsClosed,
  });

  final MarkdownNodeType type;

  /// 节点自身的文本（代码块是整段源码含围栏，表格是整段表格源码）。
  final String content;

  /// 该节点是否仍在流式生成中（决定要不要打字机 + 光标）。
  final bool isStreaming;

  /// 稳定标识（跨重建保持不变，用作 key）。
  final String stableKey;

  /// 子节点（嵌套的正解：引用/列表把自己内部再解析成节点树）。
  final List<MarkdownNodeStable> children;

  /// 标题级别 1~6（type == header 时有效）。
  final int? headerLevel;

  /// 列表项前缀（"- "、"1. "、缩进空格），渲染时用来算缩进和符号。
  final String sourcePrefix;

  /// 链接地址（type == link 时有效）。
  final String? linkUrl;

  final String? xmlTagName;
  final Map<String, String>? xmlAttributes;
  final String? xmlBody;
  final List<MarkdownXmlChildStable> xmlChildren;
  final bool? xmlIsClosed;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is MarkdownNodeStable &&
            other.type == type &&
            other.content == content &&
            other.isStreaming == isStreaming &&
            other.stableKey == stableKey &&
            other.headerLevel == headerLevel &&
            other.sourcePrefix == sourcePrefix &&
            other.linkUrl == linkUrl &&
            other.xmlTagName == xmlTagName &&
            _mapEquals(other.xmlAttributes, xmlAttributes) &&
            other.xmlBody == xmlBody &&
            _xmlChildListEquals(other.xmlChildren, xmlChildren) &&
            other.xmlIsClosed == xmlIsClosed &&
            _listEquals(other.children, children);
  }

  @override
  int get hashCode {
    return Object.hash(
      type,
      content,
      isStreaming,
      stableKey,
      headerLevel,
      sourcePrefix,
      linkUrl,
      xmlTagName,
      xmlAttributes == null ? null : Object.hashAll(xmlAttributes!.entries),
      xmlBody,
      Object.hashAll(
        xmlChildren.map(
          (child) => Object.hash(
            child.index,
            child.tagName,
            child.attributes == null
                ? null
                : Object.hashAll(child.attributes!.entries),
            child.body,
            child.isClosed,
          ),
        ),
      ),
      xmlIsClosed,
      Object.hashAll(children),
    );
  }
}

bool _listEquals<T>(List<T> left, List<T> right) {
  if (identical(left, right)) return true;
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

bool _mapEquals(Map<String, String>? left, Map<String, String>? right) {
  if (identical(left, right)) return true;
  if (left == null || right == null || left.length != right.length) {
    return false;
  }
  for (final entry in left.entries) {
    if (right[entry.key] != entry.value) return false;
  }
  return true;
}

bool _xmlChildListEquals(
  List<MarkdownXmlChildStable> left,
  List<MarkdownXmlChildStable> right,
) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    final a = left[index];
    final b = right[index];
    if (a.index != b.index ||
        a.tagName != b.tagName ||
        !_mapEquals(a.attributes, b.attributes) ||
        a.body != b.body ||
        a.isClosed != b.isClosed) {
      return false;
    }
  }
  return true;
}

/// 把节点列表分组成渲染项的抽象。
abstract class MarkdownNodeGrouper {
  const MarkdownNodeGrouper();

  List<MarkdownGroupedItem> group(
    List<MarkdownNodeStable> nodes,
    String rendererId,
  );

  Widget renderGroup({
    required MarkdownGroupItem group,
    required List<MarkdownNodeStable> nodes,
    required String rendererId,
    required bool isVisible,
    required bool isLastNode,
    required Color textColor,
    required MarkdownNodeRangeMergeRender mergeRender,
    required void Function(String url)? onLinkClick,
    required bool fillMaxWidth,
    required TextStyle textStyle,
  });
}

/// 每个节点独立成项（最简策略，也是我们默认用的）。
class NoopMarkdownNodeGrouper extends MarkdownNodeGrouper {
  const NoopMarkdownNodeGrouper();

  @override
  List<MarkdownGroupedItem> group(
    List<MarkdownNodeStable> nodes,
    String rendererId,
  ) {
    return <MarkdownGroupedItem>[
      for (var i = 0; i < nodes.length; i++) MarkdownSingleItem(i),
    ];
  }

  @override
  Widget renderGroup({
    required MarkdownGroupItem group,
    required List<MarkdownNodeStable> nodes,
    required String rendererId,
    required bool isVisible,
    required bool isLastNode,
    required Color textColor,
    required MarkdownNodeRangeMergeRender mergeRender,
    required void Function(String url)? onLinkClick,
    required bool fillMaxWidth,
    required TextStyle textStyle,
  }) {
    return const SizedBox.shrink();
  }
}