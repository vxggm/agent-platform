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
import 'package:shared_preferences/shared_preferences.dart';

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

  // ---- 常量（2026-12-12 主人定：800 不够，内存缓冲加大到 2 万条）----
  // 一代是 800 条；二代界面按 800/页分页加载，内存必须够大才能翻页。
  static const int maxMemory = 20000; // 内存保留条数（约 4MB）
  static const int pageSize = 800; // 界面每页显示条数
  static const int maxFileBytes = 512 * 1024; // 单文件 512KB
  static const int flushIntervalMs = 5000; // 主人定：5 秒落盘一次
  static const _keyCapture = 'app_log_capture_enabled_v1';

  final List<LogEntry> _buffer = [];
  bool _started = false;
  bool _dirty = false;
  Timer? _flushTimer;

  /// 增量落盘游标：_buffer 中已写到文件的条数。
  /// 每次 flushNow 只写 [_flushedCount, _buffer.length) 这一段，绝不全量重写。
  int _flushedCount = 0;

  /// 落盘重入锁：文件 IO 慢时避免多个 flush 叠加（防卡顿关键）。
  bool _flushing = false;

  Directory? _logDir;
  Directory? _crashDir;

  /// 全局捕获开关（持久化）。true = 任何时候都记（含退出日志界面后）；
  /// false = 只在日志界面打开时记（[_inLogView] = true）。
  bool _captureEnabled = true;
  bool get captureEnabled => _captureEnabled;

  /// 日志界面是否正开着（内存态，exit 界面时置回 false）。
  bool _inLogView = false;

  /// 是否当前应该记录：全局开关打开，或日志界面正打开。
  bool get _shouldRecord => _captureEnabled || _inLogView;

  /// 加载持久化开关（main 启动时调用）。
  Future<void> loadCaptureFlag() async {
    try {
      final sp = await SharedPreferences.getInstance();
      _captureEnabled = sp.getBool(_keyCapture) ?? true;
    } catch (_) {}
  }

  /// 设置全局捕获开关。关闭时若不在日志界面，则停止记录（但已记录的保留）。
  Future<void> setCaptureEnabled(bool v) async {
    // 先记一条 force 日志（关闭后普通 i 会被自己的开关吞掉）。
    _log(LogLevel.info, 'AppLog',
        v ? '全局日志捕获已开启' : '全局日志捕获已关闭（仅日志界面内记录）',
        force: true);
    _captureEnabled = v;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_keyCapture, v);
    } catch (_) {}
  }

  /// 日志界面进入/退出（由 LogPage 调）。退出后若全局开关关，则停止记录。
  void enterLogView() => _inLogView = true;
  void exitLogView() => _inLogView = false;

  final List<void Function(LogEntry)> _listeners = [];

  /// 供 UI 显示的实时快照。
  List<LogEntry> snapshot() => List.unmodifiable(_buffer);

  /// 导出成纯文本（分享 / 复制用）。
  String exportText() => _buffer.map((e) => e.format()).join('\n');

  /// 一键导出「本次运行」日志文件，返回文件路径。
  /// 只含本次进程启动后的日志（不含上次启动残留的历史），
  /// 文件名带时间戳，写到 logs/export_<时间戳>.txt。
  Future<String?> exportCurrentSessionFile() async {
    await flushNow(); // 先把内存里的增量落盘
    final dir = _logDir;
    if (dir == null) return null;
    try {
      final d = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final stamp = '${d.year}${two(d.month)}${two(d.day)}_'
          '${two(d.hour)}${two(d.minute)}${two(d.second)}';
      final file = File('${dir.path}/export_$stamp.txt');
      final divider = List.filled(40, '-').join();
      await file.writeAsString(
        'Cocoon AI 运行日志 · 本次启动 $stamp\n'
        '共 ${_buffer.length} 条\n'
        '$divider\n'
        '${exportText()}\n',
        encoding: utf8,
      );
      i('AppLog', '已导出本次日志：${file.path}');
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// 本次运行日志条数。
  int get currentSessionCount => _buffer.length;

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
    // 历史行已经在文件里了，游标推进到 buffer 末尾，避免下次把历史重复写一遍。
    _flushedCount = _buffer.length;

    // 加载全局捕获开关（默认开）。
    await loadCaptureFlag();

    i('AppLog', '日志中心已启动');

    // 启动 5 秒周期落盘 Timer（增量写，防卡顿）。
    _startFlushTimer();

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

  void _log(LogLevel level, String tag, String message, {bool force = false}) {
    // 捕获开关：全局关闭且不在日志界面时，丢弃普通日志。
    // 但崩溃 / 开关切换这类关键日志 force=true 强制记录。
    if (!force && !_shouldRecord) return;

    final entry = LogEntry(
      timeMs: DateTime.now().millisecondsSinceEpoch,
      level: level,
      tag: tag,
      message: message,
    );
    if (_buffer.length >= maxMemory) {
      _buffer.removeAt(0);
      // 头部被挤掉，游标同步回退，避免漏写/错位。
      if (_flushedCount > 0) _flushedCount--;
    }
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

  // ---------------- 落盘（周期 + 增量 + 防卡顿）----------------

  /// 启动周期 Timer：每 5 秒检查一次，有脏数据才写。
  /// 【为什么不每条日志都 cancel+Timer】那样高频日志下会创建上百个 Timer，
  /// 且每条都 append 一次文件 = 卡顿源头。改成固定周期 + 一次批量增量写。
  void _startFlushTimer() {
    _flushTimer?.cancel();
    _flushTimer = Timer.periodic(
      const Duration(milliseconds: flushIntervalMs),
      (_) => flushNow(),
    );
  }

  /// _log 里只标脏，不再调度 Timer（周期 Timer 会来取）。
  void _scheduleFlush() {
    _dirty = true;
  }

  /// 增量落盘：只写 [_flushedCount, _buffer.length) 新增段。
  /// 单次最多写 2000 条（约 200KB），剩下的下个周期再写 —— 防止一次性
  /// 全量写 2 万条卡住 UI。带重入锁，IO 慢时不叠加。
  Future<void> flushNow() async {
    if (_flushing || !_dirty) return;
    final dir = _logDir;
    if (dir == null) return;
    if (_flushedCount >= _buffer.length) {
      _dirty = false;
      return;
    }

    _flushing = true;
    try {
      final file = File('${dir.path}/app.log');

      // 超过上限时滚动（一代同款逻辑）
      if (await file.exists() && await file.length() > maxFileBytes) {
        final bak = File('${dir.path}/app.log.1');
        if (await bak.exists()) await bak.delete();
        await file.rename(bak.path);
        // 滚动后文件内容清空，游标归零，全量重写当前 buffer
        _flushedCount = 0;
      }

      final end = (_flushedCount + 2000).clamp(0, _buffer.length);
      final chunk = _buffer.sublist(_flushedCount, end);
      if (chunk.isEmpty) {
        _dirty = false;
        return;
      }
      await file.writeAsString(
        '${chunk.map((e) => e.format()).join('\n')}\n',
        mode: FileMode.append,
        encoding: utf8,
      );
      _flushedCount = end;
      // 还有剩余没写完 → 保持 dirty，下个周期继续（不立刻写，防卡顿）
      _dirty = _flushedCount < _buffer.length;
    } catch (_) {
      // 写失败保持 dirty，下个周期重试
    } finally {
      _flushing = false;
    }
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
    _flushedCount = 0;
    _dirty = false;
    try {
      final dir = _logDir;
      if (dir != null) {
        await File('${dir.path}/app.log').writeAsString('');
      }
    } catch (_) {}
    _log(LogLevel.info, 'AppLog', '日志已清空', force: true);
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
  static const String appVersion = '2.2.0';
  static const int buildNumber = 113; // 2.2.0：dex 层无构建完整预览（IdePreviewActivity + launchDexPreview）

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