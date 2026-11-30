# 本地补丁说明（重要，勿删）

这是 **flutter_math_fork 0.7.2 的上游源码副本**，被 vendor 进本项目并打了补丁。

## 为什么不用 pub.dev 的版本

CI 的 Flutter 版本是 **3.27.4**。在这个版本下：

| 版本 | 结果 |
|---|---|
| 0.7.4 / 0.7.3 | 依赖 Flutter 内部 API `RenderObjectWithLayoutCallbackMixin`，该 mixin 在 3.27 已删除 → 编译报 `Type 'RenderObjectWithLayoutCallbackMixin' not found`，六个平台全挂 |
| 0.7.2 | 内部用 `hashValues(...)`，该函数在 3.27 已删除 → 编译报 `The method 'hashValues' isn't defined for the class 'FontOptions'`，六个平台全挂 |

也就是说 pub.dev 上**没有任何一个版本**能在 Flutter 3.27.4 上编译通过。

## 实际改动

只改了一个文件：`lib/src/ast/options.dart`

```diff
-      hashValues(fontFamily.hashCode, fontWeight.hashCode, fontShape.hashCode);
+      Object.hash(fontFamily.hashCode, fontWeight.hashCode, fontShape.hashCode);
```

共两处（`FontOptions.hashCode` 与 `PartialFontOptions.hashCode`）。
`Object.hash` 是 `hashValues` 的官方替代品，参数个数和语义一致，行为等价。

## 已删除的目录

为了控制仓库体积，删掉了 `test/`、`example/`、`doc/`（共 378,734 B）。
它们只在不跑单测、不做示例构建时才不需要——本项目不消费这些内容。

## 以后怎么办

升级 Flutter 后如果这个包又报同类错误（内部 API 被删/改名），
**继续在本目录里打补丁**，不要把 pubspec 改回 `flutter_math_fork: 0.7.x`。
