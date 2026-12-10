// 终端底部快捷键条。照搬 Android 侧 terminal/ExtraKeysView.kt
// （源头 Termux termux-shared/.../ExtraKeysView.java + TerminalExtraKeys.java）。
//
// 【必须一模一样的部分】——主人要求「完全依照参考源码」：
//   1. 按键矩阵 2 行 × 7 列，顺序不能改：
//        row0: ESC  /    -    HOME  UP   END  PGUP
//        row1: TAB  CTRL ALT  LEFT  DOWN RIGHT PGDN
//   2. 显示文本映射（EXTRA_KEY_DISPLAY_MAPS 的 default 风格）：
//        LEFT→← RIGHT→→ UP→↑ DOWN→↓ TAB→↹ HOME→⇱ END→⇲
//        PGUP→⇑ PGDN→⇓ ENTER→↲ BKSP→⌫ DEL→⌦
//        CTRL / ALT / ESC 保持原文（不换符号）
//   3. CTRL / ALT 是「特殊键」：点一下激活（文字变 term_key_active 色），
//      下一次普通按键用完**自动复位**（Termux 的 autoSetInActive=true）。
//   4. 单行高度 37.5dp（ExtraKeysView.HEIGHT_DP），横向按 weight 均分。
//   5. 其余键（/ - ）走 inputCodePoint，不产生 KeyEvent。
//
// 【Ctrl+C 特例】
//   Termux 原版没有独立 ^C 按钮，是 CTRL + c 组合。
//   我们的需求是「用 ^C 打断 AI」，所以当 ctrlDown 且输入的是 c/C 时，
//   回调 onCtrlC 而不是发给终端 —— 这是 Android 侧已有的定制，照搬。
import 'package:flutter/material.dart';

import 'term_colors.dart';

/// 按键定义。
class TermKey {
  const TermKey(this.id, {this.isSpecial = false, this.repetitive = false});

  /// 原始键名（矩阵里的字符串）。
  final String id;

  /// CTRL / ALT 这类激活型特殊键。
  final bool isSpecial;

  /// 长按连发的键（原版 PRIMARY_REPETITIVE_KEYS）。
  final bool repetitive;
}

/// 按键矩阵，与 Kotlin 侧 matrix 完全一致。
const List<List<String>> kExtraKeyMatrix = <List<String>>[
  <String>['ESC', '/', '-', 'HOME', 'UP', 'END', 'PGUP'],
  <String>['TAB', 'CTRL', 'ALT', 'LEFT', 'DOWN', 'RIGHT', 'PGDN'],
];

/// 显示文本映射，与 Kotlin 侧 display 完全一致。
const Map<String, String> kExtraKeyDisplay = <String, String>{
  'LEFT': '←',
  'RIGHT': '→',
  'UP': '↑',
  'DOWN': '↓',
  'ENTER': '↲',
  'TAB': '↹',
  'BKSP': '⌫',
  'DEL': '⌦',
  'HOME': '⇱',
  'END': '⇲',
  'PGUP': '⇑',
  'PGDN': '⇓',
  'CTRL': 'CTRL',
  'ALT': 'ALT',
  'ESC': 'ESC',
};

/// 长按连发的键（原版 PRIMARY_REPETITIVE_KEYS）。
const Set<String> kRepetitiveKeys = <String>{
  'UP',
  'DOWN',
  'LEFT',
  'RIGHT',
  'BKSP',
  'DEL',
  'PGUP',
  'PGDN',
};

/// 按键事件回调。UI 层只负责「按了哪个键 + 当前 ctrl/alt 状态」，
/// 具体怎么发给 PTY 由 native 层实现（各平台不同）。
typedef OnExtraKey = void Function(
  String key, {
  required bool ctrl,
  required bool alt,
});

/// 终端快捷键条。
class ExtraKeysBar extends StatefulWidget {
  const ExtraKeysBar({
    super.key,
    required this.onKey,
    this.onCtrlC,
    this.enabled = true,
  });

  /// 普通按键回调。ctrl / alt 是点击那一刻的状态，
  /// 调用方处理完后本组件会自动把它们复位。
  final OnExtraKey onKey;

  /// CTRL 激活时输入 c / C 触发（用于打断 AI 命令）。
  final VoidCallback? onCtrlC;

  final bool enabled;

  @override
  State<ExtraKeysBar> createState() => _ExtraKeysBarState();
}

class _ExtraKeysBarState extends State<ExtraKeysBar> {
  bool _ctrl = false;
  bool _alt = false;

  void _toggleCtrl() {
    setState(() => _ctrl = !_ctrl);
    // 原版 toggleSpecial 只有这一个副作用：切颜色。状态由本组件持有。
  }

  void _toggleAlt() {
    setState(() => _alt = !_alt);
  }

  /// 普通键按下：先发事件，再把 ctrl/alt 复位（autoSetInActive=true）。
  void _press(String key) {
    if (!widget.enabled) return;

    // Ctrl+C 特例：ctrl 激活时按 c/C → 走 onCtrlC
    if (_ctrl && (key == 'c' || key == 'C')) {
      widget.onCtrlC?.call();
      _resetSpecial();
      return;
    }

    widget.onKey(key, ctrl: _ctrl, alt: _alt);
    _resetSpecial();
  }

  /// 原版 readSpecialButton(autoSetInActive=true)：用完复位。
  void _resetSpecial() {
    if (_ctrl || _alt) {
      setState(() {
        _ctrl = false;
        _alt = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: TermColors.chrome,
      padding: const EdgeInsets.fromLTRB(6, 5, 6, 7),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 顶部分隔线（改成柔和的渐变感细线）
          Container(
            height: 1,
            color: TermColors.key.withValues(alpha: 0.7),
          ),
          const SizedBox(height: 4),
          for (final row in kExtraKeyMatrix)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SizedBox(
                height: TermMetrics.extraKeyHeight - 5,
                child: Row(
                  children: [
                    for (final key in row)
                      Expanded(child: _keyButton(key)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _keyButton(String key) {
    final isCtrl = key == 'CTRL';
    final isAlt = key == 'ALT';
    final active = (isCtrl && _ctrl) || (isAlt && _alt);

    final label = kExtraKeyDisplay[key] ?? key;
    final color = active ? TermColors.keyActive : TermColors.keyText;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          // 触感反馈：原版是 HapticFeedbackConstants.KEYBOARD_TAP
          Feedback.forTap(context);
          if (isCtrl) {
            _toggleCtrl();
          } else if (isAlt) {
            _toggleAlt();
          } else {
            _press(key);
          }
        },
        onLongPress: kRepetitiveKeys.contains(key) ? () => _press(key) : null,
        child: Container(
          decoration: BoxDecoration(
            color: active
                ? TermColors.keyActive.withValues(alpha: 0.8)
                : TermColors.key.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(8),
            border: active
                ? Border.all(color: TermColors.keyActive, width: 1)
                : null,
          ),
          child: Center(
            child: Text(
              label,
              // 原版 isAllCaps = true；中英混排时对符号无影响，对 ctrl/alt 已是大写
              style: TextStyle(
                fontSize: 11,
                height: 1,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? Colors.white : color,
              ),
            ),
          ),
        ),
      ),
    );
  }
}