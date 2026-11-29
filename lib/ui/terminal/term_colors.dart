// 终端配色。逐字照搬 Android 侧 res/values/colors.xml 的 term_* 段。
//
// ⚠ 关键特性：**这套色板是深色固定的，不随亮/暗主题反转**。
//   原注释写得很明确：「终端专用色板（深色，固定不随亮/暗主题反转）」。
//   所以这里全部是 const Color，不读 AColors，也不看 ThemeStore.isDark。
//   改这里之前先对 colors.xml，否则两端观感会分叉。
import 'dart:ui' show Color;

class TermColors {
  const TermColors._();

  /// 终端正文区底色。
  static const Color bg = Color(0xFF0B0E13);

  /// 终端外框（顶栏 / 键条背景）。
  static const Color chrome = Color(0xFF12161E);

  /// 外框的次级色（分隔条、次工具栏）。
  static const Color chromeAlt = Color(0xFF0E1219);

  /// 终端正文。
  static const Color fg = Color(0xFFE6EAF2);

  /// 次级文字（提示、状态行）。
  static const Color muted = Color(0xFF8B94A6);

  /// 最弱提示（占位、空态）。
  static const Color hint = Color(0xFF4E5666);

  /// 成功 / 在线。
  static const Color ok = Color(0xFF7ED6A0);

  /// 失败 / 中断。
  static const Color danger = Color(0xFFFF8C8C);

  /// 快捷键底色。
  static const Color key = Color(0xFF1C2230);

  /// CTRL / ALT 激活态。
  static const Color keyActive = Color(0xFF2F5BF0);

  /// 快捷键文字。
  static const Color keyText = Color(0xFFC9D2E0);
}

/// 终端字号。对应 TermuxHostView：
///   DEFAULT_TEXT_SIZE = 12，MIN = 8，MAX = 30。
class TermTextSize {
  const TermTextSize._();

  static const int defaultSize = 12;
  static const int min = 8;
  static const int max = 30;

  /// 缩放时按浮点累计（Kotlin 侧的 exactTextSize 就是这个用途，
  /// 避免每帧 toInt() 把小幅度变化反复抹平）。
  static double clampExact(double v) => v.clamp(min.toDouble(), max.toDouble());
  static int clamp(int v) => v.clamp(min, max);
}

/// 终端布局常量。
class TermMetrics {
  const TermMetrics._();

  /// 快捷键条单行高度（Kotlin: ExtraKeysView.HEIGHT_DP = 37.5f）。
  static const double extraKeyHeight = 37.5;

  /// 快捷键条两行总高。
  static const double extraKeysTotalHeight = extraKeyHeight * 2;
}