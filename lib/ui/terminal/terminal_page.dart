// 终端页面（xterm.dart 版）。
//
// 【2026-12-06 渲染层换 xterm 库（TerminalStudio/xterm.dart，MIT）】
//   自绘三件套（AnsiScreen/AnsiParser/TerminalView）的问题：
//     · CustomPaint 无法被系统选区覆盖 → 用户无法选择复制
//     · ANSI 覆盖不全（我们只解析了常用序列）
//   xterm 库自带：完整 emulation + 选择复制 + 长按菜单 + 粘贴 + IME。
//
// 【接线】
//   pty 输出  → terminal.write()（xterm 自己解析 ANSI 并渲染）
//   用户键入  → terminal.onOutput → pty write
//   AI 命令   → pty write（和用户同一条 pty，UI 实时可见、^C 可中断）
//
// 【布局】不变：顶栏 + 终端正文 + 快捷键条。
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, FontLoader;
import 'package:xterm/xterm.dart' as xt;

import '../../agent/desktop_shell_executor.dart';
import '../../agent/persistent_shell.dart';
import '../../agent/proot_terminal.dart';
import '../../data/terminal_prefs.dart';
import 'extra_keys_bar.dart';
import 'term_colors.dart';
import '../../native/terminal_backend.dart';

class TerminalPage extends StatefulWidget {
  const TerminalPage({
    super.key,
    this.backend,
    this.proot,
    this.desktop,
    this.title = '终端',
    this.onBack,
  });

  /// 旧路径后端（无 agent 能力时的降级通道），可空。
  final TerminalBackend? backend;

  /// Android 执行器（调用方直接传入——ChatController 没注册 Provider，
  /// 页面内部拿不到，必须由 _openToolsSheet 喂进来）。
  final ProotTerminal? proot;

