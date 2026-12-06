// JS 插件（技能）引擎 —— 照一代 use_skill / ToolPkg 机制。
//
// 一代真源：
//   .参考源码 .../operit/Operit-main/docs/TOOLPKG_FORMAT_GUIDE.md
//   .参考源码 .../operit/Operit-main/app/src/main/assets/packages/*.js
//   核心 = 每个技能一个目录（manifest.json + main.js），QuickJS 引擎执行，
//   main.js 定义 run(params) 函数，宿主把 params 注入后取回 JSON 结果。
//
// 二代实现：flutter_js（Android/Windows/Linux=QuickJS，iOS/macOS=JavaScriptCore），
//   纯 FFI 无 MethodChannel 注入，符合主人「官方插件不注入」原则。
//
// 【技能目录】<appSupport>/skills/<id>/manifest.json + main.js
//   首次运行释放两个内置示例（text_tools / json_tools），之后用户可自行增删。
// 【Web 不支持】flutter_js 依赖 dart:ffi；本项目当前不构建 web（见交接文档 12-02），
//   use_skill 工具在 web 上也不注册。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_js/flutter_js.dart';
import 'package:path_provider/path_provider.dart';

/// 技能清单（manifest.json）。
class SkillManifest {
  const SkillManifest({
    required this.id,
    required this.name,
    required this.description,
    this.main = 'main.js',
    this.version = '1.0.0',
  });

  final String id;
  final String name;
  final String description;
  final String main;
  final String version;

  static SkillManifest fromJson(Map<String, dynamic> m) => SkillManifest(
        id: (m['id'] as String?) ?? (m['skill_id'] as String?) ?? '',
        name: (m['name'] as String?) ?? '未命名技能',
        description: (m['description'] as String?) ?? '',
        main: (m['main'] as String?) ?? 'main.js',
        version: (m['version'] as String?) ?? '1.0.0',
      );
}

class _LoadedSkill {
  _LoadedSkill(this.manifest, this.runtime);
  final SkillManifest manifest;
  final JavascriptRuntime runtime;
}

/// 技能管理器（单例，懒加载）。
class SkillManager {
  SkillManager._();

  static final SkillManager instance = SkillManager._();

  bool _loaded = false;
  final Map<String, _LoadedSkill> _skills = {};

  /// 技能根目录（可被测试/调用方覆盖）。
  String? _baseDirOverride;
  void useDirectory(String path) => _baseDirOverride = path;

  Future<String> _baseDir() async =>
      _baseDirOverride ??
      '${(await getApplicationSupportDirectory()).path}/skills';

  /// 首次调用释放内置示例技能，然后扫描所有技能目录。
  Future<void> loadAll() async {
    if (_loaded) return;
    _loaded = true; // 先置位，避免并发重复加载
    final base = await _baseDir();
    try {
      await _ensureBuiltins(base);
      final dir = Directory(base);
      if (!await dir.exists()) return;
      await for (final e in dir.list(followLinks: false)) {
        if (e is! Directory) continue;
        final mf = File('${e.path}/manifest.json');
        if (!await mf.exists()) continue;
        try {
          final m = jsonDecode(await mf.readAsString());
          if (m is! Map) continue;
          final manifest = SkillManifest.fromJson(Map<String, dynamic>.from(m));
          if (manifest.id.isEmpty) continue;
          final mainFile = File('${e.path}/${manifest.main}');
          if (!await mainFile.exists()) continue;
          final js = await mainFile.readAsString();
          final rt = getJavascriptRuntime();
          // 注入日志桥：JS 里 sendMessage('skill_log', msg) → Dart（可选）
          rt.onMessage('skill_log', (dynamic args) {
            // 技能日志不落盘，静默即可；异常绝不能影响技能执行
          });
          final init = rt.evaluate(js);
          if (init.isError) continue; // 脚本语法错，跳过这个技能
          _skills[manifest.id] = _LoadedSkill(manifest, rt);
        } catch (_) {
          // 单个技能损坏不影响其它技能
        }
      }
    } catch (_) {
      // 技能系统整体不可用 = 纯对话模式，不硬凑
    }
  }

