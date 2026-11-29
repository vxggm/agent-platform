// ANSI 流式解析器。照搬 Android 侧 terminal/AnsiParser.kt。
//
// 【为什么是状态机，不是正则】
//   PTY 输出是**流式**的：一个 ESC 序列可能被网络/进程缓冲切成两半，
//   这一批的最后一个字符可能是下一批 CSI 的第 3 个字节。
//   所以必须逐字符驱动状态机，把「半截序列」留在 state 里等下一批。
//   用正则替换会直接漏掉跨批序列，表现为偶尔满屏乱码。
//
// 【状态】
//   GROUND  正常字符
//   ESC     收到 ESC，等下一字符决定是 CSI / OSC / STRING / 单字符
//   CSI     收到 ESC[，收集参数到最终字节 @-~
//   OSC     收到 ESC]，收集到 BEL 或 ST
//   STRING  DCS/SOS/PM/APC，收集到 ST 后丢弃
import 'ansi_screen.dart';
import 'term_palette.dart';

enum _State { ground, esc, csi, osc, string }

class AnsiParser {
  AnsiParser(this.screen);

  final AnsiScreen screen;

  /// 需要写回 PTY 的字节（设备状态查询 / 光标位置报告）。
  void Function(String)? onReply;

  _State _state = _State.ground;
  final StringBuffer _csi = StringBuffer();
  final StringBuffer _str = StringBuffer();
  final StringBuffer _inter = StringBuffer();

  /// 清空中间状态（重连 / 重置终端时调用）。
  void reset() {
    _state = _State.ground;
    _csi.clear();
    _str.clear();
    _inter.clear();
  }

  /// 喂入一批文本。
  void feed(String text) {
    for (var i = 0; i < text.length; i++) {
      _process(text[i]);
    }
  }

  void _process(String ch) {
    switch (_state) {
      case _State.ground:
        _ground(ch);
        break;
      case _State.esc:
        _escape(ch);
        break;
      case _State.csi:
        _csiChar(ch);
        break;
      case _State.osc:
        _oscChar(ch);
        break;
      case _State.string:
        _stringChar(ch);
        break;
    }
  }

  // ============================================================
  // GROUND
  // ============================================================
  void _ground(String ch) {
    switch (ch) {
      case '\u001b': // ESC
        _state = _State.esc;
        return;
      case '\u0007': // BEL
        screen.bell();
        return;
      case '\u0008': // BS
        screen.backspace();
        return;
      case '\u0009': // HT
        screen.tab();
        return;
      case '\n':
      case '\u000b':
      case '\u000c':
        screen.lineFeed();
        return;
      case '\r':
        screen.carriageReturn();
        return;
      case '\u000e':
      case '\u000f': // SO / SI 字符集切换，忽略
        return;
    }
    final code = ch.codeUnitAt(0);
    if (code < 0x20) {
      // 其他 C0 控制字符：丢弃
      return;
    }
    screen.putChar(ch);
  }

  // ============================================================
  // ESC
  // ============================================================
  void _escape(String ch) {
    _state = _State.ground;
    switch (ch) {
      case '[':
        _csi.clear();
        _inter.clear();
        _state = _State.csi;
        return;
      case ']':
        _str.clear();
        _state = _State.osc;
        return;
      case 'P':
      case 'X':
      case '^':
      case '_': // DCS / SOS / PM / APC
        _str.clear();
        _state = _State.string;
        return;
      case '7':
        screen.saveCursor();
        return;
      case '8':
        screen.restoreCursor();
        return;
      case 'D': // IND 索引（下移一行，滚屏）
        screen.lineFeed();
        return;
      case 'E': // NEL 下一行行首
        screen.carriageReturn();
        screen.lineFeed();
        return;
      case 'M': // RI 反向索引（上移一行）
        // 简化：光标上移一行，到顶则整屏下滚
        if (screen.cursorRow > 0) {
          screen.cursorUp(1);
        } else {
          screen.scrollDownScreen(1);
        }
        return;
      case 'H': // HTS 设置制表位
        return;
      case '=': // DECKPAM 应用键盘
      case '>': // DECKPNM 数字键盘
        return;
      case 'c': // RIS 完全重置
        screen.clearAll();
        screen.resetPen();
        return;
      case '(':
      case ')':
      case '#':
        // 字符集 / 字形切换：吃掉紧随的一个字符
        _state = _State.esc; // 借用一帧，下一字符被 _escape 再消费
        // 直接把状态置回 ground，让下一字符正常丢弃（原版也是忽略）
        _state = _State.ground;
        return;
      default:
        return;
    }
  }

