// 终端页面。把 ANSI 屏幕 / 解析器 / 渲染视图 / 快捷键条组装成完整界面。
//
// 【布局】——对齐 Android 侧 TerminalActivity：
//   ┌──────────────────────────────┐
//   │ 顶栏：状态点 + 后端名 + 字号 + 更多 │  ← chrome 色
//   ├──────────────────────────────┤
//   │                              │
//   │        终端正文（可滚）         │  ← bg 色
//   │                              │
//   ├──────────────────────────────┤
//   │ 快捷键条 2 行 × 7 键            │  ← chrome 色，37.5dp/行
//   └──────────────────────────────┘
//
// 【这套配色是深色固定的】不随明暗主题反转 —— 见 term_colors.dart 注释。
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:provider/provider.dart';

import '../../agent/desktop_shell_executor.dart';
import '../../agent/persistent_shell.dart';
import '../../agent/proot_terminal.dart';
import '../chat/chat_controller.dart';
import '../../native/terminal_backend.dart';
import 'ansi_parser.dart';
import 'ansi_screen.dart';
import 'extra_keys_bar.dart';
import 'term_colors.dart';
import 'terminal_view.dart';

class TerminalPage extends StatefulWidget {
  const TerminalPage({
    super.key,
    this.backend,
    this.title = '终端',
    this.onBack,
  });

