// 主题控制器：对应 Android 侧 ThemeStore（object 单例 + mutableStateOf）。
//
// 差异说明（有意为之）：
//   · Android 用 Compose 的 mutableStateOf 做重组触发；Flutter 用 ChangeNotifier
//     + provider，语义等价：改值 → notifyListeners → 订阅者 rebuild。
//   · 持久化键名保持原样（theme_prefs / accent / dark / follow_system / legacy_ui），
//     将来做 Android↔iOS 配置迁移时可以直读原 SharedPreferences 结构。
//   · legacyUi 是「旧款 UI」开关，对话页顶部栏按它切换两种形态，
//     对应 RikkaChatTopBar 里 legacyUi 分支。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'palette.dart';

class ThemeStore extends ChangeNotifier {
  // 键名与原 Android 侧一致。注意：Flutter 的 shared_preferences 用的是
  // **默认存储文件**，无法像 Android 那样指定 "theme_prefs" 这个文件名；
  // 键名保持同名，将来做跨端迁移时逐键搬运即可。
  static const _keyAccent = 'accent';
  static const _keyDark = 'dark';
  static const _keyFollow = 'follow_system';
  static const _keyLegacyUi = 'legacy_ui';

  SharedPreferences? _sp;

  APalette _palette = APalette.build(AccentTheme.indigo, false);
  AccentTheme _accent = AccentTheme.indigo;
  bool _dark = false;
  bool _follow = false;
  bool _legacyUi = false;

  APalette get palette => _palette;
  AccentTheme get accent => _accent;
  bool get isDark => _dark;
  bool get isFollowSystem => _follow;
  bool get legacyUi => _legacyUi;

  /// 进程启动时从持久化恢复。对应 Kotlin ThemeStore.load(context)。
  Future<void> load() async {
    _sp = await SharedPreferences.getInstance();
    final p = _sp!;
    _legacyUi = p.getBool(_keyLegacyUi) ?? false;
    final id = p.getString(_keyAccent) ?? AccentTheme.indigo.id;
    _accent = AccentTheme.values.firstWhere(
      (e) => e.id == id,
      orElse: () => AccentTheme.indigo,
    );
    _follow = p.getBool(_keyFollow) ?? false;
    // 跟随系统且系统支持时以系统为准；Flutter 侧所有平台都支持，
    // 不像 Android 要判 API 29（那是 Compose 侧的历史约束，这里不需要）。
    _dark = _follow
        ? _platformBrightnessIsDark()
        : (p.getBool(_keyDark) ?? false);
    _palette = APalette.build(_accent, _dark);
    notifyListeners();
  }

  /// 由 MaterialApp.builder 在平台明暗变化时回灌。
  /// 对应 Kotlin ThemeStore.applySystemDark(context)。
  void applySystemDark(Brightness brightness) {
    if (!_follow) return;
    final night = brightness == Brightness.dark;
    if (night == _dark) return; // 没变就跳过，避免无谓重建
    _dark = night;
    _palette = APalette.build(_accent, night);
    notifyListeners();
  }

  void selectAccent(AccentTheme theme) {
    _accent = theme;
    _sp?.setString(_keyAccent, theme.id);
    _palette = APalette.build(theme, _dark);
    notifyListeners();
  }

  void setDark(bool dark) {
    _dark = dark;
    _sp?.setBool(_keyDark, dark);
    _palette = APalette.build(_accent, dark);
    notifyListeners();
  }

  void setFollowSystem(bool follow) {
    _follow = follow;
    _sp?.setBool(_keyFollow, follow);
    if (follow) applySystemDark(_platformBrightnessIsDark() ? Brightness.dark : Brightness.light);
    notifyListeners();
  }

  void setLegacyUi(bool enabled) {
    _legacyUi = enabled;
    _sp?.setBool(_keyLegacyUi, enabled);
    notifyListeners();
  }

  bool _platformBrightnessIsDark() {
    final b = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    return b == Brightness.dark;
  }
}

/// 全局快捷访问。对应 Kotlin 侧 `object AColors { val Accent get() = p.accent }`。
///
/// 注意：Kotlin 的 AColors 是静态 getter，谁读都能拿到当前值；
/// Flutter 没有那种全局可变单例惯例，所以保留一个被 ThemeStore 同步更新的
/// 全局引用，只为让 UI 代码保持 `AColors.accent` 这种同一写法（对话页平移时
/// 一行都不用改）。
class AColors {
  static APalette _p = APalette.build(AccentTheme.indigo, false);

  static void sync(APalette p) => _p = p;

  static APalette get p => _p;

  static Color get accent => _p.accent;
  static Color get accentDeep => _p.accentDeep;
  static Color get accentSoft => _p.accentSoft;
  static Color get accentGhost => _p.accentGhost;

  static Color get ink => _p.ink;
  static Color get inkSoft => _p.inkSoft;
  static Color get muted => _p.muted;
  static Color get faint => _p.faint;

  static Color get paper => _p.paper;
  static Color get surface => _p.surface;
  static Color get surfaceAlt => _p.surfaceAlt;
  static Color get line => _p.line;
  static Color get lineSoft => _p.lineSoft;

  static Color get success => _p.success;
  static Color get successSoft => _p.successSoft;
  static Color get warning => _p.warning;
  static Color get warningSoft => _p.warningSoft;
  static Color get danger => _p.danger;
  static Color get dangerSoft => _p.dangerSoft;

  static Color get violet => _p.violet;
  static Color get teal => _p.teal;
  static Color get pink => _p.pink;
  static Color get amber => _p.amber;

  static Color get codeBg => _p.codeBg;
  static Color get codeFg => _p.codeFg;
  static Color get codeMuted => _p.codeMuted;
  static Color get inlineCodeBg => _p.inlineCodeBg;
  static Color get inlineCodeFg => _p.inlineCodeFg;
}

/// 对话页专用别名，对应 Kotlin 侧 ChatAccent / ChatMuted 等。
/// 平移 Compose 代码时这些名字出现频率最高，保留可减少改动。
Color get ChatAccent => AColors.accent;
Color get ChatMuted => AColors.muted;
Color get ChatInk => AColors.ink;
Color get ChatPaper => AColors.paper;
Color get ChatSurface => AColors.surface;
Color get ChatSurfaceAlt => AColors.surfaceAlt;
Color get ChatLine => AColors.line;
Color get ChatFaint => AColors.faint;
Color get ChatReasoning => AColors.violet;
Color get ChatDanger => AColors.danger;
Color get ChatDangerSoft => AColors.dangerSoft;
Color get ChatSuccess => AColors.success;