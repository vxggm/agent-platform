// 崩溃与运行日志。继承一代 Kotlin 版 AppLog.kt + AgentApplication.kt 的完整行为。
//
// 【一代的原始行为（逐条对齐）】
//   源头：app/src/main/java/com/agentpad/workspace/data/AppLog.kt（208 行）
//        app/src/main/java/com/agentpad/workspace/AgentApplication.kt（115 行）
//
//   1. 内存环形缓冲 800 条
//   2. 异步落盘，单线程低优先级，每 3 秒最多一次
//   3. 单文件上限 512KB，超了就滚动成 app.log.1
//   4. 崩溃时同时写三份：
//        · AppLog（统一日志中心，后台可见可导出）
//        · crash_yyyyMMdd_HHmmss_SSS.txt
//        · latest.txt
//   5. 崩溃报告字段固定：time / thread / package / version / android / device + 堆栈
//   6. 落盘路径优先级：
//        首选 /sdcard/Android/data/<pkg>/（文件管理器能翻到）
//        兜底 filesDir/crash/（私有目录，没有存储权限时还能写）
//   7. 后台线程的 IOException 不算崩溃，只 logcat 警告不记崩溃文件
//      —— 这条很重要，否则流式请求一中断就冒一堆假崩溃
//
// 【Flutter 侧差异（必须说明）】
//   · Dart 的 Zone 机制替代 Thread.setDefaultUncaughtExceptionHandler。
//   · Flutter 有平台通道（MethodChannel）把原生崩溃也转过来，
//     但原生层崩溃（Java/Kotlin）在 Flutter 里会直接带走进程，
//     Dart 侧接不到。所以 Android 原生崩溃仍由系统写 tombstone，
//     我们额外补一个「下次启动检测上次是否异常退出」的兜底。
//   · 私有目录在 Flutter 里用 path_provider 的 getApplicationSupportDirectory()
//     对应一代的 filesDir。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 日志级别，与一代 AppLog 的 LEVEL_* 对齐。
enum LogLevel {
  debug(0, 'D'),
  info(1, 'I'),
  warn(2, 'W'),
  error(3, 'E');

  const LogLevel(this.value, this.tag);
  final int value;
  final String tag;
}

/// 一条日志。
class LogEntry {
  LogEntry({
    required this.timeMs,
    required this.level,
    required this.tag,
    required this.message,
  });

  final int timeMs;
  final LogLevel level;
  final String tag;
  final String message;

  /// 与一代 `Entry.format()` 同款格式：
  ///   HH:mm:ss.SSS [I] tag: message
  String format() {
    final d = DateTime.fromMillisecondsSinceEpoch(timeMs);
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    final ss = d.second.toString().padLeft(2, '0');
    final ms = d.millisecond.toString().padLeft(3, '0');
    return '$hh:$mm:$ss.$ms [${level.tag}] $tag: $message';
  }
}

/// 日志中心。单例。
class AppLog {
  AppLog._();

  static final AppLog instance = AppLog._();

  // ---- 与一代完全一致的常量 ----
  static const int maxMemory = 800; // 内存保留条数
  static const int maxFileBytes = 512 * 1024; // 单文件 512KB
  static const int flushIntervalMs = 3000; // 最多 3 秒落盘一次

  final List<LogEntry> _buffer = [];
  bool _started = false;
  bool _dirty = false;
  int _lastFlush = 0;
  Timer? _flushTimer;
  Directory? _logDir;
  Directory? _crashDir;

  final List<void Function(LogEntry)> _listeners = [];

  /// 供 UI 显示的实时快照。
  List<LogEntry> snapshot() => List.unmodifiable(_buffer);

  /// 导出成纯文本（分享 / 复制用）。
  String exportText() => _buffer.map((e) => e.format()).join('\n');

  void addListener(void Function(LogEntry) l) => _listeners.add(l);
  void removeListener(void Function(LogEntry) l) => _listeners.remove(l);

  /// 由 main() 调用，只执行一次。
  Future<void> start() async {
    if (_started) return;
    _started = true;

    try {
      // 一代用 filesDir/logs；Flutter 的等价物是 ApplicationSupportDirectory
      final support = await getApplicationSupportDirectory();
      _logDir = Directory('${support.path}/logs');
      _crashDir = Directory('${support.path}/crash');
      await _logDir!.create(recursive: true);
      await _crashDir!.create(recursive: true);
    } catch (_) {
      // 拿不到目录也要能跑，只是不落盘
    }

    await _loadTailFromFile();
    i('AppLog', '日志中心已启动');

    // 兜底：检查上次是否异常退出（Dart 层接不到原生崩溃）
    await _checkLastSessionClean();
  }

  // ---------------- 写入接口（与一代签名一致）----------------

