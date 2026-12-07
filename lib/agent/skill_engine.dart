// JS 插件（技能）引擎 —— 照一代 use_skill / ToolPkg 机制。
//
// 一代真源：
//   .参考源码 .../operit/Operit-main/docs/TOOLPKG_FORMAT_GUIDE.md
//   .参考源码 .../operit/Operit-main/app/src/main/assets/packages/*.js
//   核心 = 每个技能一个目录（manifest.json + main.js），QuickJS 引擎执行，
//   main.js 定义 run(params) 函数，宿主把 params 注入后取回 JSON 结果。
//
// 二代实现：js_interpreter —— **纯 Dart 零原生** JS 引擎，全平台通用
//   （Android/iOS/桌面含 Windows arm64/Web），主人 2026-12-07 要求「JS 全平台
//   通用 + 功能不缺失」。演进：flutter_js（Kotlin JVM target 编译失败）→
//   jsf（Windows arm64 无 DLL）→ js_interpreter（纯 Dart，无原生 DLL 问题）。
//
// 【技能目录】<appSupport>/skills/<id>/manifest.json + main.js
//   首次运行释放两个内置示例（text_tools / json_tools），之后用户可自行增删。
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:js_interpreter/js_interpreter.dart';
import 'package:path_provider/path_provider.dart';

/// 一代插件宿主网络桥适配。
///
/// 【为什么需要】博查搜索这类一代市场插件用 `run(args, host)` 签名，
///   内部调 `host.http.request({url,method,headers,body})` **同步**发网络请求。
///   二代纯 Dart js_interpreter 无法在同步回调里 await 异步 HTTP。
/// 【做法】加载时机械改写源码：同步 run → async run，host.http.request →
///   await __skillHttp(...)，host.time → __skillTime(...)。Dart 侧用
///   onMessage 的 async handler 真正发 HTTP，JS 侧 await 它。
SkillAdaptation _adaptSkillSource(String js) {
  final needsHost = js.contains('host.http') ||
      js.contains('host.time') ||
      js.contains('host.env');
  if (!needsHost) return SkillAdaptation(js, false);
  var out = js;

  // 1) run 改 async（兼容 `function run` / `async function run` 两种）。
  out = out.replaceAllMapped(
    RegExp(r'(?<!async\s)\bfunction\s+run\s*\('),
    (m) => 'async function run(',
  );

  // 2) 宿主网络调用改成 await。一代插件原本同步调 host.http.*，
  //    二代桥接是异步（sendMessageAsync → Promise），必须 await。
  //    用正则加 await，跳过已经有 await 的，覆盖 request/get/post/put/delete/fetch。
  for (final m in ['request', 'get', 'post', 'put', 'delete', 'fetch']) {
    final call = 'host.http.$m(';
    // 只替换前面不是 "await " 的调用。
    out = out.replaceAllMapped(
      RegExp(r'(?<!await\s)host\.http\.' + m + r'\('),
      (_) => 'await $call',
    );
  }

  // 3) 注入通用 host 对象（任何一代插件拿到的第二个参数都是它）。
  //    http.* 返回 Promise 走 sendMessageAsync；time/env 是同步 sendMessage。
  //    js_interpreter 内置全局 sendMessage / sendMessageAsync。
  const prelude = '''
var __skillHost = {
  http: {
    request: function(req) { return sendMessageAsync('__skillHttp', req); },
    get: function(url, opts) {
      return sendMessageAsync('__skillHttp', {url: url, method: 'GET', headers: (opts && opts.headers) || {}});
    },
    post: function(url, body, opts) {
      return sendMessageAsync('__skillHttp', {url: url, method: 'POST', headers: (opts && opts.headers) || {}, body: body});
    },
    put: function(url, body, opts) {
      return sendMessageAsync('__skillHttp', {url: url, method: 'PUT', headers: (opts && opts.headers) || {}, body: body});
    },
    delete: function(url, opts) {
      return sendMessageAsync('__skillHttp', {url: url, method: 'DELETE', headers: (opts && opts.headers) || {}});
    },
    fetch: function(url, opts) { return sendMessageAsync('__skillHttp', opts ? Object.assign({url: url}, opts) : {url: url}); }
  },
  time: function() { return sendMessage('__skillTime', null); },
  env: function(key) { return sendMessage('__skillEnv', key); }
};
''';
  return SkillAdaptation(prelude + out, true);
}

