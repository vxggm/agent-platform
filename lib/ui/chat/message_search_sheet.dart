// 消息搜索面板 —— 移植自 Operit2 ChatMessageLocatorPanel（精简版）。
//
// 【真源】
//   Operit2-2.0.0-preview.44/.../chat/components/ChatMessageLocatorPanel.dart（496 行）
//   + ChatMessageLocatorContent.dart（108 行，搜索算法本体）
//
// 【用途（按主人定案）】
//   手机端（compact）侧边跳转轨道隐藏，搜索消息从「+」菜单进入此面板。
//   宽屏（expanded）侧边轨道保留，这个面板同样可用。
//
// 【为什么用方案 C（先分页再跳）】
//   分页机制下窗口外的消息根本没挂载，拿不到真实高度。
//   Controller.revealMessage() 会逐页把窗口往前扩到包含目标，
//   让目标真正渲染出来，UI 再按返回的下标定位。
//
// 【和真源的功能差异（有意精简）】
//   · 去掉收藏标记 / 消息定位预览图 / 键盘导航
//     （依赖 Operit2 的 favorites 表与插件系统，我们没有）
//   · 保留：关键词搜索、命中片段高亮、发送者标识、点击跳转、
//     搜索防抖（输入时不每字符都全表扫描）
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../theme/theme_store.dart';
import 'chat_controller.dart';

/// 打开消息搜索面板。
Future<void> showMessageSearchSheet(
  BuildContext context, {
  required ChatController controller,
  /// 命中后回调：参数是目标消息在 visibleMessages 里的下标。
  required void Function(int index, String messageId) onJump,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _MessageSearchSheet(
      controller: controller,
      onJump: onJump,
    ),
  );
}

class _MessageSearchSheet extends StatefulWidget {
  const _MessageSearchSheet({
    required this.controller,
    required this.onJump,
  });

  final ChatController controller;
  final void Function(int index, String messageId) onJump;

  @override
  State<_MessageSearchSheet> createState() => _MessageSearchSheetState();
}

class _MessageSearchSheetState extends State<_MessageSearchSheet> {
  final _queryCtrl = TextEditingController();
  final _focus = FocusNode();

  List<ChatSearchHit> _hits = const [];
  bool _searching = false;
  String _lastQuery = '';

  /// 防抖定时器：输入时不要每个字符都全表扫描。
  ///
  /// 【为什么需要】
  ///   长会话几千条消息，normalize + indexOf 是 O(n)。
  ///   每敲一个字符扫一遍，输入框会明显卡顿。
  ///   200ms 防抖后，只在用户停手时扫一次。
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _queryCtrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      _runSearch(value);
    });
  }

  void _runSearch(String query) {
    final q = query.trim();
    if (q == _lastQuery) return;
    _lastQuery = q;
    if (q.isEmpty) {
      setState(() {
        _hits = const [];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    final hits = widget.controller.searchMessages(q);
    if (!mounted) return;
    setState(() {
      _hits = hits;
      _searching = false;
    });
  }

  /// 点击结果：调 controller 扩窗口，然后回调 UI 定位。
  void _jumpTo(ChatSearchHit hit) {
    final index = widget.controller.revealMessage(hit.messageId);
    if (index < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('这条消息已被删除或不在当前会话'),
          duration: Duration(milliseconds: 1400),
        ),
      );
      return;
    }
    Navigator.of(context).pop();
    // 等面板关闭动画结束再滚动，否则滚动会被模态层吞掉
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onJump(index, hit.messageId);
    });
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    return Container(
      // 与加号工具面板同款 85% 屏高，保持一致的「面板」观感
      height: h * 0.85,
      margin: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶把手
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 6),
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: AColors.line,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            // 搜索输入框
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: TextField(
                controller: _queryCtrl,
                focusNode: _focus,
                onChanged: _onQueryChanged,
                textInputAction: TextInputAction.search,
                onSubmitted: _runSearch,
                style: TextStyle(fontSize: 14.5, color: AColors.ink),
                decoration: InputDecoration(
                  hintText: '搜索消息内容…',
                  hintStyle: TextStyle(fontSize: 14, color: AColors.faint),
                  prefixIcon: Icon(
                    Icons.search,
                    size: 20,
                    color: AColors.muted,
                  ),
                  suffixIcon: _queryCtrl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: Icon(
                            Icons.close,
                            size: 18,
                            color: AColors.muted,
                          ),
                          onPressed: () {
                            _queryCtrl.clear();
                            _onQueryChanged('');
                          },
                        ),
                  filled: true,
                  fillColor: AColors.surfaceAlt,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            Divider(height: 1, color: AColors.lineSoft),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_queryCtrl.text.trim().isEmpty) {
      return _hint('输入关键词搜索本会话的消息');
    }
    if (_searching) {
      return const Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_hits.isEmpty) {
      return _hint('没有匹配的消息');
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: _hits.length,
      separatorBuilder: (_, __) =>
          Divider(height: 1, color: AColors.lineSoft, indent: 16, endIndent: 16),
      itemBuilder: (_, i) => _HitRow(
        hit: _hits[i],
        query: _lastQuery,
        onTap: () => _jumpTo(_hits[i]),
      ),
    );
  }

  Widget _hint(String text) {
    return Center(
      child: Text(
        text,
        style: TextStyle(fontSize: 13, color: AColors.muted),
      ),
    );
  }
}

/// 一条搜索结果行。
class _HitRow extends StatelessWidget {
  const _HitRow({
    required this.hit,
    required this.query,
    required this.onTap,
  });

  final ChatSearchHit hit;
  final String query;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 发送者标识
            Container(
              margin: const EdgeInsets.only(top: 1),
              padding:
                  const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: hit.isUser
                    ? AColors.accentSoft
                    : AColors.surfaceAlt,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                hit.isUser ? '我' : 'AI',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: hit.isUser ? AColors.accent : AColors.muted,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              // 命中词高亮
              child: _HighlightedText(
                text: hit.preview,
                query: query,
                baseStyle: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: AColors.inkSoft,
                ),
                highlightStyle: TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                  color: AColors.accent,
                  backgroundColor: AColors.accent.withValues(alpha: 0.12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 把命中词标黄（其余正常色）。
class _HighlightedText extends StatelessWidget {
  const _HighlightedText({
    required this.text,
    required this.query,
    required this.baseStyle,
    required this.highlightStyle,
  });

  final String text;
  final String query;
  final TextStyle baseStyle;
  final TextStyle highlightStyle;

  @override
  Widget build(BuildContext context) {
    final q = query.trim();
    if (q.isEmpty) {
      return Text(text, style: baseStyle, maxLines: 3,
          overflow: TextOverflow.ellipsis);
    }

    final lowerText = text.toLowerCase();
    final lowerQuery = q.toLowerCase();
    final spans = <TextSpan>[];
    var cursor = 0;

    while (cursor < text.length) {
      final idx = lowerText.indexOf(lowerQuery, cursor);
      if (idx < 0) {
        spans.add(TextSpan(text: text.substring(cursor)));
        break;
      }
      if (idx > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, idx)));
      }
      spans.add(TextSpan(
        text: text.substring(idx, idx + q.length),
        style: highlightStyle,
      ));
      cursor = idx + q.length;
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
    );
  }
}