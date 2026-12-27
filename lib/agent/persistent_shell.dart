// 持久化终端会话管理器 —— 二代 Operit 多会话形态（create/list/switch/input/close）。
//
// 【2026-12-08 二改：从单例单会话 → 多会话管理器（主人指令）】
//   旧实现：PersistentShell 是单例，只持有一条 _session。
//     · 终端 UI 和 AI 挤同一条 pty —— MCP 一装载就把 main 会话的 shell 抢走/污染
//     · 无法"靠终端添加新会话而不影响 AI"——所有操作都打到同一条
//   新实现（照二代 WorkspaceTerminalSessions：每个 session 带 sessionId）：
//     · 一条会话 = 一个 ShellSession（独立 pty / 输出缓冲 / 哨兵状态机）
//     · 默认 'main' 会话归 AI + 用户交互终端共用（保留原共享语义）
//     · createSession(id) 新建独立 shell —— MCP stdio 装载、用户手动开的会话
//       都走独立 id，绝不碰 main 的 cd / export / 正在跑的命令
//     · switchSession(id) 只切 UI 前台，不杀任何会话
//
// 【对外兼容】单例 API 原样保留（outputStream/stateStream/snapshot/write/
//   interrupt/resize/restart/run/ensureStarted/isAlive/state），TerminalPage
//   零改动继续用；新增 createSession/closeSession/switchSession/listSessions/
//   runIn 给 MCP 和多会话 UI 用。
//
// 【和 SharedTerminal 的关系】
//   SharedTerminal 负责 FFI 读写（一条 pty = 一个 master fd）；
//   本类负责"每条会话一条命 + 输出环形缓冲 + 广播 + 哨兵协议"。
//   ProotTerminal.run() 默认走 main 会话，pty 不可用才回退 Process。
import 'dart:async';
import 'dart:typed_data';

import 'desktop_persistent_shell.dart';
import 'shared_pty_ffi.dart';

/// 常驻 shell 状态（保持枚举不变，terminal_page / desktop 都引用）。
enum ShellState { idle, starting, running, error }

/// 一条独立的常驻 shell 会话。
///
/// 每条会话独占一条 pty + 自己的：输出缓冲、广播流、哨兵状态机。
/// 互不干扰 —— 这就是"添加新会话不影响 AI"的根本。
class ShellSession {
  ShellSession(this.id, this.name, this.manager)
      : _outCtrl = StreamController<String>.broadcast(),
        _stateCtrl = StreamController<ShellState>.broadcast();

  final String id;
  final String name;
  final PersistentShell manager;

  PtySession? pty;
  Timer? pump;
  bool starting = false;

  final StreamController<String> _outCtrl;
  final StreamController<ShellState> _stateCtrl;

  /// 【2026-12-27 流式日志】当前 run() 的实时回调（IDE 打包日志用）。
  ///   append() 每收到一段 pty 文本就调用一次 -> IDE 日志逐行冒出，不用等完成。
  void Function(String text)? _onOutput;
  ShellState _state = ShellState.idle;

  Stream<String> get outputStream => _outCtrl.stream;
  Stream<ShellState> get stateStream => _stateCtrl.stream;
  ShellState get state => _state;
  bool get isAlive => pty != null && _state == ShellState.running;

  /// 环形缓冲：保留最近输出，重开/切回会话时回放。
  static const int _maxBufferChars = 64 * 1024;
  final StringBuffer _buffer = StringBuffer();
  int _bufferLen = 0;

  String get snapshot => _buffer.toString();

