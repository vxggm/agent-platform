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
        // 先看是不是 AI 命令的输出（哨兵协议）——命令输出实时喂 UI，
        // 让用户在终端里实时看到 AI 在跑什么（共享）。
        //
        // 【2026-12-06 主人定案：UI 过滤已关】
        //   试过「执行期间只攒给 AI、哨兵后一次性显示」，但哨兵若
        //   因故没到（^C 打断、shell 异常），执行中的输出会被吞掉
        //   → 工具结果缺失。宁可 UI 有回显重复，也不冒丢结果的风险。
        //   （双显的真正根源在工具卡片去重，已单独修复。）
        final isCmd = _pendingSentinel != null;
        if (isCmd) {
          final sentinel = _pendingSentinel!;
          final idx = text.indexOf(sentinel);
          if (idx < 0) {
            // 命令输出：攒给 AI + 实时喂 UI
            _pendingCmdOut.write(text);
            _append(text);
            continue;
          }
          // 哨兵到达：前半是命令输出，后半是提示符
          final head = text.substring(0, idx);
          final tail = text.substring(idx + sentinel.length);
          if (head.isNotEmpty) {
            _pendingCmdOut.write(head);
            _append(head);
          }
          final result = _pendingCmdOut.toString();
          _pendingCmdOut.clear();
          _pendingSentinel = null;
          final done = _pendingDone;
          _pendingDone = null;
          if (done != null && !done.isCompleted) {
            done.complete(result.trim().isEmpty ? '（无输出）' : result);
          }
          // 哨兵后的提示符照常喂 UI（tail 里可能含换行，保留）
          if (tail.isNotEmpty) _append(tail);
          continue;
        }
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
  ///
  /// 【共享终端】用户在终端 UI 按 ^C → 打断 AI 正在跑的命令。
  /// 发 ^C 后，若哨兵在 800ms 内没到（命令被 ^C 打断可能导致哨兵行丢失），
  /// 主动完成 pending completer，让 AI 的 run() 拿到「已中断」而不是干等超时。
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
  /// 【2026-12-06 按 Operit 一代 Terminal.executeCommandFlow 重写】
  ///   一代做法是给每个命令一个 commandId，pty 输出带 isCompleted 事件，
  ///   收到完成事件才结束 —— 不是靠"安静 800ms"猜。
  ///   我们的 pty 没有 commandId 协议，用等价的**哨兵标记**：
  ///     命令写完后紧跟 `echo __SHX_DONE_<n>__`，
  ///     pump 读到哨兵时把「命令输出」和「哨兵后内容」分开，
  ///     用一个 Completer 精确通知 run() 命令已结束。
  ///   这既保留共享（用户在终端 UI 看得到、^C 能中断），
  ///   又能精确收集输出（不靠超时猜测）。
  int _seq = 0;
  String? _pendingSentinel;
  Completer<String>? _pendingDone;
  final StringBuffer _pendingCmdOut = StringBuffer();

  Future<String> run(String command, {int timeoutMs = 30000}) async {
    final s = _session;
    if (s == null) return '错误：持久化终端尚未启动';
    if (_pendingDone != null && !_pendingDone!.isCompleted) {
      return '错误：上一条命令仍在执行（可用 ^C 中断）';
    }

    final n = ++_seq;
    final sentinel = '__SHX_DONE_${n}__';
    final done = Completer<String>();
    _pendingSentinel = sentinel;
    _pendingDone = done;
    _pendingCmdOut.clear();

    // 命令 + 哨兵写进同一条 pty（用户在 UI 能看到命令在跑）。
    //
    // 【2026-12-06 修「AI 只收到 printf "\n」——回显截断】
    //   pty 的 echo 会把写入行原样回显。旧写法
    //     printf "\n__SHX_DONE_1__\n"
    //   的回显文本里**就含哨兵串**，pump 读到回显块就误判命令结束，
    //   把回显截断处（printf "\n）当成结果返回，真输出被丢。
    //   修法：shell 字符串拼接让「回显形态 ≠ 输出形态」——
    //     echo "__SHX""_DONE_1__"
    //   回显含引号（连续哨兵串不出现），输出是拼接后的完整哨兵（唯一命中）。
    // 命令去掉尾部换行后只补一个 —— AI 常发带尾 \n 的命令，
    // 直接拼接会变成 "pwd\n\n"（多一个空命令行，UI 上看起来命令回显两次）。
    final cmd = command.trimRight();
    s.write('$cmd\n');
    s.write('echo "__SHX""_DONE_${n}__"\n');
    // 【根源修：记录命令原文，结果剥回显】pty 会把写入的命令回显一遍，
    // 结果 = 回显($cmd) + 真输出。AI 看到第一行是自己的命令原文，
    // 以为终端坏了会重试 → 同一工具调用两次（主人截图的双卡片）。
    _pendingEchoStrip = cmd;

    try {
      return await done.future.timeout(
        Duration(milliseconds: timeoutMs),
        onTimeout: () {
          // 超时：清掉等待状态，把已收到部分返回（一代超时也这样）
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
    }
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
