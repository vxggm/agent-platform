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

import '../../native/terminal_backend.dart';
import 'ansi_parser.dart';
import 'ansi_screen.dart';
import 'extra_keys_bar.dart';
import 'term_colors.dart';
import 'terminal_view.dart';

class TerminalPage extends StatefulWidget {
  const TerminalPage({
    super.key,
    required this.backend,
    this.title = '终端',
    this.onBack,
  });

  final TerminalBackend backend;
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
  StreamSubscription<TermSessionState>? _stateSub;
  StreamSubscription<String>? _outSub;

  /// 原始输出累积（用于「复制全部」）。
  final StringBuffer _rawLog = StringBuffer();

  @override
  void initState() {
    super.initState();
    _parser.onReply = (reply) {
      // 设备状态查询 / CPR 回报：写回 PTY
      widget.backend.write(reply);
    };
    _parser.onTitle = (title) {
      // OSC 标题：只打印到调试，不改 App 标题（避免被程序乱改）
    };

    _stateSub = widget.backend.stateStream.listen((s) {
      if (mounted) setState(() => _state = s);
    });

    _outSub = widget.backend.outputStream.listen((chunk) {
      _rawLog.write(chunk);
      _parser.feed(chunk);
      _viewKey.currentState?.markDirty();
    });

    _bootstrap();
  }

  Future<void> _bootstrap() async {
    setState(() => _state = TermSessionState.starting);
    try {
      await widget.backend.start(cols: 80, rows: 24);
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
    widget.backend.close();
    super.dispose();
  }

  // ============================================================
  // 输入
  // ============================================================

  /// 快捷键条回调：把按键名映射成实际要发给 PTY 的字节。
  void _onExtraKey(String key, {required bool ctrl, required bool alt}) {
    final data = _keyToBytes(key, ctrl: ctrl, alt: alt);
    if (data != null) widget.backend.write(data);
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
    widget.backend.interrupt();
  }

  Future<void> _onResize(int cols, int rows) async {
    await widget.backend.resize(cols, rows);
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
          Text(
            widget.backend.id,
            style: const TextStyle(fontSize: 8, color: TermColors.muted),
          ),
        ],
      ),
      actions: [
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
                widget.backend.interrupt();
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