  /// 旧路径后端（桌面 / 无 agent 能力时）。
  /// 【2026-12-06 改可选】持久化模式（Android proot / 桌面常驻 shell）
  /// 下不需要它——输出流走 PersistentShell / PersistentDesktop。
  /// 两个都拿不到时页面显示「终端不可用」。
  final TerminalBackend? backend;
  final String title;
  final VoidCallback? onBack;

  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<TerminalPage> {
  // 初始 80×24，实际行列由 TerminalView 按可用像素反推后 resize。
  final _screen = AnsiScreen(cols: 80, rows: 24);
  late final _parser = AnsiParser(_screen);
  final _decoder = PtyUtf8Decoder();
  final _viewKey = GlobalKey<TerminalViewState>();

  int _fontSize = TermTextSize.defaultSize;
  TermSessionState _state = TermSessionState.idle;
  StreamSubscription<dynamic>? _stateSub;
  StreamSubscription<String>? _outSub;

  /// 原始输出累积（用于「复制全部」）。
  final StringBuffer _rawLog = StringBuffer();

  /// 是否走持久化 shell（Android 用 proot pty / 桌面用常驻 bash 进程）。
  bool _persistent = false;

  /// 桌面持久化标记（走 PersistentDesktop 而不是 PersistentShell）。
  bool _desktopPersistent = false;

  @override
  void initState() {
    super.initState();
    _parser.onReply = (reply) {
      // 设备状态查询 / CPR 回报：写回 PTY
      _write(reply);
    };
    _parser.onTitle = (title) {
      // OSC 标题：只打印到调试，不改 App 标题（避免被程序乱改）
    };

    // 【持久化优先（2026-12-05）】
    //   Android：接管 ProotTerminal 的常驻 pty
    //   桌面：接管 DesktopShellExecutor 的常驻 bash 进程
    final proot = _prootFromContext();
    final desktop = _desktopFromContext();
    if (proot != null) {
      _persistent = true;
      _bindPersistent(proot);
    } else if (desktop != null) {
      _persistent = true;
      _desktopPersistent = true;
      _bindDesktopPersistent(desktop);
    } else {
      // 旧路径（无 agent 能力 / Web）
      _stateSub = widget.backend?.stateStream.listen((s) {
        if (mounted) setState(() => _state = s);
      });
      _outSub = widget.backend?.outputStream.listen((chunk) {
        _rawLog.write(chunk);
        _parser.feed(chunk);
        _viewKey.currentState?.markDirty();
      });
      _bootstrap();
    }
  }

  /// 桌面端拿 DesktopShellExecutor。
  DesktopShellExecutor? _desktopFromContext() {
    try {
      final c = context.read<ChatController>();
      final t = c.agentRegistry?.terminal;
      return t is DesktopShellExecutor ? t : null;
    } catch (_) {
      return null;
    }
  }

  /// 绑定桌面常驻 shell（回放历史 + 接实时流）。
  void _bindDesktopPersistent(DesktopShellExecutor exec) {
    final pd = PersistentDesktop.instance;
    final hist = pd.snapshot;
    if (hist.isNotEmpty) {
      _rawLog.write(hist);
      _parser.feed(hist);
    }
    _outSub = pd.outputStream.listen((chunk) {
      _rawLog.write(chunk);
      _parser.feed(chunk);
      _viewKey.currentState?.markDirty();
    });
    _stateSub = pd.stateStream.listen((s) {
      if (!mounted) return;
      setState(() => _state = switch (s) {
            ShellState.running => TermSessionState.running,
            ShellState.starting => TermSessionState.starting,
            ShellState.error => TermSessionState.error,
            ShellState.idle => TermSessionState.idle,
          });
    });
    setState(() => _state = TermSessionState.starting);
    pd.ensureStarted(cwd: exec.workingDirectory).then((ok) {
      if (!mounted) return;
      if (ok) {
        final s2 = pd.snapshot;
        if (s2.length > hist.length) {
          _parser.feed(s2.substring(hist.length));
          _viewKey.currentState?.markDirty();
        }
        setState(() => _state = TermSessionState.running);
      } else {
        setState(() => _state = TermSessionState.error);
        _parser.feed('\r\n\u001b[31m桌面常驻 shell 启动失败\u001b[0m\r\n');
      }
    });
  }

  /// 从 ChatController 拿 ProotTerminal（main 里 attachAgentRegistry 注入）。
  ///
  /// 【为什么不用 Provider<ToolRegistry>】
  ///   ToolRegistry 不是 ChangeNotifier，走的是 controller.attachAgentRegistry。
  ///   ChatController 本身是 Provider 提供的（LiveChatPage 已经在 watch 它）。
  ProotTerminal? _prootFromContext() {
    try {
      final c = context.read<ChatController>();
      final t = c.agentRegistry?.terminal;
      return t is ProotTerminal ? t : null;
    } catch (_) {
      return null;
    }
  }

  /// 绑定常驻 shell：回放历史 + 接实时流。
  void _bindPersistent(ProotTerminal proot) {
    final shell = PersistentShell.instance;
    // ① 先回放历史（重开页面不空白）
    final hist = shell.snapshot;
    if (hist.isNotEmpty) {
      _rawLog.write(hist);
      _parser.feed(hist);
    }
    // ② 接实时流
    _outSub = shell.outputStream.listen((chunk) {
      _rawLog.write(chunk);
      _parser.feed(chunk);
      _viewKey.currentState?.markDirty();
    });
    _stateSub = shell.stateStream.listen((s) {
      if (!mounted) return;
      setState(() {
        _state = switch (s) {
          ShellState.running => TermSessionState.running,
          ShellState.starting => TermSessionState.starting,
          ShellState.error => TermSessionState.error,
          ShellState.idle => TermSessionState.idle,
        };
      });
    });
    // ③ 启动（幂等：AI 已起过就直接接管）
    setState(() => _state = TermSessionState.starting);
    proot.ensurePersistent(cols: 80, rows: 24).then((ok) {
      if (!mounted) return;
      if (ok) {
        // 启动后可能又有新输出（提示符），再补一次快照
        final s2 = shell.snapshot;
        if (s2.length > hist.length) {
          _parser.feed(s2.substring(hist.length));
          _viewKey.currentState?.markDirty();
        }
        setState(() => _state = TermSessionState.running);
      } else {
        setState(() => _state = TermSessionState.error);
        _parser.feed('\r\n\u001b[31m持久化终端启动失败（检查 rootfs 是否已安装）\u001b[0m\r\n');
      }
    });
  }

  /// 统一写入口：持久化走 shell，否则走 backend。
  void _write(String data) {
    if (_desktopPersistent) {
      PersistentDesktop.instance.write(data);
    } else if (_persistent) {
      PersistentShell.instance.write(data);
    } else {
      widget.backend?.write(data);
    }
  }

  Future<void> _bootstrap() async {
    setState(() => _state = TermSessionState.starting);
    try {
      await widget.backend?.start(cols: 80, rows: 24);
      if (mounted) setState(() => _state = TermSessionState.running);
    } catch (e) {
      _parser.feed('\r\n\u001b[31m启动失败：$e\u001b[0m\r\n');
      if (mounted) setState(() => _state = TermSessionState.error);
    }
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _outSub?.cancel();
    // 【持久化关键（2026-12-05）】
    //   持久化模式下**绝不 close**：pty 要活着，AI 和下次打开继续用同一条。
    //   只取消本页订阅；shell 进程与缓冲由 PersistentShell 单例持有。
    if (!_persistent) {
      widget.backend?.close();
    }
    super.dispose();
  }

  // ============================================================
  // 输入
  // ============================================================

  /// 快捷键条回调：把按键名映射成实际要发给 PTY 的字节。
  void _onExtraKey(String key, {required bool ctrl, required bool alt}) {
    final data = _keyToBytes(key, ctrl: ctrl, alt: alt);
    if (data != null) _write(data);
  }

  /// 键名 → 字节序列。对齐 Termux 的 keyCodes 表。
  String? _keyToBytes(String key, {required bool ctrl, required bool alt}) {
    // 控制键的 CSI 序列
    const map = <String, String>{
      'ESC': '\u001b',
      'TAB': '\t',
      'HOME': '\u001b[H',
      'END': '\u001b[F',
      'PGUP': '\u001b[5~',
      'PGDN': '\u001b[6~',
      'UP': '\u001b[A',
      'DOWN': '\u001b[B',
      'LEFT': '\u001b[D',
      'RIGHT': '\u001b[C',
      'DEL': '\u001b[3~',
      'BKSP': '\u007f',
      'ENTER': '\r',
    };
    if (map.containsKey(key)) return map[key];

    // 普通字符：/ 和 -
    if (key.length == 1) {
      if (ctrl) {
        // Ctrl+a..z = 0x01..0x1A
        final c = key.toLowerCase().codeUnitAt(0);
        if (c >= 0x61 && c <= 0x7a) {
          return String.fromCharCode(c - 0x60);
        }
      }
      if (alt) {
        return '\u001b$key';
      }
      return key;
    }
    return null;
  }

  void _onCtrlC() {
    if (_desktopPersistent) {
      PersistentDesktop.instance.interrupt();
    } else if (_persistent) {
      PersistentShell.instance.interrupt();
    } else {
      widget.backend?.interrupt();
    }
  }

  Future<void> _onResize(int cols, int rows) async {
    if (_desktopPersistent) {
      PersistentDesktop.instance.resize(cols, rows);
    } else if (_persistent) {
      PersistentShell.instance.resize(cols, rows);
    } else {
      await widget.backend?.resize(cols, rows);
    }
  }

  /// 用户主动重启常驻 shell（清掉卡死的程序/恢复干净环境）。
  Future<void> _restartShell() async {
    _clear();
    if (_desktopPersistent) {
      await PersistentDesktop.instance.restart();
      if (mounted) {
        _parser.feed('\r\n\u001b[32m[桌面终端已重启]\u001b[0m\r\n');
        _viewKey.currentState?.markDirty();
      }
      return;
    }
    final proot = _prootFromContext();
    final shared = proot?.sharedTerminal;
    if (proot == null || shared == null) return;
    await PersistentShell.instance.restart(shared);
    if (mounted) {
      _parser.feed('\r\n\u001b[32m[终端已重启]\u001b[0m\r\n');
      _viewKey.currentState?.markDirty();
    }
  }

  /// 用户直接输入一条命令发给常驻 shell。
  Future<void> _sendCommandDialog() async {
    final ctrl = TextEditingController();
    final cmd = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: TermColors.chromeAlt,
        title: const Text('发送命令到终端',
            style: TextStyle(color: TermColors.fg, fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(color: TermColors.fg, fontSize: 13),
          decoration: const InputDecoration(
            hintText: '例如：cd /root && ls -la',
            hintStyle: TextStyle(color: TermColors.hint),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消', style: TextStyle(color: TermColors.muted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('发送', style: TextStyle(color: TermColors.ok)),
          ),
        ],
      ),
    );
    if (cmd == null || cmd.trim().isEmpty) return;
    _write('$cmd\n');
    // 让输入框重新获得焦点，方便继续敲
    _viewKey.currentState?.markDirty();
  }

