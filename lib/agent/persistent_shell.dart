// 持久化终端会话 —— pty 生命周期独立于 UI，AI 与用户共用同一条 shell。
//
// 【要解决什么（主人 2026-12-05 指令）】
//   旧实现：终端页 dispose 就 close() 杀 pty；AI 每次 run() 都 _runOneShot
//   起新进程 → cd 丢、export 丢、装了的环境变量丢，AI 和用户永远在两个世界。
//   新实现：全局单例持有一条常驻 pty，谁都不杀它：
//     · 用户开终端页 → 接管这条流（回放历史输出 + 实时跟随）
//     · 用户关终端页 → 只取消订阅，pty 继续活着、命令继续跑
//     · AI 执行命令 → 写进同一条 pty，能看见用户 cd 过的目录
//
// 【和 SharedTerminal 的关系】
//   SharedTerminal 负责 FFI 读写；本类负责「一条命 + 输出环形缓冲 + 广播」。
//   ProotTerminal.run() 优先走本类，pty 不可用才回退 Process。
//
// 【输出缓冲为什么必须留】
//   用户关掉页面时命令还在跑，重开要看到中间输出 → 保留最近 N KB 环形缓冲，
//   新订阅者先收一份快照再接实时流。
import 'dart:async';
import 'dart:typed_data';

import 'desktop_persistent_shell.dart';
import 'shared_pty_ffi.dart';

/// 一条常驻 shell 会话。
class PersistentShell {
  PersistentShell._();

  static final PersistentShell instance = PersistentShell._();

  PtySession? _session;
  Timer? _pump;
  bool _starting = false;

  /// 输出广播（新订阅者不自动收历史，历史走 [snapshot]）。
  final _outCtrl = StreamController<String>.broadcast();

  /// 状态广播。
  final _stateCtrl = StreamController<ShellState>.broadcast();
  ShellState _state = ShellState.idle;

  /// 环形缓冲：保留最近输出，重开页面时回放。
  static const int _maxBufferChars = 64 * 1024;
  final StringBuffer _buffer = StringBuffer();
  int _bufferLen = 0;

  Stream<String> get outputStream => _outCtrl.stream;
  Stream<ShellState> get stateStream => _stateCtrl.stream;
  ShellState get state => _state;
  bool get isAlive => _session != null && _state == ShellState.running;

  /// 历史输出快照（重开终端页时先喂这个，界面不空白）。
  String get snapshot => _buffer.toString();

  void _setState(ShellState s) {
    _state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  void _append(String text) {
    if (text.isEmpty) return;
    _buffer.write(text);
    _bufferLen += text.length;
    // 超限时丢掉前半（简单粗暴，终端场景够用）
    if (_bufferLen > _maxBufferChars) {
      final all = _buffer.toString();
      final keep = all.substring(all.length - _maxBufferChars ~/ 2);
      _buffer
        ..clear()
        ..write(keep);
      _bufferLen = keep.length;
    }
    if (!_outCtrl.isClosed) _outCtrl.add(text);
  }

  /// 启动（幂等）。[launcher] 由 ProotTerminal 注入。
  ///
  /// 已活着直接返回 true；正在启动返回 false（调用方稍后再试）。
  Future<bool> ensureStarted(
    SharedTerminal shared, {
    int cols = 80,
    int rows = 24,
  }) async {
    if (isAlive) return true;
    if (_starting) return false;
    _starting = true;
    _setState(ShellState.starting);
    try {
      final s = shared.spawnInteractive(cols: cols, rows: rows);
      if (s == null) {
        _setState(ShellState.error);
        return false;
      }
      _session = s;
      _setState(ShellState.running);
      _startPump();
      return true;
    } catch (e) {
      _append('\r\n\u001b[31m启动失败：$e\u001b[0m\r\n');
      _setState(ShellState.error);
      return false;
    } finally {
      _starting = false;
    }
  }

  /// 轮询泵：把 pty 输出持续喂进缓冲 + 广播。
  void _startPump() {
    _pump?.cancel();
    _pump = Timer.periodic(const Duration(milliseconds: 40), (_) {
      final s = _session;
      if (s == null) return;
      // 一次事件里尽量把可读的都读掉
      for (var i = 0; i < 16; i++) {
        final text = s.readText();
        if (text == null) break;
        _append(text);
      }
    });
  }

  /// 写数据（用户按键 / AI 命令）。
  void write(String data) {
    final s = _session;
    if (s == null) return;
    s.write(data);
  }

  void resize(int cols, int rows) {
    _session?.resize(rows, cols);
  }

  /// 中断当前前台程序（^C）。
  void interrupt() => write('\u0003');

  /// 用户主动重置：杀掉当前 shell 再起一条新的。
  Future<void> restart(SharedTerminal shared, {int cols = 80, int rows = 24}) async {
    _pump?.cancel();
    _session?.kill();
    _session = null;
    _buffer.clear();
    _bufferLen = 0;
    _setState(ShellState.idle);
    await ensureStarted(shared, cols: cols, rows: rows);
  }

  /// 执行一条命令并收集输出（给 AI 工具用）。
  ///
  /// 【2026-12-06 修「终端输出不返回 AI/UI」】
  ///   旧实现里 run() 自己轮询 readText()，和 _pump 抢同一条 pty ——
  ///   pump 每 40ms 先把数据读走喂 UI，run() 永远读到空 → AI 拿到「无输出」。
  ///   现在只有一个消费者（_pump），输出统一进 _buffer；run() 记下起始
  ///   offset，命令写完后从 _buffer 切增量返回。UI 和 AI 看到同一份流，
  ///   既不丢也不重复。
  Future<String> run(String command, {int timeoutMs = 30000}) async {
    final s = _session;
    if (s == null) return '错误：持久化终端尚未启动';

    // 记录起始位置（只从新内容开始算，不吞掉之前的历史）
    final startOffset = _bufferLen;
    s.write('$command\n');

    final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
    var lastLen = startOffset;
    var quiet = 0;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final cur = _bufferLen;
      if (cur > lastLen) {
        lastLen = cur;
        quiet = 0; // 有新输出，重置安静计时
      } else if (++quiet >= 16) {
        break; // 800ms 无新输出 → 认为命令结束
      }
    }
    // 从缓冲里切出本次命令的增量（注意环形缓冲可能已裁剪，需兜底）
    final all = _buffer.toString();
    if (all.length <= startOffset) return '（无输出）';
    final text = all.substring(startOffset);
    return text.trim().isEmpty ? '（无输出）' : text;
  }
}

/// 常驻 shell 状态。
enum ShellState { idle, starting, running, error }

/// 【桌面持久化单例（2026-12-05）】
///
/// 桌面没有 PTY so，用 DesktopPersistentShell（长驻 bash 进程 + 哨兵标记）。
/// 与 Android 的 PersistentShell 分开持有，但对外接口一致：
///   ensureStarted / write / interrupt / snapshot / outputStream / run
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

  /// 启动（幂等）。[cwd] = 会话工作区。
  Future<bool> ensureStarted({String? cwd}) async {
    if (isAlive) return true;
    _setState(ShellState.starting);
    final s = _shell ??= DesktopPersistentShell(workingDirectory: cwd);
    final ok = await s.ensureStarted();
    if (ok) {
      // 转发输出到统一广播（终端页订阅这一个）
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

  Future<String> run(String command, {int timeoutMs = 30000}) async {
    if (!isAlive) {
      final ok = await ensureStarted();
      if (!ok) return '错误：桌面常驻 shell 启动失败';
    }
    return _shell!.run(command, timeoutMs: timeoutMs);
  }
}
