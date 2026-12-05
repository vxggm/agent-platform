// 消息行高度测量 —— 移植自 Operit2 ChatMessageExtent。
//
// 【真源】
//   Operit2-2.0.0-preview.44/apps/flutter/app/lib/ui/features/chat/
//     components/ChatMessageExtent.dart（302 行）
//
// 【这个文件解决什么问题（这是长对话滚动的核心痛点）】
//   ListView 默认按「已挂载的行」估算总高度。而我们的消息行高度会**异步变化**：
//     · Markdown 解析完成前高度是 0，完成后突然变成 800px
//     · 图片加载完成前 0，完成后 240px
//     · 代码高亮完成前是纯文本，完成后行高微调
//   后果：用户往上翻历史时，上面某行突然变高 → **整个可视区域被顶飞**
//   —— 这就是「翻历史一卡一跳」的根因。
//
//   Operit2 的做法：给每一行建一个「持久的高度记录」（独立于渲染树存活），
//   内容在准备中时**用上次记录的高度占位**，准备好后再更新。
//   这样滚动总长度在异步期间保持稳定，用户看到的位置就不跳。
//
// 【移植改动】
//   · 去掉对 MarkdownLayoutNotification 的依赖
//     （那是 Operit2 Markdown 渲染器专有的通知，
//       我们 md_view.dart 已有 200ms 节流机制，不需要这层通知）
//   · observeChatMessageExtent 简化为直接包 ChatMessageExtentBox
//   · 其余逻辑（estimateHeight / recordHeight / 双向分页估算）1:1 保留
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 一行消息的高度记录（独立于渲染树存活）。
///
/// 【为什么继承 ChangeNotifier】
///   当「准备中状态」变化时，需要通知包裹它的 RenderBox 重新布局。
///   否则预留高度生效了但布局没重算，看起来还是没生效。
class ChatMessageExtent extends ChangeNotifier {
  ChatMessageExtent();

  double? _width;
  double _height = 0;
  bool _hasMeasuredHeight = false;
  double _trailingSpacing = 0;
  final Set<Object> _pendingContent = <Object>{};

  /// 是否有后代内容仍在准备首次布局。
  bool get hasPendingContent => _pendingContent.isNotEmpty;

  /// 估算高度（用于还没渲染过的行，滚动总长的预估值）。
  ///
  /// 【宽度变化为什么要重置】
  ///   横竖屏切换后行高完全变了，旧的测量值没有任何参考价值。
  double estimateHeight(double width, double initialEstimate) {
    if (_width != width || !_hasMeasuredHeight) {
      _width = width;
      _height = initialEstimate;
      _hasMeasuredHeight = false;
    }
    return _height;
  }

  /// 只返回「已真实测量过」的高度，没测过返回 0。
  ///
  /// 【和 estimateHeight 的区别】
  ///   estimateHeight 会返回估算值（用于撑起滚动条长度）；
  ///   reservedHeight 只返回实测值（用于「准备中」时的精确占位）。
  ///   准备中的行必须用实测值占位，用估算值会算错位置。
  double reservedHeight(double width) =>
      _width == width && _hasMeasuredHeight ? _height : 0;

  /// 记录一次真实布局的高度。
  void recordHeight(double width, double height) {
    final retainsMeasurement = _width == width && _hasMeasuredHeight;
    // 准备中时取「新测得值」和「旧占位值」的较大者，
    // 防止准备过程中的中间态把高度压小（压小会让滚动条抖动）
    _height = hasPendingContent
        ? math.max(height, reservedHeight(width))
        : height;
    _width = width;
    _hasMeasuredHeight = !hasPendingContent || retainsMeasurement;
  }

  /// 更新行尾间距（最后一行没有，中间行 8px）。
  void updateTrailingSpacing(double spacing) {
    if (_width != null) {
      _height += spacing - _trailingSpacing;
    }
    _trailingSpacing = spacing;
  }

  /// 标记某个异步来源进入/退出「准备中」。
  void updatePendingContent(Object source, {required bool isPending}) {
    final wasPending = hasPendingContent;
    if (isPending) {
      _pendingContent.add(source);
    } else {
      _pendingContent.remove(source);
    }
    if (wasPending != hasPendingContent) {
      notifyListeners();
    }
  }
}

/// 测量一行并缓存高度，准备中时用旧高度占位。
class ChatMessageExtentBox extends SingleChildRenderObjectWidget {
  const ChatMessageExtentBox({
    super.key,
    required this.extent,
    required super.child,
  });

  final ChatMessageExtent extent;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderChatMessageExtentBox(extent);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderChatMessageExtentBox renderObject,
  ) {
    renderObject.extent = extent;
  }
}

class RenderChatMessageExtentBox extends RenderProxyBox {
  RenderChatMessageExtentBox(this._extent);

  ChatMessageExtent _extent;

