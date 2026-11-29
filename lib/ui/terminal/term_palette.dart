// 终端调色板 + 属性位。逐字照搬 Android 侧 terminal/AnsiScreen.kt 的
// object TermPalette 段。
//
// 【16 色基板】（xterm 深色，护眼）
//  0 black          #272C36   8  bright black    #4B5364
//  1 red            #E06C75   9  bright red      #FF7A85
//  2 green          #98C379   10 bright green    #B4E08A
//  3 yellow         #E5C07B   11 bright yellow   #FFD68A
//  4 blue           #61AFEF   12 bright blue     #82C7FF
//  5 magenta        #C678DD   13 bright magenta  #E3A6F5
//  6 cyan           #56B6C2   14 bright cyan     #70D5E0
//  7 white          #D7DAE0   15 bright white    #FFFFFF
//
// 【256 色算法】（xterm 标准）
//   16..231  → 6×6×6 立方：v(x) = x==0 ? 0 : x*40+55
//   232..255 → 灰阶：v = (i-232)*10+8
//
// 【真彩色】SGR 38/48;2;R;G;B 直接取 RGB。
import 'dart:ui' show Color;

class TermPalette {
  const TermPalette._();

  // -------- 基本色 --------
  static const Color defaultFg = Color(0xFFE6EAF2);
  static const Color defaultBg = Color(0xFF0B0E13);
  static const Color cursor = Color(0xFF8B9CFF);
  static const Color cursorDim = Color(0x558B9CFF);
  static const Color selection = Color(0x553D5AF5);

  /// xterm 16 色基板。
  static const List<Color> ansi = <Color>[
    Color(0xFF272C36), // 0 black
    Color(0xFFE06C75), // 1 red
    Color(0xFF98C379), // 2 green
    Color(0xFFE5C07B), // 3 yellow
    Color(0xFF61AFEF), // 4 blue
    Color(0xFFC678DD), // 5 magenta
    Color(0xFF56B6C2), // 6 cyan
    Color(0xFFD7DAE0), // 7 white
    Color(0xFF4B5364), // 8 bright black
    Color(0xFFFF7A85), // 9 bright red
    Color(0xFFB4E08A), // 10 bright green
    Color(0xFFFFD68A), // 11 bright yellow
    Color(0xFF82C7FF), // 12 bright blue
    Color(0xFFE3A6F5), // 13 bright magenta
    Color(0xFF70D5E0), // 14 bright cyan
    Color(0xFFFFFFFF), // 15 bright white
  ];

  /// 256 色索引 → Color。算法与 Kotlin 侧完全一致。
  static Color indexed(int i) {
    if (i < 0) return defaultFg;
    if (i < 16) return ansi[i];
    if (i >= 16 && i <= 231) {
      final n = i - 16;
      int v(int x) => x == 0 ? 0 : x * 40 + 55;
      return Color.fromARGB(0xFF, v(n ~/ 36), v((n % 36) ~/ 6), v(n % 6));
    }
    if (i >= 232 && i <= 255) {
      final v = (i - 232) * 10 + 8;
      return Color.fromARGB(0xFF, v, v, v);
    }
    return defaultFg;
  }

  /// 真彩色。
  static Color rgb(int r, int g, int b) =>
      Color.fromARGB(0xFF, r.clamp(0, 255), g.clamp(0, 255), b.clamp(0, 255));
}

/// 单元格属性位。对应 Kotlin 侧 AnsiScreen 的属性常量。
class TermAttr {
  const TermAttr._();

  static const int bold = 1 << 0;
  static const int dim = 1 << 1;
  static const int italic = 1 << 2;
  static const int underline = 1 << 3;
  static const int blink = 1 << 4;
  static const int reverse = 1 << 5;
  static const int hidden = 1 << 6;
  static const int strike = 1 << 7;
}

/// 一个终端单元格。对应 Kotlin 侧的 Cell（字符 + 前景 + 背景 + 属性）。
class TermCell {
  const TermCell({
    this.char = ' ',
    this.fg,
    this.bg,
    this.attr = 0,
  });

  /// 该格显示的字符。宽字符（CJK）占两格，第二格 char 为空串并标记 wideTail。
  final String char;

  /// 前景色；null = 用 defaultFg（或 reverse 后的 bg）。
  final Color? fg;

  /// 背景色；null = 透明（露出终端底色）。
  final Color? bg;

  /// 属性位（TermAttr 组合）。
  final int attr;

  bool get isBold => (attr & TermAttr.bold) != 0;
  bool get isItalic => (attr & TermAttr.italic) != 0;
  bool get isUnderline => (attr & TermAttr.underline) != 0;
  bool get isStrike => (attr & TermAttr.strike) != 0;
  bool get isReverse => (attr & TermAttr.reverse) != 0;

  /// 应用 reverse 后的实际前景色。
  Color effectiveFg(Color termBg) {
    if (isReverse) return bg ?? termBg;
    return fg ?? TermPalette.defaultFg;
  }

  /// 应用 reverse 后的实际背景色。
  Color? effectiveBg() {
    if (isReverse) return fg ?? TermPalette.defaultFg;
    return bg;
  }

  TermCell copyWith({
    String? char,
    Color? fg,
    Color? bg,
    int? attr,
  }) {
    return TermCell(
      char: char ?? this.char,
      fg: fg ?? this.fg,
      bg: bg ?? this.bg,
      attr: attr ?? this.attr,
    );
  }
}

/// 宽字符判定（CJK / 全角）。照搬 Kotlin 侧 isWide 的区间表。
///
/// ⚠ 这份表必须和 Kotlin 一模一样，否则同一段输出在两端换行位置会不同。
bool isWideChar(int c) {
  return (c >= 0x1100 && c <= 0x115F) ||
      (c >= 0x2E80 && c <= 0x303E) ||
      (c >= 0x3041 && c <= 0x33FF) ||
      (c >= 0x3400 && c <= 0x4DBF) ||
      (c >= 0x4E00 && c <= 0x9FFF) ||
      (c >= 0xA000 && c <= 0xA4CF) ||
      (c >= 0xAC00 && c <= 0xD7A3) ||
      (c >= 0xF900 && c <= 0xFAFF) ||
      (c >= 0xFE30 && c <= 0xFE4F) ||
      (c >= 0xFF00 && c <= 0xFF60) ||
      (c >= 0xFFE0 && c <= 0xFFE6);
}