  /// 桌面执行器（同上）。
  final DesktopShellExecutor? desktop;
  final String title;
  final VoidCallback? onBack;

  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<TerminalPage> {
  /// xterm 终端核心（渲染 + ANSI 解析 + 选择复制都在它里面）。
  final xt.Terminal _terminal = xt.Terminal(maxLines: 5000);

  TermSessionState _state = TermSessionState.idle;
  StreamSubscription<dynamic>? _stateSub;
  StreamSubscription<String>? _ptyOutSub;

  /// 是否走持久化 shell（Android 用 proot pty / 桌面用常驻 bash 进程）。
  bool _persistent = false;

  /// 终端字号（顶栏可调；从设置读，默认 13——主人反馈 16 偏大）。
  int _fontSize = 13;

  /// 终端字体 family（从设置读，默认 monospace）。
  String _fontFamily = 'monospace';

  /// 桌面持久化标记（走 PersistentDesktop 而不是 PersistentShell）。
  bool _desktopPersistent = false;

  /// 【2026-12-09 多窗口】当前显示的会话 id（'main' = AI 主会话）。
  String _sessionId = 'main';

  @override
  void initState() {
    super.initState();

    // 【设置生效】读持久化的字号/字体（主人 2026-12-06：设置里的终端字号一直没用）。
    TerminalPrefs.loadFontSize().then((v) {
      if (mounted) setState(() => _fontSize = v);
    });
    TerminalPrefs.loadFontFamily().then((v) {
      if (mounted) {
        setState(() {
          // 三选项语义：
          //   fontDefault → 不设 fontFamily（xterm 内置等宽）
          //   fontSystem  → sans-serif（系统字体）
          //   imported:*  → 动态加载的字体文件
          _fontFamily = v;
        });
        if (v.startsWith(TerminalPrefs.fontImportedPrefix)) {
          // 导入字体：从磁盘读字节 + FontLoader 注册（跨平台）
          final name = v.substring(TerminalPrefs.fontImportedPrefix.length);
          TerminalPrefs.importedFontFile(name).then((f) {
            if (f == null || !mounted) return;
            final bytes = f.readAsBytesSync();
            final loader = FontLoader(v)
              ..addFont(Future.value(ByteData.view(bytes.buffer)));
            loader.load();
          });
        }
      }
    });

    // 【xterm 4.0】用户键入 → pty（Terminal.onOutput 是 Terminal 的属性）
    _terminal.onOutput = (output) => _ptyWrite(output);

    // 【持久化优先】执行器由调用方直接传入（构造参数）。
    if (widget.proot != null) {
      _persistent = true;
      _bindPersistent(widget.proot!);
    } else if (widget.desktop != null) {
      _persistent = true;
      _desktopPersistent = true;
      _bindDesktopPersistent();
    } else {
      // 旧路径（无 agent 能力 / Web）：backend 直连
      _bindLegacy();
    }
  }

  /// Android：绑定常驻 pty（共享终端——AI 和用户同一条）。
  void _bindPersistent(ProotTerminal proot) {
    final shell = PersistentShell.instance;
    // ① 回放历史（重开页面不空白）
    final hist = shell.snapshot;
    if (hist.isNotEmpty) _terminal.write(hist);
    // ② 实时流：pty 输出 → xterm
    _ptyOutSub = shell.outputStream.listen((chunk) {
      _terminal.write(chunk);
    });
    _stateSub = shell.stateStream.listen((s) {
      if (!mounted) return;
      setState(() => _state = switch (s) {
            ShellState.running => TermSessionState.running,
            ShellState.starting => TermSessionState.starting,
            ShellState.error => TermSessionState.error,
            ShellState.idle => TermSessionState.idle,
          });
    });
    // ③ 启动（幂等：AI 已起过就直接接管）
    setState(() => _state = TermSessionState.starting);
    proot.ensurePersistent(cols: 80, rows: 24).then((ok) {
      if (!mounted) return;
      setState(() => _state = ok ? TermSessionState.running : TermSessionState.error);
      if (!ok) {
        _terminal.write('\r\n\u001b[31m持久化终端启动失败（检查 rootfs 是否已安装）\u001b[0m\r\n');
      }
    });
  }

  /// 桌面：绑定常驻 shell。
  void _bindDesktopPersistent() {
    final pd = PersistentDesktop.instance;
    final hist = pd.snapshot;
    if (hist.isNotEmpty) _terminal.write(hist);
    _ptyOutSub = pd.outputStream.listen((chunk) {
      _terminal.write(chunk);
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
    pd.ensureStarted().then((ok) {
      if (!mounted) return;
      setState(() => _state = ok ? TermSessionState.running : TermSessionState.error);
      if (!ok) _terminal.write('\r\n\u001b[31m桌面常驻 shell 启动失败\u001b[0m\r\n');
    });
  }

  /// 旧路径：backend 直连（输出 → xterm，用户键入 → backend）。
  void _bindLegacy() {
    final b = widget.backend;
    if (b == null) {
      setState(() => _state = TermSessionState.error);
      _terminal.write('\r\n\u001b[31m终端不可用（未安装环境或平台不支持）\u001b[0m\r\n');
      return;
    }
    _ptyOutSub = b.outputStream.listen((chunk) {
      _terminal.write(chunk);
    });
    _stateSub = b.stateStream.listen((s) {
      if (mounted) setState(() => _state = s);
    });
    setState(() => _state = TermSessionState.starting);
    b.start(cols: 80, rows: 24).then((_) {
      if (mounted) setState(() => _state = TermSessionState.running);
    }).catchError((Object e) {
      if (!mounted) return;
      setState(() => _state = TermSessionState.error);
      _terminal.write('\r\n\u001b[31m启动失败：$e\u001b[0m\r\n');
    });
  }

  /// 统一写入口：用户按键 / AI 回复序列 → pty。
  void _ptyWrite(String data) {
    if (_desktopPersistent) {
      PersistentDesktop.instance.write(data);
    } else if (_persistent) {
      PersistentShell.instance.write(data);
    } else {
      widget.backend?.write(data);
    }
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _ptyOutSub?.cancel();
    // 【持久化关键】持久化模式下绝不 kill shell，只取消订阅。
    if (!_persistent && widget.backend != null) {
      widget.backend!.close();
    }
    super.dispose();
  }

  // ============================================================
  // 输入
  // ============================================================

  /// 快捷键条回调：键名 → 字节序列发进 pty。
  void _onExtraKey(String key, {required bool ctrl, required bool alt}) {
    final data = _keyToBytes(key, ctrl: ctrl, alt: alt);
    if (data != null) _ptyWrite(data);
  }

  String? _keyToBytes(String key, {required bool ctrl, required bool alt}) {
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
    if (key.length == 1) {
      if (ctrl) {
        final c = key.toLowerCase().codeUnitAt(0);
        if (c >= 0x61 && c <= 0x7a) return String.fromCharCode(c - 0x60);
      }
      if (alt) return '\u001b$key';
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

  // ============================================================
  // 顶栏操作
  // ============================================================

  /// 【2026-12-09 多窗口】列出所有会话（main 永远第一）。
  List<String> _sessionIds() {
    final ids = PersistentShell.instance.sessionIds.toList();
    if (!ids.contains('main')) ids.insert(0, 'main');
    ids.sort((a, b) {
      if (a == 'main') return -1;
      if (b == 'main') return 1;
      return a.compareTo(b);
    });
    return ids;
  }

  /// 新建会话：弹框取名 → proot.createWindow → 切过去。
  Future<void> _createSession() async {
    final proot = widget.proot;
    if (proot == null) {
      _termNotice('当前平台不支持多窗口（仅 Android proot）');
      return;
    }
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: TermColors.chromeAlt,
        title: const Text('新建终端窗口',
            style: TextStyle(color: TermColors.fg, fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(color: TermColors.fg, fontSize: 13),
          decoration: const InputDecoration(
            hintText: '窗口名，如 build1',
            hintStyle: TextStyle(color: TermColors.hint),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消', style: TextStyle(color: TermColors.muted))),
          TextButton(onPressed: () => Navigator.of(ctx).pop(ctrl.text),
              child: const Text('创建', style: TextStyle(color: TermColors.ok))),
        ],
      ),
    );
    final clean = (name ?? '').trim();
    if (clean.isEmpty || clean == 'main') return;
    await proot.createWindow(clean);
    _switchSession(clean);
  }

  /// 切换会话：switchSession 会自动清屏+回放该会话快照。
  void _switchSession(String id) {
    if (id == 'main' || PersistentShell.instance.sessionIds.contains(id)) {
      PersistentShell.instance.switchSession(id);
      setState(() => _sessionId = id);
    }
  }

  /// 关闭会话：main 不可关。
  void _closeSession(String id) {
    if (id == 'main') {
      _termNotice('main 是 AI 主会话，不能关闭');
      return;
    }
    PersistentShell.instance.closeSession(id);
    if (_sessionId == id) setState(() => _sessionId = 'main');
  }

  void _termNotice(String msg) {
    if (!mounted) return;
    _terminal.write('\r\n\u001b[33m$msg\u001b[0m\r\n');
  }

  Future<void> _restartShell() async {
    if (_desktopPersistent) {
      await PersistentDesktop.instance.restart();
      if (mounted) _terminal.write('\r\n\u001b[32m[桌面终端已重启]\u001b[0m\r\n');
      return;
    }
    final proot = widget.proot;
    final shared = proot?.sharedTerminal;
    if (proot == null || shared == null) return;
    await PersistentShell.instance.restart(shared);
    if (mounted) _terminal.write('\r\n\u001b[32m[终端已重启]\u001b[0m\r\n');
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
    _ptyWrite('$cmd\n');
  }

  void _copyAll() {
    // xterm 4.0：BufferLineColor 是 CircularBuffer，先 toList 再拼接
    final text = _terminal.buffer.lines.toList().join('\n');
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('已复制终端内容'), duration: Duration(seconds: 1)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: TermColors.bg,
      appBar: _buildTopBar(),
      body: Column(
        children: [
          Expanded(
            // 【xterm TerminalView】自带选择复制 / 长按菜单 / 粘贴 / IME。
            // 4.0 的用户输出回调挂在 Terminal.onOutput（不是 View 参数）。
            child: xt.TerminalView(
              _terminal,
              autofocus: true,
              // 【字号可调】顶栏 +/- 改这里的 fontSize。
              textStyle: xt.TerminalStyle(
                fontSize: _fontSize.toDouble(),
                // 三选项：fontDefault → 'monospace'（xterm 默认等宽，
                // 即“终端默认字体”）；fontSystem → sans-serif（系统）；
                // imported:* → 动态加载的字体 family。
                fontFamily: _fontFamily == TerminalPrefs.fontDefault
                    ? 'monospace'
                    : _fontFamily,
              ),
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
      toolbarHeight: 52,
      leading: widget.onBack == null
          ? null
          : _TermIconButton(
              icon: Icons.arrow_back,
              tooltip: '返回',
              onTap: widget.onBack!,
            ),
      titleSpacing: widget.onBack == null ? 16 : 4,
      title: Row(
        children: [
          _stateDot(),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: TermColors.fg,
              ),
            ),
          ),
        ],
      ),
      actions: [
        // 【2026-12-10 Q 风格重做】按钮统一圆角胶囊 + 规范间距，
        // 字号控制合并成一个 pill（− 13 +），不再让数字裸奔。
        if (_persistent) ...[
          _TermIconButton(
            icon: Icons.refresh,
            tooltip: '重启终端',
            onTap: _restartShell,
          ),
          _TermIconButton(
            icon: Icons.send_outlined,
            tooltip: '发送命令',
            onTap: _sendCommandDialog,
          ),
        ],
        if (_persistent && widget.proot != null)
          _TermIconButton(
            icon: Icons.tab_unselected,
            tooltip: '终端会话（当前：$_sessionId）',
            onTap: () => _showSessionMenu(),
          ),
        // 字号 pill
        _fontSizePill(),
        _TermIconButton(
          icon: Icons.more_horiz,
          tooltip: '更多',
          onTap: _showMoreMenu,
        ),
        const SizedBox(width: 6),
      ],
    );
  }

  /// 字号控制胶囊：− 数字 +，一整块圆角底，替换原来裸奔的三个控件。
  Widget _fontSizePill() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: TermColors.key,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _pillStep(Icons.remove, () {
            final next = _fontSize - 1;
            if (next >= TerminalPrefs.minFontSize) {
              setState(() => _fontSize = next);
              TerminalPrefs.saveFontSize(next);
            }
          }),
          SizedBox(
            width: 22,
            child: Text('$_fontSize',
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 11, color: TermColors.fg, fontWeight: FontWeight.w600)),
          ),
          _pillStep(Icons.add, () {
            final next = _fontSize + 1;
            if (next <= TerminalPrefs.maxFontSize) {
              setState(() => _fontSize = next);
              TerminalPrefs.saveFontSize(next);
            }
          }),
        ],
      ),
    );
  }