class SkillAdaptation {
  const SkillAdaptation(this.source, this.usesHostBridge);
  final String source;
  final bool usesHostBridge;
}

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
  _LoadedSkill(this.manifest, this.runtime, this.usesHostBridge);
  final SkillManifest manifest;
  final JSInterpreter runtime;
  final bool usesHostBridge;
}

/// 技能管理器（单例，懒加载）。
class SkillManager {
  SkillManager._();

  static final SkillManager instance = SkillManager._();

  bool _loaded = false;
  final Map<String, _LoadedSkill> _skills = {};

  /// 【2026-12-07】安装/卸载插件后强制重扫（installFromZip 后「立即能用」）。
  /// 清掉已加载的 JS runtime，下次 loadAll 重新读磁盘。
  void reload() {
    _skills.clear();
    _loaded = false;
  }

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
          final rawJs = await mainFile.readAsString();
          final adapted = _adaptSkillSource(rawJs);
          final rt = JSInterpreter();
          // 一代宿主桥：博查这类插件用 host.http / host.time。
          if (adapted.usesHostBridge) {
            rt.onMessage('__skillHttp', (dynamic message) async {
              return _hostHttp(message);
            });
            rt.onMessage('__skillTime', (dynamic _) {
              return DateTime.now().millisecondsSinceEpoch;
            });
            rt.onMessage('__skillEnv', (dynamic key) {
              return ''; // 插件 env 读取：二代暂无等价环境变量，返回空串
            });
          }
          try {
            // js_interpreter：eval 执行脚本，定义里面的 run 函数。
            rt.eval(adapted.source);
          } catch (_) {
            continue; // 脚本语法错，跳过这个技能
          }
          _skills[manifest.id] =
              _LoadedSkill(manifest, rt, adapted.usesHostBridge);
        } catch (_) {
          // 单个技能损坏不影响其它技能
        }
      }
    } catch (_) {
      // 技能系统整体不可用 = 纯对话模式，不硬凑
    }
  }

  /// 一代插件 host.http.request 桥：真正发网络请求，返回响应文本。
  ///   JS 侧传 {url, method, headers, body}；博查要的是 JSON 字符串响应。
  Future<String> _hostHttp(dynamic message) async {
    try {
      final req = message is Map ? message : <dynamic, dynamic>{};
      final url = '${req['url'] ?? ''}';
      if (url.isEmpty) return '';
      final method = ('${req['method'] ?? 'GET'}').toUpperCase();
      final headers = <String, String>{};
      final rawHeaders = req['headers'];
      if (rawHeaders is Map) {
        rawHeaders.forEach((k, v) => headers['$k'] = '$v');
      }
      final body = req['body'];
      final uri = Uri.parse(url);
      late final http.Response resp;
      if (method == 'POST') {
        resp = await http
            .post(uri, headers: headers, body: body?.toString())
            .timeout(const Duration(seconds: 30));
      } else if (method == 'PUT') {
        resp = await http
            .put(uri, headers: headers, body: body?.toString())
            .timeout(const Duration(seconds: 30));
      } else if (method == 'DELETE') {
        resp = await http
            .delete(uri, headers: headers)
            .timeout(const Duration(seconds: 30));
      } else {
        resp = await http
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 30));
      }
      return resp.body;
    } catch (e) {
      return 'ERROR: $e';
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
      // js_interpreter：evalAsyncToDart 返回 Dart 值。
      // params 用 jsonEncode 拼成 JS 对象字面量（JSON 是合法 JS），
      // JS 端 JSON.stringify 成字符串，拿到纯字符串直接回传。
      final rt = skill.runtime;
      final paramsJs = jsonEncode(params);
      // 一代宿主桥插件：run 已被改写成 async，必须 await。
      // 普通技能：run 是同步的，直接调用。
      final expr = skill.usesHostBridge
          ? '(async function(){'
              'if (typeof run !== "function") return JSON.stringify({error:"技能未定义 run(params) 函数"});'
              'var r = await run($paramsJs, {});'
              'return (typeof r === "string") ? r : JSON.stringify(r);'
              '})()'
          : '(function(){'
              'if (typeof run !== "function") return JSON.stringify({error:"技能未定义 run(params) 函数"});'
              'var r = run($paramsJs);'
              'return (typeof r === "string") ? r : JSON.stringify(r);'
              '})()';
      final res = await rt.evalAsyncToDart(expr);
      if (res is String) return res;
      return jsonEncode(res);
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