  void setState(ShellState s) {
    _state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  void append(String text) {
    if (text.isEmpty) return;
    _buffer.write(text);
    _bufferLen += text.length;
    if (_bufferLen > _maxBufferChars) {
      final all = _buffer.toString();
      final keep = all.substring(all.length - _maxBufferChars ~/ 2);
      _buffer
        ..clear()
        ..write(keep);
      _bufferLen = keep.length;
    }
    if (!_outCtrl.isClosed) _outCtrl.add(text);
    manager._broadcast(text, this);
    // 流式回调（只在有 run() 正在跑时存在）
    try {
      _onOutput?.call(text);
    } catch (_) {}
  }

  /// 启动这条会话（幂等）。[shared] 由 ProotTerminal 注入。
  Future<bool> ensureStarted(
    SharedTerminal shared, {
    int cols = 80,
    int rows = 24,
  }) async {
    if (isAlive) return true;
    if (starting) return false;
    starting = true;
    setState(ShellState.starting);
    try {
      final s = shared.spawnInteractive(cols: cols, rows: rows);
      if (s == null) {
        setState(ShellState.error);
        return false;
      }
      pty = s;
      setState(ShellState.running);
      _startPump();
      return true;
    } catch (e) {
      append('\r\n\u001b[31m启动失败：$e\u001b[0m\r\n');
      setState(ShellState.error);
      return false;
    } finally {
      starting = false;
    }
  }

  /// 轮询泵：pty 输出 → 缓冲 + 广播 + 哨兵协议处理。
  void _startPump() {
    pump?.cancel();
    pump = Timer.periodic(const Duration(milliseconds: 40), (_) {
      final s = pty;
      if (s == null) return;
      for (var i = 0; i < 16; i++) {
        final text = s.readText();
        if (text == null) break;
        final sentinel = _pendingSentinel;
        if (sentinel != null) {
          final idx = text.indexOf(sentinel);
          if (idx < 0) {
            _pendingCmdOut.write(text);
            append(text);
            continue;
          }
          final head = text.substring(0, idx);
          final tail = text.substring(idx + sentinel.length);
          if (head.isNotEmpty) {
            _pendingCmdOut.write(head);
            append(head);
          }
          final result = _pendingCmdOut.toString();
          _pendingCmdOut.clear();
          _pendingSentinel = null;
          final done = _pendingDone;
          _pendingDone = null;
          if (done != null && !done.isCompleted) {
            done.complete(result.trim().isEmpty ? '（无输出）' : result);
          }
          if (tail.isNotEmpty) append(tail);
          continue;
        }
        append(text);
      }
    });
  }

  void write(String data) => pty?.write(data);

  void resize(int cols, int rows) => pty?.resize(rows, cols);

  /// 中断当前前台程序（^C）。哨兵 800ms 没到就主动完成 pending。
  void interrupt() {
    write('\u0003');
    final done = _pendingDone;
    if (done != null && !done.isCompleted) {
      final partial = _pendingCmdOut.toString();
      Timer(const Duration(milliseconds: 800), () {
        if (done.isCompleted) return;
        _pendingSentinel = null;
        if (_pendingDone == done) _pendingDone = null;
        _pendingCmdOut.clear();
        done.complete(
          (partial.trim().isEmpty ? '' : '$partial\n') + '（已被用户 ^C 中断）',
        );
      });
    }
  }

  /// 杀掉重建这条会话。
  Future<void> restart(SharedTerminal shared,
      {int cols = 80, int rows = 24}) async {
    pump?.cancel();
    pty?.kill();
    pty = null;
    _buffer.clear();
    _bufferLen = 0;
    setState(ShellState.idle);
    await ensureStarted(shared, cols: cols, rows: rows);
  }

  void close() {
    pump?.cancel();
    pty?.kill();
    pty = null;
    final done = _pendingDone;
    if (done != null && !done.isCompleted) {
      done.complete('（会话已关闭）');
    }
    _pendingDone = null;
    _pendingSentinel = null;
    setState(ShellState.idle);
    _outCtrl.close();
    _stateCtrl.close();
  }

  // ---- 哨兵协议（每条会话独立，互不串台）----
  int _seq = 0;
  String? _pendingSentinel;
  Completer<String>? _pendingDone;
  final StringBuffer _pendingCmdOut = StringBuffer();

  /// 执行一条命令并精确收集输出（给 AI 工具 / MCP 装载用）。
  Future<String> run(String command, {int timeoutMs = 30000, void Function(String)? onOutput}) async {
    final s = pty;
    if (s == null) return '错误：会话 $id 尚未启动';
    if (_pendingDone != null && !_pendingDone!.isCompleted) {
      return '错误：会话 $id 上一条命令仍在执行（可用 ^C 中断）';
    }
    // 流式回调：append() 收到每段 pty 文本就调（打包日志逐行冒出）
    _onOutput = onOutput;

    final n = ++_seq;
    final sentinel = '__SHX_DONE_${n}__';
    final done = Completer<String>();
    _pendingSentinel = sentinel;
    _pendingDone = done;
    _pendingCmdOut.clear();

    // shell 字符串拼接让回显形态 ≠ 输出形态（避免哨兵在回显里被误判）。
    final cmd = command.trimRight();
    s.write('$cmd\n');
    s.write('echo "__SHX""_DONE_${n}__"\n');

    try {
      return await done.future.timeout(
        Duration(milliseconds: timeoutMs),
        onTimeout: () {
          _pendingSentinel = null;
          _pendingDone = null;
          final partial = _pendingCmdOut.toString();
          return partial.trim().isEmpty
              ? '（超时 ${timeoutMs}ms，无输出）'
              : '$partial\n（超时 ${timeoutMs}ms）';
        },
      );
    } finally {
      if (_pendingDone == done) {
        _pendingDone = null;
        _pendingSentinel = null;
      }
      _onOutput = null;
    }
  }
}

/// 终端会话管理器（单例）。
///
/// 默认会话 id = 'main'：AI terminal 工具 + 用户交互终端共用（保留原共享语义）。
/// 其它会话通过 createSession 新建，用于 MCP 装载、用户多开 —— 不碰 main。
class PersistentShell {
  PersistentShell._();
  static final PersistentShell instance = PersistentShell._();

