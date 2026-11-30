import 'package:flutter/widgets.dart';

/// 在布局阶段构建子组件的包装器（保留基线的版本）。
///
/// ---------------------------------------------------------------
/// 【本文件是本地补丁，不是上游原版】
///
/// 上游 flutter_math_fork 0.7.4 的实现是：
///     class _RenderLayoutBuilderPreserveBaseline extends RenderBox
///         with
///             RenderObjectWithChildMixin<RenderBox>,
///             RenderObjectWithLayoutCallbackMixin,        // ← 关键
///             RenderConstrainedLayoutBuilder<BoxConstraints, RenderBox> {
///       @override
///       void performLayout() {
///         runLayoutCallback();                        // ← 关键
///         ...
///       }
///     }
///
/// `RenderObjectWithLayoutCallbackMixin` 与 `runLayoutCallback()`
/// 在 Flutter 3.35+ 已被**彻底移除**（官方要求改用
/// `RenderObject.invokeLayoutCallback`，且只允许在 performLayout 内部调用）。
///
/// 于是出现一个很尴尬的事实：
///   · Flutter 3.27.4 → 报 `Type 'RenderObjectWithLayoutCallbackMixin' not found`
///   · Flutter 3.50.1 → **同样报 not found**
///     （不是我们版本太旧，是上游至今没跟上这个 API 变更）
///   · pub.dev 的 140/160 分只跑「静态分析」，不跑真实平台编译，
///     所以这个错在评分页上完全看不出来 —— 这是之前判断失误的根因。
///
/// 【本补丁的做法】
///   改用官方 `LayoutBuilder`（= `ConstrainedLayoutBuilder<BoxConstraints>`）。
///   它同样在布局阶段拿到约束后再构建子组件，语义一致，
///   而且 `builder: (context, constraints)` 里拿到的 `constraints`
///   就是 `BoxConstraints`，调用点（stretchy_op.dart / sqrt.dart /
///   left_right.dart）访问 `constraints.minWidth` 完全兼容，无需改调用方。
///
/// 【唯一的已知退化】
///   原版用 RenderBox.computeDistanceToActualBaseline 把子组件的基线
///   **继续向上传递**；`LayoutBuilder` 的 RenderObject 不转发基线
///   （返回 null）。影响面：根号 / 左右定界符 / 可伸缩运算符在**行内公式**
///   里与相邻文字的基线对齐，可能差 1~2 像素；块级公式单独居中，
///   不受影响。这是为了能编译运行必须付的代价。
///
///   若以后上游修了这个问题，可以直接删掉 third_party，回到 pub.dev 版本。
/// ---------------------------------------------------------------
class LayoutBuilderPreserveBaseline extends LayoutBuilder {
  const LayoutBuilderPreserveBaseline({
    Key? key,
    required LayoutWidgetBuilder builder,
  }) : super(key: key, builder: builder);
}