  /// 可用技能清单（给模型看的 use_skill 描述里用）。
  List<SkillManifest> get manifests =>
      _skills.values.map((s) => s.manifest).toList();

  /// 执行技能。返回 JSON 字符串（成功是 run(params) 的返回值，失败是 {"error":...}）。
  Future<String> invoke(String skillId, Map<String, dynamic> params) async {
    await loadAll();
    final skill = _skills[skillId];
    if (skill == null) {
      return jsonEncode({
        'error': '技能 $skillId 不存在',
        'available': _skills.keys.toList(),
      });
    }
    try {
      // 把 params 作为全局变量注入，再调用 run(__params)
      final rt = skill.runtime;
      final inject = rt.evaluate(
        'globalThis.__params = ${jsonEncode(params)};',
      );
      if (inject.isError) {
        return jsonEncode({'error': '参数注入失败：${inject.stringResult}'});
      }
      final res = rt.evaluate(
        '(function(){'
        'if (typeof run !== "function") return JSON.stringify({error:"技能未定义 run(params) 函数"});'
        'var r = run(globalThis.__params);'
        'return (typeof r === "string") ? r : JSON.stringify(r);'
        '})()',
      );
      if (res.isError) {
        return jsonEncode({'error': '技能执行错误：${res.stringResult}'});
      }
      return res.stringResult;
    } catch (e) {
      return jsonEncode({'error': '技能执行异常：$e'});
    }
  }

  /// 释放内置示例技能（只在 manifest 不存在时写，不覆盖用户改过的）。
  Future<void> _ensureBuiltins(String base) async {
    for (final entry in _builtins.entries) {
      final d = Directory('$base/${entry.key}');
      if (!await d.exists()) await d.create(recursive: true);
      final mf = File('${d.path}/manifest.json');
      if (!await mf.exists()) {
        await mf.writeAsString(entry.value.$1, flush: true);
      }
      final mj = File('${d.path}/main.js');
      if (!await mj.exists()) {
        await mj.writeAsString(entry.value.$2, flush: true);
      }
    }
  }

  static const _builtins = <String, (String, String)>{
    'text_tools': (
      '{"id":"text_tools","name":"文本工具","version":"1.0.0",'
      '"description":"统计文本字数/行数/词数/高频词，或做大小写与去空白转换",'
      '"main":"main.js"}',
      r'''
function run(params) {
  var op = params.op || 'stats';
  var s = String(params.text || '');
  if (op === 'upper') return { text: s.toUpperCase() };
  if (op === 'lower') return { text: s.toLowerCase() };
  if (op === 'trim') return { text: s.trim() };
  var lines = s.split('\n');
  var words = s.trim().split(/\s+/).filter(function (w) { return w.length > 0; });
  var freq = {};
  words.forEach(function (w) { var k = w.toLowerCase(); freq[k] = (freq[k] || 0) + 1; });
  var top = Object.keys(freq).sort(function (a, b) { return freq[b] - freq[a]; }).slice(0, 10);
  return {
    chars: s.length,
    lines: lines.length,
    words: words.length,
    top_words: top.map(function (w) { return w + ':' + freq[w]; })
  };
}
''',
    ),
    'json_tools': (
      '{"id":"json_tools","name":"JSON 工具","version":"1.0.0",'
      '"description":"格式化 JSON、列顶层键、按 key 取值、校验 JSON 合法性",'
      '"main":"main.js"}',
      r'''
function run(params) {
  var op = params.op || 'format';
  var text = String(params.text || '');
  var obj;
  try { obj = JSON.parse(text); }
  catch (e) { return { error: 'JSON 解析失败: ' + String(e) }; }
  if (op === 'keys') return { keys: Object.keys(obj) };
  if (op === 'get') return { value: obj[params.key] === undefined ? null : obj[params.key] };
  return { json: JSON.stringify(obj, null, 2) };
}
''',
    ),
  };
}