  Widget _pillStep(IconData icon, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(icon, size: 14, color: TermColors.muted),
        ),
      );

  /// 会话菜单（从锚点 icon 位置弹出）。
  void _showSessionMenu() {
    final ids = _sessionIds();
    showMenu<String>(
      context: context,
      color: TermColors.chromeAlt,
      position: RelativeRect.fromLTRB(
        MediaQuery.of(context).size.width - 200, 56, 8, 0),
      items: <PopupMenuEntry<String>>[
        const PopupMenuItem(
          value: '__new__',
          child: Row(children: [
            Icon(Icons.add, size: 16, color: TermColors.ok),
            SizedBox(width: 8),
            Text('新建窗口…', style: TextStyle(color: TermColors.fg)),
          ]),
        ),
        const PopupMenuDivider(),
        ...ids.map((id) => PopupMenuItem<String>(
              value: id,
              child: Row(children: [
                Icon(
                  id == _sessionId
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 15,
                  color: id == _sessionId ? TermColors.ok : TermColors.muted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(id,
                      style: TextStyle(
                          color: id == _sessionId
                              ? TermColors.ok
                              : TermColors.fg)),
                ),
                if (id != 'main')
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop('__close__$id'),
                    child: const Icon(Icons.close,
                        size: 16, color: TermColors.danger),
                  ),
              ]),
            )),
      ],
    ).then((v) {
      if (v == null) return;
      if (v == '__new__') {
        _createSession();
      } else if (v.startsWith('__close__')) {
        _closeSession(v.substring('__close__'.length));
      } else {
        _switchSession(v);
      }
    });
  }

  /// 更多菜单。
  void _showMoreMenu() {
    showMenu<String>(
      context: context,
      color: TermColors.chromeAlt,
      position: RelativeRect.fromLTRB(
        MediaQuery.of(context).size.width - 160, 56, 8, 0),
      items: const <PopupMenuEntry<String>>[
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
    ).then((v) {
      if (v == null) return;
      switch (v) {
        case 'copy':
          _copyAll();
        case 'clear':
          _terminal.buffer.clear();
        case 'interrupt':
          _onCtrlC();
      }
    });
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
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: c,
        shape: BoxShape.circle,
        boxShadow: [BoxShadow(color: c.withValues(alpha: 0.5), blurRadius: 6)],
      ),
    );
  }
}

/// 终端顶栏圆角胶囊按钮（Q 风格）——替换原生 IconButton 的扁平圆点触摸区。
/// 深色终端色板 + 圆角底，按下有缩放反馈，跟全局 Q 弹风格一致。
class _TermIconButton extends StatefulWidget {
  const _TermIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_TermIconButton> createState() => _TermIconButtonState();
}

class _TermIconButtonState extends State<_TermIconButton> {
  bool _pressed = false;
  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.9 : 1.0,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          child: Container(
            width: 34,
            height: 34,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: _pressed ? TermColors.keyActive.withValues(alpha: 0.35) : TermColors.key,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(widget.icon, size: 17, color: TermColors.fg),
          ),
        ),
      ),
    );
  }
}