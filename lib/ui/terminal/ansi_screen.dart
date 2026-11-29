// 终端屏幕缓冲区 + ANSI 状态机。
// 照搬 Android 侧 terminal/AnsiScreen.kt + AnsiParser.kt 的完整语义。
//
// 【为什么要有自己的屏幕模型】
//   终端不是「一段带颜色的文本」。它是**二维网格 + 光标 + 滚动区**：
//     · printf 的 \r 要回到行首覆盖
//     · 进度条靠 \r + 重写同一行实现
//     · vim / htop 直接定位光标重绘
//   只当富文本追加就会满屏乱码。所以必须有真实的格模型。
//
// 【支持的控制序列】
//   C0：BEL BS HT LF VT FF CR SO SI ESC
//   ESC：7 8 = > D E H M ( ) # c
//   CSI：光标移动 / 擦除 / 插入删除 / SGR / 模式 / 滚动区 / 设备状态回报
//   OSC：窗口标题（0/1/2），其余忽略，BEL 或 ST 结束
//   DCS/SOS/PM/APC：消费到 ST 丢掉
//
// 【SGR 全支持】
//   0 重置 1 粗 2 暗 3 斜 4 下划线 5 闪烁 7 反显 8 隐藏 9 删除线
//   22/23/24/25/27/28/29 对应关闭
//   30–37 前景 40–47 背景 90–97 亮前景 100–107 亮背景
//   39/49 恢复默认
//   38/48;5;n → 256 色   38/48;2;r;g;b → 真彩色
import 'dart:ui' show Color;

import 'term_palette.dart';

class AnsiScreen {
  AnsiScreen({required this.cols, required this.rows}) {
    _grid = List.generate(rows, (_) => _blankRow());
  }

  int cols;
  int rows;

  late List<List<TermCell>> _grid;

  /// 当前画笔状态（SGR 累积）。
  Color? _penFg;
  Color? _penBg;
  int _penAttr = 0;

  int cursorRow = 0;
  int cursorCol = 0;

  // 保存/恢复光标（ESC 7 / ESC 8）
  int _savedRow = 0;
  int _savedCol = 0;

  // 滚动区（CSI r）
  int scrollTop = 0;
  int scrollBottom = -1; // -1 表示整屏

  /// 需要回报给 PTY 的字节（设备状态 / 光标位置查询）。
  void Function(String)? onReply;

  /// 脏标记：UI 层据此判断是否需要重绘。
  bool dirty = true;

  List<TermCell> _blankRow() =>
      List<TermCell>.generate(cols, (_) => const TermCell());

  List<List<TermCell>> get grid => _grid;

  int get effectiveScrollBottom => scrollBottom < 0 ? rows - 1 : scrollBottom;

  // ============================================================
  // 修改尺寸
  // ============================================================
  void resize(int newCols, int newRows) {
    if (newCols == cols && newRows == rows) return;
    final old = _grid;
    cols = newCols;
    rows = newRows;
    _grid = List.generate(rows, (r) {
      if (r < old.length) {
        final row = old[r];
        if (row.length >= cols) return row.sublist(0, cols);
        return <TermCell>[...row, ..._blankRow().sublist(row.length)];
      }
      return _blankRow();
    });
    cursorRow = cursorRow.clamp(0, rows - 1);
    cursorCol = cursorCol.clamp(0, cols - 1);
    dirty = true;
  }

  // ============================================================
  // 基本操作（对应 Kotlin AnsiScreen 的同名方法）
  // ============================================================

  void putChar(String ch) {
    final cp = ch.runes.first;
    final wide = isWideChar(cp);

    if (cursorCol >= cols) {
      carriageReturn();
      lineFeed();
    }
    if (cursorCol >= 0 && cursorRow >= 0 && cursorRow < rows) {
      _grid[cursorRow][cursorCol] = TermCell(
        char: ch,
        fg: _penFg,
        bg: _penBg,
        attr: _penAttr,
      );
      // 宽字符吃掉右边一格，用空串占位（绘制时跳过）
      if (wide && cursorCol + 1 < cols) {
        _grid[cursorRow][cursorCol + 1] = TermCell(
          char: '',
          fg: _penFg,
          bg: _penBg,
          attr: _penAttr,
        );
        cursorCol += 2;
      } else {
        cursorCol += 1;
      }
    }
    dirty = true;
  }

  void backspace() {
    if (cursorCol > 0) cursorCol--;
    dirty = true;
  }

  void tab() {
    final next = ((cursorCol ~/ 8) + 1) * 8;
    cursorCol = next.clamp(0, cols - 1);
    dirty = true;
  }

