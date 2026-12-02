// 流式光标 —— 照一代 MarkdownView.kt:304 的 "▍" 闪烁光标。
//
// 【一代真值】MarkdownView(text, streaming) 在最后一个块后面挂
//   `Text("▍", color = ChatAccent, fontSize = 15.sp, modifier = Modifier.blink(true))`
//   —— 正文末尾跟着一个闪烁的竖块光标，这才是「丝滑感」的来源。
//
// 【为什么不是打字机】
//   一代没有逐字动画：SSE chunk 本身就是增量文本，Markdown 重渲染天然
//   就是「字往外冒」。缺的是**末尾光标** —— 没有它，字符蹦出来显得
//   生硬；有了它，视觉焦点被吸附在输出点，观感就是「丝滑流出」。
//
// 【与二代 BreathingDots 的关系】
//   BreathingDots（三个呼吸点）用在**没有任何正文输出时**（思考阶段）；
//   一旦正文开始流（cleanText 非空），就该换成光标 —— 这正是一代的
//   分界：MarkdownView 只在有内容时渲染，光标挂在最后一个块后。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

class StreamCursor extends StatefulWidget {
  const StreamCursor({super.key, this.fontSize = 15});

  final double fontSize;

  @override
  State<StreamCursor> createState() => _StreamCursorState();
}

class _StreamCursorState extends State<StreamCursor>
    with SingleTickerProviderStateMixin {
  // 一代 blink：tween(560) Reverse，alpha 0.35 ↔ 1.0
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
    lowerBound: 0.35,
    upperBound: 1.0,
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) => Opacity(
        opacity: _c.value,
        child: Text(
          '▍',
          style: TextStyle(
            color: AColors.accent,
            fontSize: widget.fontSize,
            height: 1.0,
          ),
        ),
      ),
    );
  }
}