  // ============================================================
  // CSI
  // ============================================================
  void _csiChar(String ch) {
    final code = ch.codeUnitAt(0);
    // 参数字节：0x30-0x3F（数字、; : < = > ?）
    if (code >= 0x30 && code <= 0x3f) {
      _csi.write(ch);
      return;
    }
    // 中间字节：0x20-0x2F
    if (code >= 0x20 && code <= 0x2f) {
      _inter.write(ch);
      return;
    }
    // 最终字节：0x40-0x7E
    if (code >= 0x40 && code <= 0x7e) {
      _state = _State.ground;
      _dispatchCsi(_csi.toString(), ch);
      return;
    }
    // 非法字符：放弃这个序列
    _state = _State.ground;
  }

  void _dispatchCsi(String rawParams, String finalByte) {
    // 去掉私有前缀字符（? < = >）后解析数字
    final priv = rawParams.isNotEmpty && '?<=>'.contains(rawParams[0]);
    final body = priv ? rawParams.substring(1) : rawParams;
    final params = body.isEmpty
        ? <int>[]
        : body
            .split(';')
            .map((e) => int.tryParse(e.trim()) ?? 0)
            .toList();

    int p(int i, int fallback) =>
        i < params.length && params[i] != 0 ? params[i] : fallback;

    switch (finalByte) {
      // ---- 光标移动 ----
      case 'A':
        screen.cursorUp(p(0, 1));
        return;
      case 'B':
        screen.cursorDown(p(0, 1));
        return;
      case 'C':
        screen.cursorForward(p(0, 1));
        return;
      case 'D':
        screen.cursorBack(p(0, 1));
        return;
      case 'E': // CNF 下移并回行首
        screen.cursorDown(p(0, 1));
        screen.cursorToColumn(0);
        return;
      case 'F': // CPL 上移并回行首
        screen.cursorUp(p(0, 1));
        screen.cursorToColumn(0);
        return;
      case 'G':
      case '`': // CHA / HPA 列定位
        screen.cursorToColumn(p(0, 1) - 1);
        return;
      case 'd': // VPA 行定位
        screen.cursorToRow(p(0, 1) - 1);
        return;
      case 'H':
      case 'f': // CUP / HVP
        screen.cursorTo(p(0, 1) - 1, p(1, 1) - 1);
        return;

      // ---- 擦除 / 插入删除 ----
      case 'J':
        screen.eraseInDisplay(params.isEmpty ? 0 : params[0]);
        return;
      case 'K':
        screen.eraseInLine(params.isEmpty ? 0 : params[0]);
        return;
      case '@':
        screen.insertChars(p(0, 1));
        return;
      case 'P':
        screen.deleteChars(p(0, 1));
        return;
      case 'L':
        screen.insertLines(p(0, 1));
        return;
      case 'M':
        screen.deleteLines(p(0, 1));
        return;
      case 'X': // ECH 擦除 n 个字符
        screen.eraseInLineChars(p(0, 1));
        return;

      // ---- 滚动 ----
      case 'S':
        screen.scrollUpScreen(p(0, 1));
        return;
      case 'T':
        screen.scrollDownScreen(p(0, 1));
        return;
      case 'r': // DECSTBM 滚动区
        screen.setScrollRegion(p(0, 1), p(1, screen.rows));
        return;

      // ---- SGR 颜色 / 属性 ----
      case 'm':
        _applySgr(params);
        return;

      // ---- 模式设置：忽略但吃掉 ----
      case 'h':
      case 'l':
      case 'n': // 设备状态查询
        if (finalByte == 'n') _replyDeviceStatus(params);
        return;
      case 'c': // DA 设备属性
        onReply?.call('\u001b[?6c');
        return;
      case 't': // 窗口操作：忽略
      case 's': // 保存光标（ANSI.SYS）
        screen.saveCursor();
        return;
      case 'u': // 恢复光标
        screen.restoreCursor();
        return;
      default:
        return;
    }
  }

  void _replyDeviceStatus(List<int> params) {
    final which = params.isEmpty ? 0 : params[0];
    if (which == 6) {
      // CPR：光标位置报告（1-based）
      final r = screen.cursorRow + 1;
      final c = screen.cursorCol + 1;
      onReply?.call('\u001b[$r;${c}R');
    }
  }