  void lineFeed() {
    final bottom = effectiveScrollBottom;
    if (cursorRow == bottom) {
      _scrollUp(1);
    } else if (cursorRow < rows - 1) {
      cursorRow++;
    }
    dirty = true;
  }

  void carriageReturn() {
    cursorCol = 0;
    dirty = true;
  }

  void bell() {
    // 原版只是响铃，无状态变化。
  }

  void saveCursor() {
    _savedRow = cursorRow;
    _savedCol = cursorCol;
  }

  void restoreCursor() {
    cursorRow = _savedRow.clamp(0, rows - 1);
    cursorCol = _savedCol.clamp(0, cols - 1);
    dirty = true;
  }

  void _scrollUp(int n) {
    final top = scrollTop.clamp(0, rows - 1);
    final bottom = effectiveScrollBottom.clamp(0, rows - 1);
    for (var k = 0; k < n; k++) {
      for (var r = top; r < bottom; r++) {
        _grid[r] = _grid[r + 1];
      }
      _grid[bottom] = _blankRow();
    }
    dirty = true;
  }

  void _scrollDown(int n) {
    final top = scrollTop.clamp(0, rows - 1);
    final bottom = effectiveScrollBottom.clamp(0, rows - 1);
    for (var k = 0; k < n; k++) {
      for (var r = bottom; r > top; r--) {
        _grid[r] = _grid[r - 1];
      }
      _grid[top] = _blankRow();
    }
    dirty = true;
  }

  // ============================================================
  // CSI 光标 / 擦除
  // ============================================================

  void cursorUp(int n) {
    final limit = cursorRow > scrollTop ? scrollTop : 0;
    cursorRow = (cursorRow - n).clamp(limit.clamp(0, rows - 1), rows - 1);
    dirty = true;
  }

  void cursorDown(int n) {
    final bottom = effectiveScrollBottom;
    cursorRow = (cursorRow + n).clamp(0, bottom);
    dirty = true;
  }

  void cursorForward(int n) {
    cursorCol = (cursorCol + n).clamp(0, cols - 1);
    dirty = true;
  }

  void cursorBack(int n) {
    cursorCol = (cursorCol - n).clamp(0, cols - 1);
    dirty = true;
  }

  void cursorTo(int row, int col) {
    cursorRow = row.clamp(0, rows - 1);
    cursorCol = col.clamp(0, cols - 1);
    dirty = true;
  }

  void cursorToColumn(int col) {
    cursorCol = col.clamp(0, cols - 1);
    dirty = true;
  }

  void cursorToRow(int row) {
    cursorRow = row.clamp(0, rows - 1);
    dirty = true;
  }

  /// CSI J：擦除显示。
  /// 0 = 光标到屏尾，1 = 屏首到光标，2 = 全屏
  void eraseInDisplay(int mode) {
    switch (mode) {
      case 0:
        _clearRowRange(cursorRow, cursorCol, cols);
        for (var r = cursorRow + 1; r < rows; r++) {
          _clearRow(r);
        }
        break;
      case 1:
        for (var r = 0; r < cursorRow; r++) {
          _clearRow(r);
        }
        _clearRowRange(cursorRow, 0, cursorCol + 1);
        break;
      case 2:
      case 3:
        for (var r = 0; r < rows; r++) {
          _clearRow(r);
        }
        break;
    }
    dirty = true;
  }

  /// CSI K：擦除行。
  /// 0 = 光标到行尾，1 = 行首到光标，2 = 整行
  void eraseInLine(int mode) {
    switch (mode) {
      case 0:
        _clearRowRange(cursorRow, cursorCol, cols);
        break;
      case 1:
        _clearRowRange(cursorRow, 0, cursorCol + 1);
        break;
      case 2:
        _clearRow(cursorRow);
        break;
    }
    dirty = true;
  }

  /// CSI X (ECH)：擦除光标起 n 个字符（不移动光标，也不动其余格子）。
  void eraseInLineChars(int n) {
    if (cursorRow < 0 || cursorRow >= rows) return;
    final end = (cursorCol + n).clamp(0, cols);
    for (var c = cursorCol; c < end; c++) {
      _grid[cursorRow][c] = TermCell(bg: _penBg);
    }
    dirty = true;
  }

  void _clearRow(int r) {
    if (r < 0 || r >= rows) return;
    _grid[r] = _blankRow();
  }