  static const String mainId = 'main';

  final Map<String, ShellSession> _sessions = <String, ShellSession>{};
  SharedTerminal? _shared;

  String _activeId = mainId;

  /// 顶层广播：只转发当前前台会话的输出（UI 订阅这个）。
  final StreamController<String> _outCtrl = StreamController<String>.broadcast();
  final StreamController<ShellState> _stateCtrl =
      StreamController<ShellState>.broadcast();

  Stream<String> get outputStream => _outCtrl.stream;
  Stream<ShellState> get stateStream => _stateCtrl.stream;

  void _broadcast(String text, ShellSession from) {
    if (from.id != _activeId) return;
    if (!_outCtrl.isClosed) _outCtrl.add(text);
  }

  ShellSession _session(String id) =>
      _sessions.putIfAbsent(id, () => ShellSession(id, id, this));

  /// 当前前台会话（默认 main）。
  ShellSession get current => _session(_activeId);

  /// main 会话（AI 专用语义，永远可用）。
  ShellSession get main => _session(mainId);

  bool get isAlive => current.isAlive;
  ShellState get state => current.state;
  String get snapshot => current.snapshot;

  /// 所有会话摘要（给多会话 UI / 诊断用）。
  List<Map<String, dynamic>> listSessions() => _sessions.values
      .map((s) => {
            'id': s.id,
            'name': s.name,
            'state': s.state.name,
            'alive': s.isAlive,
            'bufferChars': s._bufferLen,
          })
      .toList();

  List<String> get sessionIds => List.unmodifiable(_sessions.keys);

  /// 新建一条独立会话（不杀 main）。已存在则直接返回。
  Future<ShellSession> createSession(
    SharedTerminal shared, {
    required String id,
    String? name,
    int cols = 80,
    int rows = 24,
    bool activate = false,
  }) async {
    _shared = shared;
    final s = _session(id);
    await s.ensureStarted(shared, cols: cols, rows: rows);
    if (activate) switchSession(id);
    return s;
  }

  /// 切前台会话（不杀任何会话）。切回时把该会话快照喂给 UI。
  void switchSession(String id) {
    if (!_sessions.containsKey(id)) return;
    _activeId = id;
    final s = _session(id);
    if (!_outCtrl.isClosed) {
      // 先清屏再回放新会话快照，UI 不用改就能正确显示。
      _outCtrl.add('\u001b[2J\u001b[H');
      final snap = s.snapshot;
      if (snap.isNotEmpty) _outCtrl.add(snap);
    }
    if (!_stateCtrl.isClosed) _stateCtrl.add(s.state);
  }

  /// 关闭一条会话（main 不允许关闭——AI 要一直能用）。
  void closeSession(String id) {
    if (id == mainId) return;
    final s = _sessions.remove(id);
    s?.close();
    if (_activeId == id) switchSession(mainId);
  }

