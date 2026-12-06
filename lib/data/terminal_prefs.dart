// 终端显示偏好 —— 字号 / 字体，存 SharedPreferences 跨重启保留。
//
// 【主人 2026-12-06 需求】
//   · 设置里那个「终端字号」一直没用 → 这里让它真正生效
//   · 终端字体可自定义（mono 家族任选）
//
// 【为什么单独一个文件】
//   纯界面观感，与 ConfigStore（连接凭据）分开，
//   「重置接口配置」不会误清终端偏好。
import 'package:shared_preferences/shared_preferences.dart';

/// 终端显示偏好。
class TerminalPrefs {
  const TerminalPrefs._();

  static const String _keyFontSize = 'terminal_font_size_v1';
  static const String _keyFontFamily = 'terminal_font_family_v1';

  /// 默认字号（主人反馈 16 偏大）。
  static const int defaultFontSize = 13;

  /// 可选字号范围。
  static const int minFontSize = 9;
  static const int maxFontSize = 28;

  /// 内置可选等宽字体（Android 上实际可用的）。
  /// 系统自带：monospace（Droid Sans Mono / Roboto Mono）。
  /// 用户装了第三方字体时 family 名要精确匹配，这里给常用预设。
  static const List<(String, String)> fontPresets = <(String, String)>[
    ('系统默认', 'monospace'),
    ('Roboto Mono', 'Roboto Mono'),
    ('Droid Sans Mono', 'Droid Sans Mono'),
    ('Cutive Mono', 'Cutive Mono'),
    ('JetBrains Mono（需已安装）', 'JetBrains Mono'),
    ('Fira Code（需已安装）', 'Fira Code'),
  ];

  /// 读字号（无记录返回默认 13）。
  static Future<int> loadFontSize() async {
    final sp = await SharedPreferences.getInstance();
    final v = sp.getInt(_keyFontSize) ?? defaultFontSize;
    return v.clamp(minFontSize, maxFontSize);
  }

  /// 存字号。
  static Future<void> saveFontSize(int value) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setInt(_keyFontSize, value.clamp(minFontSize, maxFontSize));
  }

  /// 读字体 family（无记录返回 monospace）。
  static Future<String> loadFontFamily() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getString(_keyFontFamily) ?? 'monospace';
  }

  /// 存字体 family。
  static Future<void> saveFontFamily(String family) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_keyFontFamily, family);
  }
}