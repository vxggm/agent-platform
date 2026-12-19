// AI 选项询问 UI（对应一代 ask_user 工具）。
// 弹一个漂亮的选项卡片，用户单选/多选后返回 JSON 字符串作为 tool result。
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

/// 弹出询问卡片，返回 JSON：{"answer":"选项"} 或 {"answers":["选项1","选项2"]}
/// 用户取消返回 {"answer":"用户取消了询问"}。
Future<String> showAskUserSheet(
  BuildContext context, {
  required String question,
  required List<String> options,
  bool multiple = false,
}) async {
  final selected = await showModalBottomSheet<List<String>>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => _AskUserSheet(
      question: question,
      options: options,
      multiple: multiple,
    ),
  );
  if (selected == null || selected.isEmpty) {
    return jsonEncode({'answer': '用户取消了询问'});
  }
  if (multiple) return jsonEncode({'answers': selected});
  return jsonEncode({'answer': selected.first});
}

class _AskUserSheet extends StatefulWidget {
  const _AskUserSheet({
    required this.question,
    required this.options,
    required this.multiple,
  });
  final String question;
  final List<String> options;
  final bool multiple;

  @override
  State<_AskUserSheet> createState() => _AskUserSheetState();
}

class _AskUserSheetState extends State<_AskUserSheet> {
  final Set<String> _sel = {};

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 12, right: 12,
        bottom: MediaQuery.of(context).padding.bottom + 12,
      ),
      child: Material(
        color: AColors.surface,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部拖拽条
              Center(
                child: Container(
                  width: 36, height: 4,
                  decoration: BoxDecoration(
                    color: AColors.line,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 32, height: 32,
                    decoration: BoxDecoration(
                      color: AColors.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.question_mark_rounded,
                        size: 18, color: AColors.accent),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('AI 需要你的选择',
                        style: TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600,
                          color: AColors.ink)),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(widget.question,
                  style: TextStyle(
                    fontSize: 14, height: 1.5, color: AColors.inkSoft)),
              if (widget.multiple)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('可多选',
                      style: TextStyle(fontSize: 11, color: AColors.faint)),
                ),
              const SizedBox(height: 14),
              ...widget.options.map((o) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: InkWell(
                  onTap: () => setState(() {
                    if (widget.multiple) {
                      if (_sel.contains(o)) _sel.remove(o); else _sel.add(o);
                    } else {
                      _sel
                        ..clear()
                        ..add(o);
                    }
                  }),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: _sel.contains(o)
                          ? AColors.accent.withValues(alpha: 0.10)
                          : AColors.surfaceAlt,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _sel.contains(o)
                            ? AColors.accent
                            : AColors.line.withValues(alpha: 0.5),
                        width: _sel.contains(o) ? 1.5 : 1,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          widget.multiple
                              ? (_sel.contains(o)
                                  ? Icons.check_box
                                  : Icons.check_box_outline_blank)
                              : (_sel.contains(o)
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked),
                          size: 18,
                          color: _sel.contains(o)
                              ? AColors.accent
                              : AColors.muted,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(o,
                              style: TextStyle(
                                fontSize: 13.5,
                                color: _sel.contains(o)
                                    ? AColors.accent
                                    : AColors.ink,
                                fontWeight: _sel.contains(o)
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                              )),
                        ),
                      ],
                    ),
                  ),
                ),
              )),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(null),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: _sel.isEmpty
                          ? null
                          : () => Navigator.of(context).pop(_sel.toList()),
                      child: const Text('确定'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}