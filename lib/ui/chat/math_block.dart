// LaTeX 数学公式渲染（基于 katex + katex_dart）。
//
// 【为什么要单独一个文件】
//   公式有两种形态，排版规则完全不同：
//     · 块级 $$...$$ 或 \[...\]：独占一行、居中、可横向滚动（长公式不能被截断）
//     · 行内 $...$ 或 \(...\)：必须跟着正文基线走，用 WidgetSpan 嵌进 TextSpan
//   两者共享「剥壳」逻辑（extractLatex），但渲染外壳不同，放一起便于对照。
//
// 【为什么用 katex + katex_dart（选型血泪史，不要再走回去）】
//   · flutter_math_fork → 三年没更新，内部用了
//     `RenderObjectWithLayoutCallbackMixin`，该 mixin 在 Flutter 3.35+
//     被官方彻底删除。3.27 编不过、3.50 也编不过，**任何版本都不行**。
//     （pub.dev 上它显示 140 分只是因为没跑真实平台编译，只有静态分析。）
//   · flutter_tex 5.3.0 → Math2SVG 看着像纯 Dart，实际内部是
//     **隐藏 WebView + MathJax**，且平台声明不含 Android。
//   · ratex / ratex_dart → Rust 引擎 + cargokit + FFI，要编 Rust 产物，
//     对 CI 是不必要的风险。
//   · katex + katex_dart（最终选择）→ 纯 Dart 的 KaTeX 移植，
//     解析产出后端无关的 box tree，Flutter 用 CustomPaint 直接画。
//     零 WebView、零 FFI、零平台原生代码，六平台通吃，自带 KaTeX 字体。
//
// 【两个 API 分工】
//   Math(tex, displayMode: true)  → 块级：占满一行、居中、外边距、横向可滚
//   mathSpan(tex)                 → 行内：返回 InlineSpan，
//                                   内部是 WidgetSpan(alignment: baseline)，
//                                   公式基线与正文基线自动对齐
import 'package:flutter/material.dart';
import 'package:katex/katex.dart' as kx;

import '../../theme/theme_store.dart';
import 'markdown.dart';

/// 从一段文本里剥掉公式外壳，返回纯 LaTeX。
///
/// 支持 4 种定界符，按「长壳优先」顺序判断，
/// 否则 `$$x$$` 会被 `$` 分支先吃掉半个变成 `$x$`。
String extractLatex(String raw) {
  var s = raw.trim();
  if (s.length < 2) return s;

  bool wrap(String open, String close) {
    if (s.length > open.length + close.length &&
        s.startsWith(open) &&
        s.endsWith(close)) {
      s = s.substring(open.length, s.length - close.length).trim();
      return true;
    }
    return false;
  }

  // 顺序敏感：$$ 必须早于 $
  if (wrap(r'$$', r'$$')) return s;
  if (wrap(r'\[', r'\]')) return s;
  if (wrap(r'\(', r'\)')) return s;
  if (wrap(r'$', r'$')) return s;
  return s;
}

/// 粗略判断一段文本是否像 LaTeX，用于避免把「价格 $5 和 $10」当公式渲染。
///
/// 【判据】至少命中一条：
///   · 含反斜杠命令（\frac \sum 等）
///   · 含 ^ 或 _ （上下标）
///   · 含 = < > 且两侧都是字母数字（式子）
///   · 纯数学符号和数字组成（如 2x+3）
bool looksLikeLatex(String s) {
  final t = s.trim();
  if (t.isEmpty) return false;
  if (t.contains('\\')) return true;
  if (t.contains('^') || t.contains('_')) return true;
  if (RegExp(r'[A-Za-z0-9\)\]]\s*[=<>]\s*[A-Za-z0-9\(\[]').hasMatch(t)) {
    return true;
  }
  // 只有数字/运算符/括号/希腊字母时也算
  if (RegExp(r'^[0-9A-Za-z\+\-\*/\(\)\[\]\.,\sπθαβγδλμσωΔΩ]+$').hasMatch(t) &&
      RegExp(r'[0-9]').hasMatch(t) &&
      RegExp(r'[\+\-\*/=]').hasMatch(t)) {
    return true;
  }
  return false;
}

/// 块级公式：独占一行、居中、长公式横向滚动。
class MdMathBlock extends StatelessWidget {
  const MdMathBlock({
    super.key,
    required this.tex,
    this.padding = const EdgeInsets.symmetric(vertical: 6),
  });

  final String tex;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final body = extractLatex(tex);
    if (body.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: padding,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: AColors.surfaceAlt.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AColors.lineSoft, width: 1),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          // 块级公式居中：横向滚动区内容不足一屏时也能居中
          child: Center(
            child: kx.Math(
              body,
              displayMode: true,
              fontSize: kBodyFontSize + 2,
              color: AColors.ink,
              // 解析失败时别炸整个气泡，退回源码显示
              onError: (_, __) => _fallback(tex),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fallback(String raw) => Text(
        raw,
        style: kMonoBase.copyWith(
          fontSize: kBodyFontSize - 1,
          color: AColors.danger,
        ),
      );
}

/// 行内公式的 WidgetSpan 版本。
///
/// 【为什么用 WidgetSpan 而不是 TextSpan】
///   katex 的 Math 是 Widget，没法直接塞进 TextSpan；
///   WidgetSpan 允许把任意 Widget 按基线嵌进行内，是标准做法。
///   katex 的 mathSpan() 内部已经用
///   WidgetSpan(alignment: PlaceholderAlignment.baseline,
///              baseline: TextBaseline.alphabetic)
///   并上报了自己的字母基线，所以分式/根号也不会跑偏
///   —— 之前用 middle 对齐的土办法在分式上会明显偏，现在不需要了。
class MdInlineMath extends StatelessWidget {
  const MdInlineMath({super.key, required this.tex, this.fontSize});

  final String tex;
  final double? fontSize;

  /// 生成可直接放进 TextSpan.children 的 InlineSpan。
  ///
  /// 调用方拿到的就是 InlineSpan，不用关心内部是不是 Widget。
  static InlineSpan spanOf(String tex, {double? fontSize}) {
    final body = extractLatex(tex);
    if (body.isEmpty) {
      return TextSpan(text: tex, style: bodyStyle);
    }
    // fontSize 与正文一致，公式才会跟着正文字号缩放
    final size = fontSize ?? kBodyFontSize;
    return kx.mathSpan(
      body,
      fontSize: size,
      color: AColors.ink,
      onError: (err) => TextSpan(
        text: tex,
        style: kMonoBase.copyWith(fontSize: size - 1, color: AColors.danger),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = extractLatex(tex);
    return kx.Math(
      body,
      fontSize: fontSize ?? kBodyFontSize,
      color: AColors.ink,
      onError: (_, __) => Text(
        tex,
        style: kMonoBase.copyWith(
          fontSize: (fontSize ?? kBodyFontSize) - 1,
          color: AColors.danger,
        ),
      ),
    );
  }
}