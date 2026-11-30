// LaTeX 数学公式渲染。
//
// 【为什么要单独一个文件】
//   公式有两种形态，排版规则完全不同：
//     · 块级 $$...$$ 或 \[...\]：独占一行、居中、可横向滚动（长公式不能被截断）
//     · 行内 $...$ 或 \(...\)：必须跟着正文基线走，用 WidgetSpan 嵌进 TextSpan
//   两者共享「剥壳」逻辑（extract），但渲染外壳不同，放一起便于对照。
//
// 【为什么引 flutter_math_fork 而不是自研】
//   一个能用的 TeX 排版引擎需要：字形度量、上下标基线计算、
//   分式/根号/求和/积分/矩阵/花括号伸缩、括号匹配定界符……
//   这是几千行的专业工程量，自研必然是半成品（公式一复杂就排版崩）。
//   flutter_math_fork 是 flutter_math 的活跃维护分支，Operit 2.0 也在用，
//   属于「别人验过、社区在维护」的稳妥选择。
//
// 【没装字体也能渲染吗】
//   能。TeX 公式主要靠的是字体里的数学区段字符 + 排版盒子拼装，
//   系统自带的字体（Roboto/Noto）已覆盖希腊字母、运算符、箭头等常用符号。
//   极少数特殊符号（如 \mathcal 的花体）可能回落到方框，属已知限制。
import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';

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
          child: Math.tex(
            body,
            mathStyle: MathStyle.display,
            textStyle: TextStyle(
              fontSize: kBodyFontSize + 1,
              color: AColors.ink,
              height: 1.3,
            ),
            // 解析失败时别炸整个气泡，退回源码显示
            onErrorFallback: (err) => Text(
              tex,
              style: kMonoBase.copyWith(
                fontSize: kBodyFontSize - 1,
                color: AColors.danger,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 行内公式的 WidgetSpan 版本。
///
/// 【为什么用 WidgetSpan 而不是 TextSpan】
///   Math.tex 返回的是 Widget（内部是 RichText），没法直接塞进 TextSpan；
///   WidgetSpan 允许把任意 Widget 按基线嵌进行内，是标准做法。
///   alignment 用 middle：公式的字面中心对齐正文中线，
///   比 baseline 更稳（baseline 在分式/根号上会明显偏）。
class MdInlineMath extends StatelessWidget {
  const MdInlineMath({super.key, required this.tex, this.fontSize});

  final String tex;
  final double? fontSize;

  /// 生成可直接放进 TextSpan.children 的 WidgetSpan。
  ///
  /// 调用方拿到的就是 InlineSpan，不用关心内部是不是 Widget。
  static InlineSpan spanOf(String tex, {double? fontSize}) {
    final body = extractLatex(tex);
    if (body.isEmpty) {
      return TextSpan(text: tex, style: bodyStyle);
    }
    final size = fontSize ?? kBodyFontSize;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1.5),
        child: Math.tex(
          body,
          mathStyle: MathStyle.text,
          textStyle: TextStyle(fontSize: size, color: AColors.ink),
          onErrorFallback: (err) => Text(
            tex,
            style: kMonoBase.copyWith(fontSize: size - 1, color: AColors.danger),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = extractLatex(tex);
    return Math.tex(
      body,
      mathStyle: MathStyle.text,
      textStyle: TextStyle(
        fontSize: fontSize ?? kBodyFontSize,
        color: AColors.ink,
      ),
      onErrorFallback: (err) => Text(
        tex,
        style: kMonoBase.copyWith(
          fontSize: (fontSize ?? kBodyFontSize) - 1,
          color: AColors.danger,
        ),
      ),
    );
  }
}
