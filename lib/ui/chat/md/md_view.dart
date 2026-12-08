// Markdown 渲染容器 —— 把「解析」和「渲染」接起来。
//
// 【真源】
//   Operit2-2.0.0-preview.44/.../common/markdown/StreamMarkdownRenderer.dart（1081 行）
//
// 【最重要的设计决定：解析器不动】
//   按主人的要求「解析不超，渲染 UI 超」：
//     · 解析：仍然用我们自己的解析器（md_parser.dart）
//     · 渲染：整套换成 Operit2 的节点树渲染
//   所以本文件只做三件事：
//       ① 调解析器拿到 List<MarkdownNodeStable>
//       ② 带上稳定 key 逐个渲染（防 State 重建丢展开态）
//       ③ 节点级缓存（内容没变就复用上次 Widget，流式不卡）
//
// 【为什么要有节点级缓存（这是 Operit2 性能的核心）】
//   流式时每 200ms 重建一次。如果不缓存，50 个节点的长回答要重建 50 个 Widget。
//   Operit2 的做法：记住上次每个节点的 (node, widget)，
//   下次用 `cached.node == node` 比对，相等直接返回旧 Widget 实例
//   —— Flutter 看到同一个 Widget 实例会直接跳过整棵子树的 diff。
//   我们照抄这个机制。
//
// 【和 Operit2 的差异（都是有意为之）】
//   1. 没有 contentStream / splitMarkdownContent：
//      Rust 侧的流式事件流我们不用，直接给完整文本 + isStreaming 标志
//   2. 没有 xmlNodeStreams：
//      工具协议渲染不在这次范围内
//   3. typing reveal（2026-12-07 已补齐）：
//      流式末节点走 MarkdownTextReveal 自绘 RenderObject 逐字揭示
//      （见 md_text_reveal.dart + md_node_view.dart 的 wrapReveal）
//   4. 加了 markdownStreamRenderInterval 节流：
//      上游 chunk 可能每 16ms 一次，这里合并成 200ms 一批
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../theme/theme_store.dart';
import 'md_metrics.dart';
import 'md_node.dart';
import 'md_node_view.dart';
import 'md_parser.dart';
import 'md_rust_ffi.dart';

/// Markdown 渲染容器（对话页正文用这个）。
class MdView extends StatefulWidget {
  const MdView({
    super.key,
    required this.data,
    this.streaming = false,
    this.selectable = false,
    this.textColor,
    this.onLinkClick,
    this.padding = EdgeInsets.zero,
  });

  /// Markdown 源码。
  final String data;

  /// 是否仍在流式生成。
  ///
  /// 【影响两件事】
  ///   ① 最后一个节点挂流式光标
  ///   ② 解析时容忍「未闭合的语法」（未闭合的 ``` 围栏、残缺的 ** 等）
  final bool streaming;

  /// 是否允许选择复制。
  ///
  /// 【为什么默认 false】
  ///   SelectionArea 会给每个文字加选择手柄，
  ///   流式时文本每 200ms 变化，手柄位置会乱跳。
  ///   只在「已完成后查看」场景打开。
  final bool selectable;

  /// 文字颜色（默认 AColors.ink）。
  final Color? textColor;

  final void Function(String url)? onLinkClick;
  final EdgeInsets padding;

  @override
  State<MdView> createState() => _MdViewState();
}

class _MdViewState extends State<MdView> {
  /// 当前渲染的节点列表。
  List<MarkdownNodeStable> _nodes = const [];

  /// 节点级 Widget 缓存：key = 节点索引 + stableKey，value = (节点快照, Widget)。
  ///
  /// 【为什么 key 要带索引】
  ///   同一段文字在消息里可能出现多次（比如两个相同的 "好的"），
  ///   只按内容做键会串。索引保证位置唯一。
  final Map<String, _CachedNode> _cache = <String, _CachedNode>{};

  /// 节流定时器。
  Timer? _renderTimer;

  /// 待渲染的最新文本（合并高频 chunk）。
  String? _pendingData;
  bool _pendingStreaming = false;

  /// 上次解析用的原文（内容没变就不重解析）。
  String _lastParsedSource = '';
  bool _lastParsedStreaming = false;

  @override
  void initState() {
    super.initState();
    _rebuild(widget.data, widget.streaming, immediate: true);
  }

