// 终端显示偏好 —— 字号 / 字体，存 SharedPreferences 跨重启保留。
//
// 【主人 2026-12-06 需求】
//   · 设置里那个「终端字号」一直没用 → 这里让它真正生效
//   · 终端字体可自定义（mono 家族任选）
//
// 【为什么单独一个文件】
//   纯界面观感，与 ConfigStore（连接凭据）分开，
//   「重置接口配置」不会误清终端偏好。
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 终端显示偏好。
class TerminalPrefs {
  const TerminalPrefs._();

  static const String _keyFontSize = 'terminal_font_size_v1';
  static const String _keyFontFamily = 'terminal_font_family_v1';

  /// 导入字体落盘目录名（App files 下，卸载即清）。
  static const String importedFontDirName = 'terminal_fonts';

  /// 默认字号（主人反馈 16 偏大）。
  static const int defaultFontSize = 13;

  /// 可选字号范围。
  static const int minFontSize = 9;
  static const int maxFontSize = 28;

  /// 【2026-12-06 主人定案：三选项】
  ///   1) 终端默认 —— xterm 内置等宽（不设 fontFamily）
  ///   2) 系统默认 —— Android 系统字体（sans-serif）
  ///   3) 自行导入 —— 用户选 ttf/otf 文件，动态加载
  /// （之前列的 JetBrains Mono 等预设 Android 系统根本没有，全是摆设。）
  static const String fontDefault = '__terminal_default__';
  static const String fontSystem = 'sans-serif';
  static const String fontImportedPrefix = 'imported:';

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

  /// 读字体标识（无记录返回终端默认）。
  static Future<String> loadFontFamily() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getString(_keyFontFamily) ?? fontDefault;
  }

  /// 存字体标识。
  static Future<void> saveFontFamily(String family) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_keyFontFamily, family);
  }

  /// 导入的字体文件是否已存在（family 形如 `imported:<文件名>`）。
  static Future<bool> isImportedFontReady(String family) async {
    if (!family.startsWith(fontImportedPrefix)) return false;
    final name = family.substring(fontImportedPrefix.length);
    final f = await importedFontFile(name);
    return f != null && f.existsSync();
  }

  /// 导入字体文件落盘位置；目录不存在时返回 null（调用方先导入）。
  static Future<File?> importedFontFile(String fileName) async {
    try {
      final dir = await getApplicationSupportDirectory();
      final d = Directory('${dir.path}/$importedFontDirName');
      if (!d.existsSync()) return null;
      final f = File('${d.path}/$fileName');
      return f.existsSync() ? f : null;
    } catch (_) {
      return null;
    }
  }

  /// 把用户选的字体文件复制进 App 私有目录，返回落盘文件。
  static Future<File> importFont(String sourcePath, String fileName) async {
    final dir = await getApplicationSupportDirectory();
    final d = Directory('${dir.path}/$importedFontDirName');
    if (!d.existsSync()) d.createSync(recursive: true);
    final dest = File('${d.path}/$fileName');
    await File(sourcePath).copy(dest.path);
    return dest;
  }
}