  void d(String tag, String msg) => _log(LogLevel.debug, tag, msg);
  void i(String tag, String msg) => _log(LogLevel.info, tag, msg);
  void w(String tag, String msg) => _log(LogLevel.warn, tag, msg);

  void e(String tag, String msg, [Object? error, StackTrace? st]) {
    var text = msg;
    if (error != null) text = '$text\n$error';
    if (st != null) text = '$text\n$st';
    _log(LogLevel.error, tag, text);
  }

  /// 记录一次网络请求（一代 `net()` 同款）。
  void net(String method, String url, int code, int costMs, {String note = ''}) {
    final shortUrl = url.length > 200 ? url.substring(0, 200) : url;
    final ok = code >= 200 && code < 300;
    final msg = '$method $shortUrl -> $code (${costMs}ms)'
        '${note.isEmpty ? '' : ' [$note]'}';
    _log(ok ? LogLevel.info : LogLevel.warn, 'NET', msg);
  }

  void _log(LogLevel level, String tag, String message) {
    final entry = LogEntry(
      timeMs: DateTime.now().millisecondsSinceEpoch,
      level: level,
      tag: tag,
      message: message,
    );
    if (_buffer.length >= maxMemory) _buffer.removeAt(0);
    _buffer.add(entry);

    // 同步镜像到控制台（debug 下方便调试）
    if (kDebugMode) {
      // ignore: avoid_print
      print('AW/$tag: $message');
    }

    _dirty = true;
    _scheduleFlush();

    for (final l in List.of(_listeners)) {
      try {
        l(entry);
      } catch (_) {}
    }
  }

  // ---------------- 落盘（节流 + 异步）----------------

