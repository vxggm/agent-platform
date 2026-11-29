// 主题数据层：7 套主色 × 明暗两套 26 色全表。
//
// 数值**逐字**照搬 Android 侧 ui/ThemeStore.kt（AccentTheme / APalette / build），
// 一个色值都没改。改这里之前先回头对 ThemeStore.kt，否则两端口径会分叉。
import 'dart:ui' show Color;

/// 可选主色调。main / deep 与 Kotlin 侧 AccentTheme 完全一致。
enum AccentTheme {
  indigo('indigo', '靛蓝', 0xFF5267E8, 0xFF3D50D6),
  emerald('emerald', '翡翠', 0xFF10A37F, 0xFF0B7D60),
  violet('violet', '紫罗兰', 0xFF7C5CF0, 0xFF6244D8),
  rose('rose', '玫瑰', 0xFFE8508C, 0xFFC63A72),
  amber('amber', '琥珀', 0xFFE8853D, 0xFFC96A28),
  sky('sky', '天空', 0xFF2F9BE8, 0xFF1E7BC4),
  graphite('graphite', '石墨', 0xFF5A6473, 0xFF434B58);

  const AccentTheme(this.id, this.label, this.main, this.deep);

  final String id;
  final String label;
  final int main;
  final int deep;
}

/// 一套完整色板。字段名与 Kotlin APalette 一一对应（首字母小写）。
class APalette {
  const APalette({
    required this.accent,
    required this.accentDeep,
    required this.accentSoft,
    required this.accentGhost,
    required this.ink,
    required this.inkSoft,
    required this.muted,
    required this.faint,
    required this.paper,
    required this.surface,
    required this.surfaceAlt,
    required this.line,
    required this.lineSoft,
    required this.success,
    required this.successSoft,
    required this.warning,
    required this.warningSoft,
    required this.danger,
    required this.dangerSoft,
    required this.violet,
    required this.teal,
    required this.pink,
    required this.amber,
    required this.codeBg,
    required this.codeFg,
    required this.codeMuted,
    required this.inlineCodeBg,
    required this.inlineCodeFg,
    required this.isDark,
  });

  final Color accent;
  final Color accentDeep;
  final Color accentSoft;
  final Color accentGhost;
  final Color ink;
  final Color inkSoft;
  final Color muted;
  final Color faint;
  final Color paper;
  final Color surface;
  final Color surfaceAlt;
  final Color line;
  final Color lineSoft;
  final Color success;
  final Color successSoft;
  final Color warning;
  final Color warningSoft;
  final Color danger;
  final Color dangerSoft;
  final Color violet;
  final Color teal;
  final Color pink;
  final Color amber;
  final Color codeBg;
  final Color codeFg;
  final Color codeMuted;
  final Color inlineCodeBg;
  final Color inlineCodeFg;
  final bool isDark;

  /// 照搬 Kotlin 侧 build(theme, dark)。
  /// 注意 Compose 的 lerp(Color.White, main, 0.10f) 等于 Flutter 的
  /// Color.lerp(white, main, 0.10)，两者都是线性插值，结果一致。
  factory APalette.build(AccentTheme theme, bool dark) {
    final main = Color(theme.main);
    final deep = Color(theme.deep);
    const white = Color(0xFFFFFFFF);

    if (!dark) {
      return APalette(
        accent: main,
        accentDeep: deep,
        accentSoft: Color.lerp(white, main, 0.10)!,
        accentGhost: Color.lerp(white, main, 0.05)!,
        ink: const Color(0xFF10131A),
        inkSoft: const Color(0xFF3A4050),
        muted: const Color(0xFF7D8492),
        faint: const Color(0xFFA8AEBB),
        paper: const Color(0xFFF6F7FA),
        surface: const Color(0xFFFFFFFF),
        surfaceAlt: const Color(0xFFFAFBFC),
        line: const Color(0xFFE7E9EE),
        lineSoft: const Color(0xFFF0F2F6),
        success: const Color(0xFF19A974),
        successSoft: const Color(0xFFE8F7F0),
        warning: const Color(0xFFE8A33D),
        warningSoft: const Color(0xFFFDF4E5),
        danger: const Color(0xFFE5484D),
        dangerSoft: const Color(0xFFFDECEC),
        violet: const Color(0xFF7C5CF0),
        teal: const Color(0xFF12A5A0),
        pink: const Color(0xFFE8508C),
        amber: const Color(0xFFEB9A2E),
        codeBg: const Color(0xFF20232B),
        codeFg: const Color(0xFFE6EAF2),
        codeMuted: const Color(0xFF9BA3B4),
        inlineCodeBg: const Color(0xFFEDEFF5),
        inlineCodeFg: const Color(0xFFB03A6B),
        isDark: false,
      );
    }

    return APalette(
      accent: main,
      accentDeep: Color.lerp(main, white, 0.35)!,
      accentSoft: Color.lerp(const Color(0xFF171A21), main, 0.24)!,
      accentGhost: Color.lerp(const Color(0xFF171A21), main, 0.12)!,
      ink: const Color(0xFFE8EBF2),
      inkSoft: const Color(0xFFC2C8D6),
      muted: const Color(0xFF8B93A6),
      faint: const Color(0xFF666E80),
      paper: const Color(0xFF0F1116),
      surface: const Color(0xFF171A21),
      surfaceAlt: const Color(0xFF1D2129),
      line: const Color(0xFF2A2F3A),
      lineSoft: const Color(0xFF22262F),
      success: const Color(0xFF2FBF8F),
      successSoft: const Color(0xFF16342A),
      warning: const Color(0xFFE8A33D),
      warningSoft: const Color(0xFF3A2E18),
      danger: const Color(0xFFE5615F),
      dangerSoft: const Color(0xFF3A1E20),
      violet: const Color(0xFF9B7CF6),
      teal: const Color(0xFF2BB8B1),
      pink: const Color(0xFFEE6FA5),
      amber: const Color(0xFFF0A64A),
      codeBg: const Color(0xFF0B0D12),
      codeFg: const Color(0xFFE6EAF2),
      codeMuted: const Color(0xFF8B93A6),
      inlineCodeBg: const Color(0xFF262A34),
      inlineCodeFg: const Color(0xFFF08BB4),
      isDark: true,
    );
  }
}