  void _clearRowRange(int r, int from, int to) {
    if (r < 0 || r >= rows) return;
    for (var c = from.clamp(0, cols); c < to.clamp(0, cols); c++) {
      _grid[r][c] = TermCell(bg: _penBg);
    }
  }

  /// CSI @：插入 n 个空白字符
  void insertChars(int n) {
    if (cursorRow < 0 || cursorRow >= rows) return;
    final row = _grid[cursorRow];
    final tail = row.sublist(cursorCol);
    final head = row.sublist(0, cursorCol);
    final inserted = List<TermCell>.generate(n, (_) => const TermCell());
    _grid[cursorRow] = <TermCell>[...head, ...inserted, ...tail].sublist(0, cols);
    dirty = true;
  }

  /// CSI P：删除 n 个字符
  void deleteChars(int n) {
    if (cursorRow < 0 || cursorRow >= rows) return;
    final row = _grid[cursorRow];
    final head = row.sublist(0, cursorCol.clamp(0, cols));
    final rest = row.sublist((cursorCol + n).clamp(0, cols));
    final pad = List<TermCell>.generate(cols, (_) => const TermCell());
    _grid[cursorRow] =
        <TermCell>[...head, ...rest, ...pad].sublist(0, cols);
    dirty = true;
  }

  /// CSI L：在光标行插入 n 行
  void insertLines(int n) {
    final bottom = effectiveScrollBottom;
    if (cursorRow < scrollTop || cursorRow > bottom) return;
    for (var k = 0; k < n; k++) {
      for (var r = bottom; r > cursorRow; r--) {
        _grid[r] = _grid[r - 1];
      }
      _grid[cursorRow] = _blankRow();
    }
    dirty = true;
  }

  /// CSI M：删除光标行开始 n 行
  void deleteLines(int n) {
    final bottom = effectiveScrollBottom;
    if (cursorRow < scrollTop || cursorRow > bottom) return;
    for (var k = 0; k < n; k++) {
      for (var r = cursorRow; r < bottom; r++) {
        _grid[r] = _grid[r + 1];
      }
      _grid[bottom] = _blankRow();
    }
    dirty = true;
  }

  /// CSI S / T：整屏上/下滚
  void scrollUpScreen(int n) => _scrollUp(n);
  void scrollDownScreen(int n) => _scrollDown(n);

  /// CSI r：设置滚动区（参数从 1 开始）
  void setScrollRegion(int top, int bottom) {
    final t = (top - 1).clamp(0, rows - 1);
    final b = (bottom <= 0 ? rows : bottom - 1).clamp(0, rows - 1);
    if (t < b) {
      scrollTop = t;
      scrollBottom = b;
      cursorTo(t, 0);
    }
    dirty = true;
  }

  // ============================================================
  // SGR 画笔
  // ============================================================

  void resetPen() {
    _penFg = null;
    _penBg = null;
    _penAttr = 0;
  }

  void setPenAttr(int attr, bool on) {
    if (on) {
      _penAttr |= attr;
    } else {
      _penAttr &= ~attr;
    }
  }

  void setPenFg(Color c) => _penFg = c;
  void setPenBg(Color c) => _penBg = c;

  void resetPenFg() => _penFg = null;
  void resetPenBg() => _penBg = null;

  /// 便捷：按 256 色索引设前景/背景。
  void setPenFgIndexed(int i) => _penFg = TermPalette.indexed(i);
  void setPenBgIndexed(int i) => _penBg = TermPalette.indexed(i);

  /// 便捷：真彩色。
  void setPenFgRgb(int r, int g, int b) => _penFg = TermPalette.rgb(r, g, b);
  void setPenBgRgb(int r, int g, int b) => _penBg = TermPalette.rgb(r, g, b);

  // ============================================================
  // 全屏清空 / 重置
  // ============================================================

  void clearAll() {
    for (var r = 0; r < rows; r++) {
      _clearRow(r);
    }
    cursorRow = 0;
    cursorCol = 0;
    resetPen();
    scrollTop = 0;
    scrollBottom = -1;
    dirty = true;
  }

  /// 取纯文本（用于「复制全部」/ 搜索）。
  String toPlainText() {
    final sb = StringBuffer();
    for (var r = 0; r < rows; r++) {
      final line = StringBuffer();
      for (final cell in _grid[r]) {
        line.write(cell.char.isEmpty ? '' : cell.char);
      }
      // 去掉行尾空白，避免复制出一堆空格
      sb.writeln(line.toString().replaceAll(RegExp(r'\s+$'), ''));
    }
    return sb.toString().replaceAll(RegExp(r'\n+$'), '');
  }
}