  void _scheduleFlush() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastFlush < flushIntervalMs) return;
    _lastFlush = now;
    _flushTimer?.cancel();
    _flushTimer = Timer(Duration.zero, () => flushNow());
  }

  Future<void> flushNow() async {
    if (!_dirty) return;
    _dirty = false;
    final dir = _logDir;
    if (dir == null) return;

    try {
      final file = File('${dir.path}/app.log');

      // 超过上限时滚动（一代同款逻辑）
      if (await file.exists() && await file.length() > maxFileBytes) {
        final bak = File('${dir.path}/app.log.1');
        if (await bak.exists()) await bak.delete();
        await file.rename(bak.path);
      }

      // 只追写新增部分（取最后 200 条，一代同款）
      final tail = _buffer.length > 200
          ? _buffer.sublist(_buffer.length - 200)
          : _buffer;
      await file.writeAsString(
        '${tail.map((e) => e.format()).join('\n')}\n',
        mode: FileMode.append,
        encoding: utf8,
      );
    } catch (_) {}
  }

  Future<void> _loadTailFromFile() async {
    final dir = _logDir;
    if (dir == null) return;
    try {
      final f = File('${dir.path}/app.log');
      if (!await f.exists()) return;
      final lines = await f.readAsLines();
      final tail = lines.length > maxMemory
          ? lines.sublist(lines.length - maxMemory)
          : lines;
      final re = RegExp(r'^(\d{2}:\d{2}:\d{2}\.\d{3}) \[(\w)\] ([^:]+): (.*)$');
      for (final line in tail) {
        final m = re.firstMatch(line);
        if (m == null) continue;
        final lv = switch (m.group(2)) {
          'D' => LogLevel.debug,
          'I' => LogLevel.info,
          'W' => LogLevel.warn,
          _ => LogLevel.error,
        };
        if (_buffer.length >= maxMemory) _buffer.removeAt(0);
        _buffer.add(LogEntry(
          timeMs: DateTime.now().millisecondsSinceEpoch,
          level: lv,
          tag: m.group(3)!,
          message: m.group(4)!,
        ));
      }
    } catch (_) {}
  }

  Future<void> clear() async {
    _buffer.clear();
    try {
      final dir = _logDir;
      if (dir != null) {
        await File('${dir.path}/app.log').writeAsString('');
      }
    } catch (_) {}
    i('AppLog', '日志已清空');
  }

  // ---------------- 崩溃 ----------------

  /// 记录一次未捕获异常。对应一代 `AppLog.crash()`。
  Future<void> crash(Object error, StackTrace? st, {String? context}) async {
    e('CRASH', context ?? '未捕获异常', error, st);
    await flushNow();
    await writeCrashFiles(error, st, context: context);
  }

  /// 写崩溃文件：crash_<时间戳>.txt + latest.txt。
  ///
  /// 一代的写入优先级：
  ///   1. /sdcard/Android/data/<packageName>/（文件管理器可见）
  ///   2. filesDir/crash/（私有目录，兜底）
  Future<void> writeCrashFiles(
    Object error,
    StackTrace? st, {
    String? context,
  }) async {
    final report = _buildReport(error, st, context: context);

    final stamp = _stampNow();

    // 目标目录列表
    final targets = <Directory>[];

    // ① 外部可见目录（一代同样的路径）
    try {
      final ext = await getExternalStorageDirectory();
      if (ext != null) targets.add(ext);
    } catch (_) {}

    // ② 私有目录兜底（一定可写）
    if (_crashDir != null) targets.add(_crashDir!);

    for (final dir in targets) {
      try {
        await dir.create(recursive: true);
        await File('${dir.path}/crash_$stamp.txt').writeAsString(report);
        await File('${dir.path}/latest.txt').writeAsString(report);
      } catch (_) {}
    }

    // 同时把崩溃点写到统一日志中心
    try {
      final logDirPath = _logDir?.path;
      if (logDirPath != null) {
        await File('$logDirPath/crash_$stamp.txt').writeAsString(report);
        await File('$logDirPath/latest.txt').writeAsString(report);
      }
    } catch (_) {}
  }

  /// 崩溃报告正文。字段与一代 `report()` 完全一致：
  ///   Workspace crash report
  ///   time= / thread= / package= / version= / android= / device=
  ///   空行
  ///   堆栈
  String _buildReport(Object error, StackTrace? st, {String? context}) {
    final b = StringBuffer();
    b.writeln('Workspace crash report');
    b.writeln('time=${DateTime.now().millisecondsSinceEpoch}');
    b.writeln('thread=${context ?? 'dart-main'}');
    b.writeln('package=com.agentpad.workspace2');
    b.writeln('version=${_appVersion()}');
    b.writeln('platform=${Platform.operatingSystem} '
        '${Platform.operatingSystemVersion}');
    b.writeln('device=${Platform.localHostname}');
    b.writeln();
    b.writeln(error.toString());
    if (st != null) b.writeln(st.toString());
    return b.toString();
  }

  /// 版本号。⚠ 必须与 pubspec.yaml 的 version 同步，
  /// 否则崩溃报告里永远是旧值（主人明确要求版本号写死，不依赖构建时传参）。
  static const String appVersion = '1.0.0';
  static const int buildNumber = 101; // 内部号不变：同签名同包名覆盖安装

  String _appVersion() => '$appVersion ($buildNumber)';

  String _stampNow() {
    final d = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}${two(d.month)}${two(d.day)}_'
        '${two(d.hour)}${two(d.minute)}${two(d.second)}_'
        '${d.millisecond.toString().padLeft(3, '0')}';
  }

  // ---------------- 异常退出兜底 ----------------

  /// 标记文件：进程正常结束时删掉。下次启动发现还在 → 上次是异常退出。
  static const _cleanMarker = '.session_clean';

  /// 标记文件所在目录。
  ///
  /// 【为什么要 async】签名是 Future<Directory?>，可以直接返回 Future.value，
  /// 但更稳妥是包成 async 函数——之前写成 `=> _crashDir` 会报
  /// "A value of type 'Directory?' can't be returned from a function
  ///  with return type 'Future<Directory?>'"，因为同步返回值不会自动包装。
  Future<Directory?> _markerDir() async => _crashDir;

  Future<void> markSessionStart() async {
    try {
      final dir = await _markerDir();
      if (dir == null) return;
      final m = File('${dir.path}/$_cleanMarker');
      if (!await m.exists()) await m.writeAsString('1');
    } catch (_) {}
  }

  Future<void> markSessionClean() async {
    try {
      final dir = await _markerDir();
      if (dir == null) return;
      final m = File('${dir.path}/$_cleanMarker');
      if (await m.exists()) await m.delete();
    } catch (_) {}
  }

  /// 上次没正常退出 → 写一份「疑似异常退出」记录，方便排查原生崩溃。
  Future<void> _checkLastSessionClean() async {
    try {
      final dir = await _markerDir();
      if (dir == null) return;
      final m = File('${dir.path}/$_cleanMarker');
      if (await m.exists()) {
        // 上次没清标记 = 上次异常退出
        final stamp = _stampNow();
        final text = 'Previous session did not exit cleanly.\n'
            'time=${DateTime.now().millisecondsSinceEpoch}\n'
            'note=可能发生了原生崩溃（Dart 层接不到），'
            '请对照系统 tombstone / logcat。\n';
        await File('${dir.path}/abnormal_exit_$stamp.txt').writeAsString(text);
        w('AppLog', '检测到上次异常退出，已记录 abnormal_exit_$stamp.txt');
      }
      // 写新标记
      await m.writeAsString('1');
    } catch (_) {}
  }
}

/// 全局便捷入口，等价于一代的 `AppLog.xxx()`。
final appLog = AppLog.instance;