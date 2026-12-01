// 帖子详情页 —— 接 ForumApi.postDetail / reply（一代 ForumStore.kt:65 / 161）。
//
// 【一代的接口规格】
//   GET  /api/forum_list.php?scope=post&id=N
//        → data{post:{...}, replies:[{...}]}
//   POST /api/forum_action.php
//        {action:"reply", post_id, content, token}
//
// 【为什么详情要单独一页而不是弹层】
//   回复可能很多，弹层高度有限且不好滚动；一代也是独立 Activity。
import 'package:flutter/material.dart';

import '../../data/backend_api.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class PostDetailPage extends StatefulWidget {
  const PostDetailPage({
    super.key,
    required this.api,
    required this.postId,
    this.onBack,
    this.canReply = false,
  });

  final ForumApi api;
  final int postId;
  final VoidCallback? onBack;

  /// 是否登录（未登录时输入框禁用并提示去登录）。
  final bool canReply;

  @override
  State<PostDetailPage> createState() => _PostDetailPageState();
}

class _PostDetailPageState extends State<PostDetailPage> {
  ForumPost? _post;
  bool _loading = true;
  String? _error;

  final _replyCtrl = TextEditingController();
  bool _sending = false;
  String? _replyError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _replyCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await widget.api.postDetail(widget.postId);
      if (!mounted) return;
      setState(() {
        _post = p;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _friendly(e);
        _loading = false;
      });
    }
  }

  Future<void> _sendReply() async {
    final text = _replyCtrl.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _replyError = null;
    });
    try {
      await widget.api.reply(postId: widget.postId, content: text);
      if (!mounted) return;
      _replyCtrl.clear();
      // 回帖成功后重拉，拿到服务端结果（含楼层/时间）
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('回复成功')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _replyError = _friendly(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  static String _friendly(Object e) {
    if (e is ApiException) return e.message;
    final s = e.toString();
    if (s.contains('SocketException')) return '网络不通，检查连接后重试';
    if (s.contains('TimeoutException')) return '请求超时，请重试';
    return s;
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: _post?.title ?? '帖子',
      subtitle: _post == null ? null : '${_post!.replyCount} 条回复',
      onBack: widget.onBack ?? () => Navigator.of(context).maybePop(),
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? QEmpty(
                  icon: Icons.cloud_off_outlined,
                  text: _error!,
                  action: QButton(
                    label: '重试',
                    style: QButtonStyle.tonal,
                    onTap: _load,
                  ),
                )
              : _content(),
    );
  }

  Widget _content() {
    final p = _post!;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              QSpace.page,
              QSpace.sm,
              QSpace.page,
              QSpace.lg,
            ),
            children: [
              QCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (p.boardName.isNotEmpty) _tag(p.boardName),
                        if (p.pinned) _tag('置顶', danger: true),
                        if (p.essence) _tag('精华', success: true),
                      ],
                    ),
                    const SizedBox(height: QSpace.sm),
                    Text(
                      p.title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        height: 1.35,
                        color: AColors.ink,
                      ),
                    ),
                    const SizedBox(height: QSpace.sm),
                    Row(
                      children: [
                        Icon(Icons.person_outline,
                            size: 13, color: AColors.faint),
                        const SizedBox(width: 3),
                        Text(
                          p.author.isEmpty ? '匿名' : p.author,
                          style:
                              TextStyle(fontSize: 11, color: AColors.faint),
                        ),
                        const SizedBox(width: QSpace.md),
                        if (p.createdAt.isNotEmpty)
                          Text(
                            p.createdAt,
                            style: TextStyle(
                                fontSize: 11, color: AColors.faint),
                          ),
                        const Spacer(),
                        Icon(Icons.visibility_outlined,
                            size: 12, color: AColors.faint),
                        const SizedBox(width: 2),
                        Text(
                          '${p.viewCount}',
                          style:
                              TextStyle(fontSize: 11, color: AColors.faint),
                        ),
                      ],
                    ),
                    const SizedBox(height: QSpace.md),
                    Divider(height: 1, color: AColors.lineSoft),
                    const SizedBox(height: QSpace.md),
                    // 正文：一代是纯文本展示，不渲染 markdown
                    SelectableText(
                      p.content,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.6,
                        color: AColors.inkSoft,
                      ),
                    ),
                    if (p.attachName.isNotEmpty) ...[
                      const SizedBox(height: QSpace.md),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: AColors.surfaceAlt,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.attach_file,
                                size: 14, color: AColors.muted),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                p.attachName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12, color: AColors.muted),
                              ),
                            ),
                            if (p.attachSizeText.isNotEmpty)
                              Text(
                                p.attachSizeText,
                                style: TextStyle(
                                    fontSize: 11, color: AColors.faint),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: QSpace.lg),
              QSectionTitle('回复 ${p.replies.length}'),

              if (p.replies.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 30),
                  child: Center(
                    child: Text(
                      '还没有人回复',
                      style: TextStyle(fontSize: 12, color: AColors.faint),
                    ),
                  ),
                )
              else
                for (final r in p.replies)
                  Padding(
                    padding: const EdgeInsets.only(bottom: QSpace.sm),
                    child: QCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 20,
                                height: 20,
                                decoration: BoxDecoration(
                                  color: AColors.accentSoft,
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  (r.author.isEmpty
                                          ? '?'
                                          : r.author.characters.first)
                                      .toUpperCase(),
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.w700,
                                    color: AColors.accent,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                r.author.isEmpty ? '匿名' : r.author,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AColors.inkSoft,
                                ),
                              ),
                              const Spacer(),
                              if (r.createdAt.isNotEmpty)
                                Text(
                                  r.createdAt,
                                  style: TextStyle(
                                      fontSize: 10.5, color: AColors.faint),
                                ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          SelectableText(
                            r.content,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              color: AColors.inkSoft,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
            ],
          ),
        ),
        _replyBar(),
      ],
    );
  }

  Widget _replyBar() {
    final disabled = !widget.canReply || _sending;
    return Container(
      padding: EdgeInsets.fromLTRB(
        QSpace.page,
        QSpace.sm,
        QSpace.page,
        QSpace.sm + MediaQuery.of(context).padding.bottom,
      ),
      decoration: BoxDecoration(
        color: AColors.surface,
        border: Border(top: BorderSide(color: AColors.lineSoft)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_replyError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                _replyError!,
                style: TextStyle(fontSize: 11, color: AColors.danger),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _replyCtrl,
                  enabled: !disabled,
                  minLines: 1,
                  maxLines: 4,
                  style: TextStyle(fontSize: 13.5, color: AColors.ink),
                  decoration: InputDecoration(
                    hintText: widget.canReply ? '写点什么…' : '登录后才能回复',
                    isDense: true,
                    filled: true,
                    fillColor: AColors.surfaceAlt,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              QButton(
                label: _sending ? '发送中' : '回复',
                pill: true,
                loading: _sending,
                enabled: widget.canReply && !_sending,
                onTap: _sendReply,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _tag(String text, {bool danger = false, bool success = false}) {
    final color = danger
        ? AColors.danger
        : (success ? AColors.success : AColors.muted);
    final bg = danger
        ? AColors.dangerSoft
        : (success ? AColors.successSoft : AColors.surfaceAlt);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}