  /// SGR 全支持。参数为空等价于 [0]（重置）。
  void _applySgr(List<int> params) {
    if (params.isEmpty) {
      screen.resetPen();
      return;
    }
    var i = 0;
    while (i < params.length) {
      final v = params[i];
      switch (v) {
        case 0:
          screen.resetPen();
          break;
        case 1:
          screen.setPenAttr(TermAttr.bold, true);
          break;
        case 2:
          screen.setPenAttr(TermAttr.dim, true);
          break;
        case 3:
          screen.setPenAttr(TermAttr.italic, true);
          break;
        case 4:
          screen.setPenAttr(TermAttr.underline, true);
          break;
        case 5:
          screen.setPenAttr(TermAttr.blink, true);
          break;
        case 7:
          screen.setPenAttr(TermAttr.reverse, true);
          break;
        case 8:
          screen.setPenAttr(TermAttr.hidden, true);
          break;
        case 9:
          screen.setPenAttr(TermAttr.strike, true);
          break;
        case 22:
          screen.setPenAttr(TermAttr.bold, false);
          screen.setPenAttr(TermAttr.dim, false);
          break;
        case 23:
          screen.setPenAttr(TermAttr.italic, false);
          break;
        case 24:
          screen.setPenAttr(TermAttr.underline, false);
          break;
        case 25:
          screen.setPenAttr(TermAttr.blink, false);
          break;
        case 27:
          screen.setPenAttr(TermAttr.reverse, false);
          break;
        case 28:
          screen.setPenAttr(TermAttr.hidden, false);
          break;
        case 29:
          screen.setPenAttr(TermAttr.strike, false);
          break;
        case 39:
          screen.resetPenFg();
          break;
        case 49:
          screen.resetPenBg();
          break;

        // ---- 扩展色：38/48 ----
        case 38:
        case 48:
          final isFg = v == 38;
          if (i + 1 < params.length) {
            final mode = params[i + 1];
            if (mode == 5 && i + 2 < params.length) {
              // 256 色
              final idx = params[i + 2];
              if (isFg) {
                screen.setPenFgIndexed(idx);
              } else {
                screen.setPenBgIndexed(idx);
              }
              i += 3;
              continue;
            } else if (mode == 2 && i + 4 < params.length) {
              // 真彩色
              final r = params[i + 2];
              final g = params[i + 3];
              final b = params[i + 4];
              if (isFg) {
                screen.setPenFgRgb(r, g, b);
              } else {
                screen.setPenBgRgb(r, g, b);
              }
              i += 5;
              continue;
            }
          }
          break;

        default:
          // 30–37 前景 40–47 背景 90–97 亮前景 100–107 亮背景
          if (v >= 30 && v <= 37) {
            screen.setPenFg(TermPalette.ansi[v - 30]);
          } else if (v >= 40 && v <= 47) {
            screen.setPenBg(TermPalette.ansi[v - 40]);
          } else if (v >= 90 && v <= 97) {
            screen.setPenFg(TermPalette.ansi[v - 90 + 8]);
          } else if (v >= 100 && v <= 107) {
            screen.setPenBg(TermPalette.ansi[v - 100 + 8]);
          }
          break;
      }
      i++;
    }
  }

  // ============================================================
  // OSC
  // ============================================================
  void _oscChar(String ch) {
    // OSC 以 BEL 或 ESC\ (ST) 结束
    if (ch == '\u0007') {
      _finishOsc();
      return;
    }
    if (ch == '\u001b') {
      // 可能是 ST 的前半；转入 string 态直到收到 '\'
      _state = _State.string;
      return;
    }
    _str.write(ch);
  }

  void _finishOsc() {
    final s = _str.toString();
    _str.clear();
    _state = _State.ground;
    // OSC 0/1/2 = 窗口标题。这里只解析不落状态（标题交给上层 UI）。
    // 其余 OSC（颜色查询、超链接等）忽略。
    if (s.startsWith('0;') || s.startsWith('1;') || s.startsWith('2;')) {
      final title = s.substring(2);
      onTitle?.call(title);
    }
  }

  /// OSC 0/1/2 设置的窗口标题。
  void Function(String)? onTitle;

  // ============================================================
  // STRING（DCS / SOS / PM / APC，或 OSC 的 ST 尾巴）
  // ============================================================
  void _stringChar(String ch) {
    // ST = ESC \ 。这里已经在等 '\'
    if (ch == '\\') {
      _str.clear();
      _state = _State.ground;
      return;
    }
    _str.write(ch);
  }
}