  // ============================================================
  // 顶栏操作
  // ============================================================

  void _zoomIn() {
    final next = TermTextSize.clamp(_fontSize + 2);
    if (next != _fontSize) setState(() => _fontSize = next);
  }

  void _zoomOut() {
    final next = TermTextSize.clamp(_fontSize - 2);
    if (next != _fontSize) setState(() => _fontSize = next);
  }

  void _copyAll() {
    final text = _screen.toPlainText();
    if (text.isEmpty) return;
    // 交给系统剪贴板
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制终端内容'), duration: Duration(seconds: 1)),
    );
  }

  void _clear() {
    _screen.clearAll();
    _parser.reset();
    _viewKey.currentState?.markDirty();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: TermColors.bg,
      appBar: _buildTopBar(),
      body: Column(
        children: [
          Expanded(
            child: TerminalView(
              key: _viewKey,
              screen: _screen,
              fontSize: _fontSize,
              onTap: () {
                // 点终端区域：让软键盘弹出（终端需要它输入）
                FocusScope.of(context).requestFocus(FocusNode());
              },
              onLongPress: _copyAll,
            ),
          ),
          ExtraKeysBar(
            onKey: _onExtraKey,
            onCtrlC: _onCtrlC,
            enabled: _state == TermSessionState.running,
          ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildTopBar() {
    return AppBar(
      backgroundColor: TermColors.chrome,
      foregroundColor: TermColors.fg,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      leading: widget.onBack == null
          ? null
          : IconButton(
              onPressed: widget.onBack,
              icon: const Icon(Icons.arrow_back, size: 20),
              color: TermColors.fg,
            ),
      titleSpacing: widget.onBack == null ? 16 : 0,
      title: Row(
        children: [
          _stateDot(),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: TermColors.fg,
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (widget.backend != null)
            Text(
              widget.backend!.id,
              style: const TextStyle(fontSize: 8, color: TermColors.muted),
            ),
        ],
      ),
      actions: [
        // 【用户控制终端：重启常驻 shell】
        if (_persistent)
          IconButton(
            onPressed: _restartShell,
            icon: const Icon(Icons.refresh, size: 18),
            color: TermColors.muted,
            tooltip: '重启终端（常驻 shell 重开）',
          ),
        // 【用户控制终端：直接发送一条命令】
        if (_persistent)
          IconButton(
            onPressed: _sendCommandDialog,
            icon: const Icon(Icons.send, size: 18),
            color: TermColors.muted,
            tooltip: '发送命令',
          ),
        IconButton(
          onPressed: _zoomOut,
          icon: const Icon(Icons.text_decrease, size: 18),
          color: TermColors.muted,
          tooltip: '缩小字号',
        ),
        Text(
          '$_fontSize',
          style: const TextStyle(fontSize: 11, color: TermColors.muted),
        ),
        IconButton(
          onPressed: _zoomIn,
          icon: const Icon(Icons.text_increase, size: 18),
          color: TermColors.muted,
          tooltip: '放大字号',
        ),
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_vert, size: 18),
          color: TermColors.chromeAlt,
          onSelected: (v) {
            switch (v) {
              case 'copy':
                _copyAll();
                break;
              case 'clear':
                _clear();
                break;
              case 'interrupt':
                widget.backend?.interrupt();
                break;
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(
              value: 'copy',
              child: Text('复制全部', style: TextStyle(color: TermColors.fg)),
            ),
            PopupMenuItem(
              value: 'clear',
              child: Text('清空屏幕', style: TextStyle(color: TermColors.fg)),
            ),
            PopupMenuItem(
              value: 'interrupt',
              child: Text('中断 (^C)', style: TextStyle(color: TermColors.danger)),
            ),
          ],
        ),
      ],
    );
  }

  /// 状态点：运行中绿、启动中黄、出错红。
  Widget _stateDot() {
    Color c;
    switch (_state) {
      case TermSessionState.running:
        c = TermColors.ok;
        break;
      case TermSessionState.starting:
        c = TermColors.muted;
        break;
      case TermSessionState.error:
        c = TermColors.danger;
        break;
      default:
        c = TermColors.hint;
    }
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(color: c, shape: BoxShape.circle),
    );
  }
}