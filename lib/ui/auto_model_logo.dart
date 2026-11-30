// 模型 LOGO 组件。照搬一代 Kotlin `AutoModelLogo.kt` 的完整行为。
//
// 【规则】
//   1. 用模型名去 AiIconMatcher 里匹配，命中就用对应品牌图标
//   2. 命中不到 → 退化成「首字母圆角块」文字头像（对应 Kotlin TextAvatar）
//
// 【为什么分 SVG / PNG 两条路】
//   assets/icons/ 里 55 个不全是 SVG，有 7 个是 PNG
//   （juhenext、tavern、ling、bing、linkup、tavily、exa）。
//   flutter_svg 只吃 SVG，PNG 得走 Image.asset。
//
// 【⚠ 一代踩过的坑，这里必须一并防住】
//   lobehub 这批图标的根节点写的是 width="1em" height="1em"，viewBox="0 0 24 24"。
//   androidsvg 不认识 em，会把 documentWidth 解析成 0，导致什么都不画。
//   flutter_svg 解析 em 没问题，但如果 SVG 里连 viewBox 都没有、
//   只有 em 尺寸，也会算不出 intrinsic size。
//   兜底策略：用 SvgPicture 时指定宽高 + BoxFit.contain，
//   不让它去猜 intrinsic size。
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/theme_store.dart';
import 'ai_icon_matcher.dart';

/// 模型 LOGO。宽度/高度固定为 [size]，居中等比缩放。
class AutoModelLogo extends StatelessWidget {
  const AutoModelLogo({
    super.key,
    required this.name,
    this.size = 22,
    this.fallbackColor,
  });

  /// 模型 id 或显示名。
  final String name;

  /// 边长（宽=高）。
  final double size;

  /// 认不出品牌时兜底块的颜色，默认用主题强调色。
  final Color? fallbackColor;

  @override
  Widget build(BuildContext context) {
    final asset = AiIconMatcher.iconFor(name);

    if (asset == null) {
      return TextAvatar(
        name: name,
        size: size,
        color: fallbackColor ?? AColors.accent,
      );
    }

    final path = 'assets/icons/$asset';
    final color = fallbackColor ?? AColors.accent;

    if (asset.toLowerCase().endsWith('.png')) {
      // PNG：直接解码。7 个文件，体积都很小。
      return Image.asset(
        path,
        width: size,
        height: size,
        fit: BoxFit.contain,
        // 解码失败不要崩，退回首字母
        errorBuilder: (_, __, ___) =>
            TextAvatar(name: name, size: size, color: color),
      );
    }

    // SVG：asis。交给 flutter_svg 解，宽高写死避免它去猜 intrinsic size。
    return SvgPicture.asset(
      path,
      width: size,
      height: size,
      fit: BoxFit.contain,
      // 解析失败退回首字母，不要显示红色报错框
      placeholderBuilder: (_) => SizedBox(width: size, height: size),
      errorBuilder: (_, __, ___) =>
          TextAvatar(name: name, size: size, color: color),
    );
  }
}

/// 兜底头像：模型名首字母 + 圆角色块。
///
/// 与一代 Kotlin `TextAvatar` 同一语义：
/// 认不出品牌时至少给个稳定、可区分的视觉标识，而不是显示一长串模型 id。
///
/// 尺寸参数与 Kotlin 对齐：
///   圆角 = size * 0.3
///   底色 = color.copy(alpha = 0.18)
///   字号 = size * 0.55
///   字重 = SemiBold
class TextAvatar extends StatelessWidget {
  const TextAvatar({
    super.key,
    required this.name,
    this.size = 22,
    this.color,
  });

  final String name;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? AColors.accent;
    final trimmed = name.trim();
    final letter = trimmed.isEmpty ? '?' : trimmed[0].toUpperCase();

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: TextStyle(
          fontSize: size * 0.55,
          fontWeight: FontWeight.w600,
          color: c,
        ),
      ),
    );
  }
}