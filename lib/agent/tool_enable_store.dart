// 工具颗粒化开关（2026-12-12 主人定）。
//
// 【需求】
//   加号面板加「MCP工具」选项 → 管理 AI 在当前 App 能调用哪些工具。
//   每个工具一个开关，关掉后该工具的 spec 不再发给模型（颗粒化调用）。
//
// 【存储】
//   按工具名存 SharedPreferences，默认全部启用（没记录 = 开）。
//   全局用户偏好（跨对话一致），比"每对话"更符合直觉也不丢配置。
//
// 【为什么不影响工具执行】
//   只过滤「发给模型的 tools 数组」——模型看不到就不会调。
//   已在飞行中的调用不打断（下一次请求才生效），安全。
import 'package:shared_preferences/shared_preferences.dart';

class ToolEnableStore {
  ToolEnableStore._();
  static final ToolEnableStore instance = ToolEnableStore._();

  static const _prefix = 'tool_enabled_v1_';
  static const _modulePrefix = 'tool_module_enabled_v1_';
  final Map<String, bool> _cache = {};
  final Map<String, bool> _moduleCache = {};

  /// 是否启用某工具（没记录默认 true）。
  bool isEnabled(String toolName) => _cache[toolName] ?? true;

  /// 模块级开关（没记录默认 true）。照 49 版 tool_visibility：
  /// 模块关闭 = 整块工具定义不发给模型，直接砍掉提示词长度。
  bool isModuleEnabled(String moduleId) => _moduleCache[moduleId] ?? true;

  Future<void> setModuleEnabled(String moduleId, bool enabled) async {
    _moduleCache[moduleId] = enabled;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool('$_modulePrefix$moduleId', enabled);
    } catch (_) {}
  }

  Future<void> setAllModules(bool enabled) async {
    const ids = [
      'files', 'terminal', 'remote', 'workflow', 'ide',
      'browser', 'memory', 'chat', 'mcp', 'ui',
    ];
    for (final id in ids) {
      await setModuleEnabled(id, enabled);
    }
  }

  /// 加载所有缓存（App 启动时调一次，避免每次查 prefs）。
  Future<void> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      for (final k in sp.getKeys().where((k) => k.startsWith(_prefix))) {
        _cache[k.substring(_prefix.length)] = sp.getBool(k) ?? true;
      }
      for (final k in sp.getKeys().where((k) => k.startsWith(_modulePrefix))) {
        _moduleCache[k.substring(_modulePrefix.length)] = sp.getBool(k) ?? true;
      }
    } catch (_) {}
  }

  /// 设置开关并持久化。
  Future<void> setEnabled(String toolName, bool enabled) async {
    _cache[toolName] = enabled;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool('$_prefix$toolName', enabled);
    } catch (_) {}
  }

  /// 过滤工具名列表，只保留启用的。
  List<String> enabledOnly(Iterable<String> names) =>
      names.where(isEnabled).toList(growable: false);

  /// 恢复某工具为默认（删除记录）。
  Future<void> reset(String toolName) async {
    _cache.remove(toolName);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove('$_prefix$toolName');
    } catch (_) {}
  }
}