  /// 在指定会话执行命令（MCP 装载 / 用户多开会话用）。
  Future<String> runIn(String sessionId, String command,
      {int timeoutMs = 30000}) async {
    final s = _sessions[sessionId];
    if (s == null) return '错误：会话 $sessionId 不存在';
    return s.run(command, timeoutMs: timeoutMs);
  }

  /// 【2026-12-09】读某会话的输出缓冲快照（terminal_screen / observe 用）。
  String screenOf(String sessionId) {
    final s = _sessions[sessionId];
    return s?.snapshot ?? '';
  }

  /// 【2026-12-09】向某会话注入原始输入（不取结果，terminal_input 用）。
  Future<bool> inputInto(String sessionId, String data) async {
    final s = _sessions[sessionId];
    if (s == null) return false;
    s.write(data);
    return true;
  }

  /// 启动当前会话（幂等）。兼容旧调用点。
  Future<bool> ensureStarted(
    SharedTerminal shared, {
    int cols = 80,
    int rows = 24,
  }) async {
    _shared = shared;
    return current.ensureStarted(shared, cols: cols, rows: rows);
  }

  void write(String data) => current.write(data);
  void interrupt() => current.interrupt();
  void resize(int cols, int rows) => current.resize(cols, rows);

  /// 执行一条命令（默认 main —— AI terminal 工具走这条）。
  Future<String> run(String command,
      {int timeoutMs = 30000, void Function(String)? onOutput}) async {
    return main.run(command, timeoutMs: timeoutMs, onOutput: onOutput);
  }

  /// 重启当前会话（兼容旧调用点）。
  Future<void> restart(SharedTerminal shared,
      {int cols = 80, int rows = 24}) async {
    _shared = shared;
    await current.restart(shared, cols: cols, rows: rows);
  }

  void disposeAll() {
    for (final s in _sessions.values) {
      s.close();
    }
    _sessions.clear();
    _outCtrl.close();
    _stateCtrl.close();
  }
}

/// 【桌面持久化单例】
///
/// 桌面没有 PTY so，用 DesktopPersistentShell（长驻 bash 进程 + 哨兵标记）。
/// 与 Android 的 PersistentShell 分开持有，但对外接口一致。
class PersistentDesktop {
  PersistentDesktop._();
  static final PersistentDesktop instance = PersistentDesktop._();

  DesktopPersistentShell? _shell;
  final _outCtrl = StreamController<String>.broadcast();
  final _stateCtrl = StreamController<ShellState>.broadcast();
  ShellState _state = ShellState.idle;
  StreamSubscription<String>? _sub;

  Stream<String> get outputStream => _outCtrl.stream;
  Stream<ShellState> get stateStream => _stateCtrl.stream;
  ShellState get state => _state;
  bool get isAlive => _shell?.isAlive ?? false;
  String get snapshot => _shell?.snapshot ?? '';

  void _setState(ShellState s) {
    _state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  Future<bool> ensureStarted({String? cwd}) async {
    if (isAlive) return true;
    _setState(ShellState.starting);
    final s = _shell ??= DesktopPersistentShell(workingDirectory: cwd);
    final ok = await s.ensureStarted();
    if (ok) {
      _sub ??= s.outputStream.listen((chunk) {
        if (!_outCtrl.isClosed) _outCtrl.add(chunk);
      });
      _setState(ShellState.running);
    } else {
      _setState(ShellState.error);
    }
    return ok;
  }

  void write(String data) => _shell?.write(data);
  void interrupt() => _shell?.interrupt();
  void resize(int cols, int rows) => _shell?.resize(cols, rows);

  Future<void> restart({String? cwd}) async {
    await _shell?.restart();
    _setState(isAlive ? ShellState.running : ShellState.error);
  }

  Future<String> run(String command,
      {int timeoutMs = 30000, void Function(String)? onOutput}) async {
    if (!isAlive) {
      final ok = await ensureStarted();
      if (!ok) return '错误：桌面常驻 shell 启动失败';
    }
    return _shell!.run(command, timeoutMs: timeoutMs, onOutput: onOutput);
  }
}
