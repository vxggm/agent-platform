# 本地补丁说明（重要，勿删）

这是 **flutter_math_fork 0.7.4** 的上游源码副本，被 vendor 进本项目并打了一个补丁。

## 为什么不能直接用 pub.dev 的版本

上游 `lib/src/render/layout/layout_builder_baseline.dart` 里用了：

```dart
class _RenderLayoutBuilderPreserveBaseline extends RenderBox
    with
        RenderObjectWithChildMixin<RenderBox>,
        RenderObjectWithLayoutCallbackMixin,          // ← 已被官方删除
        RenderConstrainedLayoutBuilder<BoxConstraints, RenderBox> {
  @override
  void performLayout() {
    runLayoutCallback();                              // ← 已被官方删除
    ...
  }
}
```

`RenderObjectWithLayoutCallbackMixin` 和 `runLayoutCallback()` 在
**Flutter 3.35+ 被彻底移除**（官方要求改用在 `performLayout` 内部调用
`RenderObject.invokeLayoutCallback`）。

于是出现了这个尴尬局面：

| Flutter 版本 | 结果 |
|---|---|
| 3.27.4 | 编译报 `Type 'RenderObjectWithLayoutCallbackMixin' not found`，六平台全挂 |
| 3.50.1 | **同样报 not found** —— 不是我们 SDK 太旧，是上游至今没跟这个 API 变更 |

> 之前一度误判成「我们 Flutter 太老」，去把版本锁成 0.7.2，
> 结果 0.7.2 内部用 `hashValues(...)`（同样在 3.27 就删了），也一样挂。
> 也就是说 pub.dev 上**没有任何一个版本**能在现代 Flutter 上编译。
>
> 而 pub.dev 评分页显示的 140/160 分，只跑「静态分析」（`Pass static analysis 30/50`），
> 不跑真实平台编译，所以从评分上看完全正常 —— 这就是当时判断失误的根因。

## 实际改动

只重写了 **一个文件**：`lib/src/render/layout/layout_builder_baseline.dart`

把自研的 `RenderObject` 子类换成 Flutter 官方 `LayoutBuilder`：

```dart
class LayoutBuilderPreserveBaseline extends LayoutBuilder {
  const LayoutBuilderPreserveBaseline({
    Key? key,
    required LayoutWidgetBuilder builder,
  }) : super(key: key, builder: builder);
}
```

**为什么这个替换是安全的**：
`LayoutBuilder` = `ConstrainedLayoutBuilder<BoxConstraints>`，
同样在布局阶段拿到约束后再构建子组件，语义一致。
调用点（`stretchy_op.dart` / `sqrt.dart` / `left_right.dart`）写的都是
`builder: (context, constraints) => ...` 并访问 `constraints.minWidth`，
而 `LayoutBuilder` 给出的正是 `BoxConstraints`，**调用方一行都不用改**。

## 已知退化（唯一一处）

原版通过 `computeDistanceToActualBaseline` 把子组件的基线**继续向上传递**；
`LayoutBuilder` 的 RenderObject 不转发基线（返回 `null`）。

影响面仅限：**行内公式**中的根号 `/`、左右定界符 `\left( \right)`、
可伸缩运算符的基线对齐，可能差 1~2 像素。**块级公式单独居中显示，完全不受影响。**

## 以后怎么办

- 不要去改 pubspec 把依赖换回 `flutter_math_fork: 0.7.x`（会直接编译失败）。
- 若上游修了这个 API 问题，可以删掉整个 `third_party/` 目录并改回 pub.dev 版本。
- 若换别的数学渲染库（如 `flutter_math` 官方后续版本），记得先跑一次真实平台编译，
  不要只看 pub.dev 评分。