  @override
  void didUpdateWidget(covariant MdView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data ||
        oldWidget.streaming != widget.streaming) {
      if (widget.streaming) {
        // 流式中：节流（合并高频 chunk）
        _pendingData = widget.data;
        _pendingStreaming = widget.streaming;
        _renderTimer ??= Timer(markdownStreamRenderInterval, () {
          _renderTimer = null;
          final data = _pendingData;
          if (data == null || !mounted) return;
          _rebuild(data, _pendingStreaming, immediate: false);
        });
      } else {
        // 流式结束：立刻刷新，不留 200ms 尾巴
        _renderTimer?.cancel();
        _renderTimer = null;
        _pendingData = null;
        _rebuild(widget.data, widget.streaming, immediate: true);
      }
    }
  }

  @override
  void dispose() {
    _renderTimer?.cancel();
    super.dispose();
  }

  /// 重新解析并渲染。
  void _rebuild(String source, bool streaming, {required bool immediate}) {
    // 内容与流式状态都没变 → 什么都不用做（避免无谓的重建）
    if (!immediate &&
        source == _lastParsedSource &&
        streaming == _lastParsedStreaming) {
      return;
    }
    _lastParsedSource = source;
    _lastParsedStreaming = streaming;

    // 【2026-12-08】Android 有 libmarkdown_parser.so 走 Rust（二代真实解析链），
    // 其余平台/so 缺失 fallback 到 Dart 解析器。Rust 内部再异常也返回 null → fallback。
    final nodes = parseMarkdownNodesRust(source, isStreaming: streaming) ??
        parseMarkdownNodes(source, isStreaming: streaming);
    if (!mounted) return;
    setState(() => _nodes = nodes);
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.textColor ?? AColors.ink;
    if (_nodes.isEmpty) return const SizedBox.shrink();

    final lastIndex = _nodes.length - 1;
    final children = <Widget>[];
    for (var i = 0; i < _nodes.length; i++) {
      children.add(_buildNode(i, lastIndex, color));
    }

    // 清理这帧没出现的缓存项（防止长对话缓存无限增长）
    _pruneCache(lastIndex);

    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );

    final padded = widget.padding == EdgeInsets.zero
        ? column
        : Padding(padding: widget.padding, child: column);

    if (!widget.selectable) return padded;
    return SelectionArea(child: padded);
  }

  /// 构建单个节点（带缓存命中）。
  Widget _buildNode(int index, int lastIndex, Color color) {
    final node = _nodes[index];
    final cacheKey = _cacheKey(index, node);
    final isLast = index == lastIndex;

    final cached = _cache[cacheKey];
    // 命中条件：节点内容完全相同、颜色相同、是否末节点相同
    if (cached != null &&
        cached.node == node &&
        cached.color == color &&
        cached.isLast == isLast) {
      return cached.widget;
    }

    // 【局部变量不能叫 widget】
    //   会遮蔽 State.widget（MdView 实例），
    //   而 Dart 不允许在初始化表达式里引用自身 → 直接编译错。
    final nodeWidget = MdNodeView(
      // 【稳定 key】用节点内容 + 索引做身份，
      //   流式时前面的节点不变 → key 不变 → State 不重建。
      key: ValueKey<String>(cacheKey),
      node: node,
      textColor: color,
      isLastNode: isLast,
      onLinkClick: widget.onLinkClick,
    );

    _cache[cacheKey] = _CachedNode(
      node: node,
      color: color,
      isLast: isLast,
      widget: nodeWidget,
    );
    return nodeWidget;
  }

  String _cacheKey(int index, MarkdownNodeStable node) {
    // stableKey 为空时退化为「索引 + 类型 + 内容哈希」
    final id = node.stableKey.isNotEmpty
        ? node.stableKey
        : '${node.type.index}-${node.content.hashCode}';
    return '$index:$id';
  }

  /// 只保留这一帧还存在的缓存项。
  void _pruneCache(int lastIndex) {
    final live = <String>{
      for (var i = 0; i <= lastIndex; i++) _cacheKey(i, _nodes[i]),
    };
    _cache.removeWhere((key, _) => !live.contains(key));
  }
}

class _CachedNode {
  const _CachedNode({
    required this.node,
    required this.color,
    required this.isLast,
    required this.widget,
  });

  final MarkdownNodeStable node;
  final Color color;
  final bool isLast;
  final Widget widget;
}