  /// 让滚动可以「按消息整体」移动语义焦点，而不是逐段移动。
  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.isSemanticBoundary = true;
  }

  set extent(ChatMessageExtent value) {
    if (identical(value, _extent)) return;
    if (attached) {
      _extent.removeListener(markNeedsLayout);
    }
    _extent = value;
    if (attached) {
      _extent.addListener(markNeedsLayout);
    }
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _extent.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _extent.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final contentSize = child!.getDryLayout(constraints);
    return _sizeWithReservation(constraints, contentSize);
  }

  @override
  void performLayout() {
    child!.layout(constraints, parentUsesSize: true);
    size = _sizeWithReservation(constraints, child!.size);
    _extent.recordHeight(constraints.maxWidth, size.height);
  }

  Size _sizeWithReservation(BoxConstraints constraints, Size contentSize) {
    final reservedHeight = _extent.hasPendingContent
        ? _extent.reservedHeight(constraints.maxWidth)
        : 0.0;
    return constraints.constrain(
      Size(contentSize.width, math.max(contentSize.height, reservedHeight)),
    );
  }
}

/// 按持久化的行高测量值计算滚动总长度。
///
/// 【为什么不用默认 SliverList】
///   默认只按「已挂载行」外推，长对话上下翻时滚动条长度会跳。
///   这里用每行的持久记录算，滚动条长度稳定。
class ChatMessageSliverList extends SliverList {
  ChatMessageSliverList({
    super.key,
    required this.extents,
    required IndexedWidgetBuilder itemBuilder,
    required this.preserveViewport,
    this.onScrollExtentChanged,
  }) : super(
          delegate: SliverChildBuilderDelegate(
            itemBuilder,
            childCount: extents.length,
          ),
        );

  final List<ChatMessageExtent> extents;

  /// 是否保持当前可视行位置（用户手动滚动时为 true）。
  final ValueGetter<bool> preserveViewport;

  final ValueChanged<double>? onScrollExtentChanged;

  /// 用实测值 + 估算值相加得到总高度。
  @override
  double estimateMaxScrollOffset(
    SliverConstraints? constraints,
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) {
    final initialEstimate =
        (trailingScrollOffset - leadingScrollOffset) /
            (lastIndex - firstIndex + 1);
    var total = trailingScrollOffset;
    for (var index = lastIndex + 1; index < extents.length; index++) {
      total += extents[index].estimateHeight(
        constraints!.crossAxisExtent,
        initialEstimate,
      );
    }
    return total;
  }

  @override
  RenderSliverList createRenderObject(BuildContext context) =>
      RenderChatMessageSliverList(
        childManager: context as SliverMultiBoxAdaptorElement,
        preserveViewport: preserveViewport,
        onScrollExtentChanged: onScrollExtentChanged,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderChatMessageSliverList renderObject,
  ) {
    renderObject.preserveViewport = preserveViewport;
    renderObject.onScrollExtentChanged = onScrollExtentChanged;
  }
}

/// 在用户拖动时修正布局偏移，保证可视行不跳动。
class RenderChatMessageSliverList extends RenderSliverList {
  RenderChatMessageSliverList({
    required super.childManager,
    required this.preserveViewport,
    this.onScrollExtentChanged,
  });

  ValueGetter<bool> preserveViewport;
  ValueChanged<double>? onScrollExtentChanged;

  /// 【核心逻辑】先记住当前可视锚点行的位置，布局后算偏差并修正。
  ///
  ///   不这么做的话：上方某行高度变化 → 当前阅读的内容被顶走，
  ///   表现为「翻历史时突然跳一段」。
  @override
  void performLayout() {
    RenderBox? anchor;
    double? oldAnchorOffset;
    if (preserveViewport() && constraints.remainingPaintExtent > 0) {
      final viewportStart = constraints.scrollOffset;
      final viewportEnd = viewportStart + constraints.remainingPaintExtent;
      var candidate = firstChild;
      while (candidate != null) {
        final offset = childScrollOffset(candidate);
        if (candidate.hasSize && offset != null) {
          // 完全在视口内，或者横跨整个视口，都算锚点
          final startsInViewport =
              offset >= viewportStart && offset < viewportEnd;
          final coversViewport = offset <= viewportStart &&
              offset + paintExtentOf(candidate) >= viewportEnd;
          if (startsInViewport || coversViewport) {
            anchor = candidate;
            oldAnchorOffset = offset;
            break;
          }
        }
        candidate = childAfter(candidate);
      }
    }
    super.performLayout();
    if (geometry!.scrollOffsetCorrection == null) {
      onScrollExtentChanged?.call(geometry!.scrollExtent);
    }
    if (anchor == null ||
        anchor.parent != this ||
        geometry!.scrollOffsetCorrection != null) {
      return;
    }
    final correction = math.max(
      childScrollOffset(anchor)! - oldAnchorOffset!,
      -constraints.scrollOffset,
    );
    if (correction.abs() > precisionErrorTolerance) {
      geometry = SliverGeometry(scrollOffsetCorrection: correction);
    }
  }
}

/// 把一行消息包进高度观测（保持行高记录）。
///
/// 【和真源的差异】
///   Operit2 还套了一层 NotificationListener<MarkdownLayoutNotification>
///   来感知 Markdown 渲染准备状态。我们不需要 ——
///   md_view.dart 用固定 200ms 节流，行高变化频率可控，
///   直接测量即可。
Widget observeChatMessageExtent({
  required Key key,
  required ChatMessageExtent extent,
  required Widget child,
}) {
  return ChatMessageExtentBox(key: key, extent: extent, child: child);
}