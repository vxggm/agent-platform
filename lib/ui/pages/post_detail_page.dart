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
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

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
    this.forumRole = 0,
    this.onChanged,
  });

  final ForumApi api;
  final int postId;
  final VoidCallback? onBack;

  /// 是否登录（未登录时输入框禁用并提示去登录）。
  final bool canReply;

  /// 论坛身份：0 普通 / 1 版主 / 2 管理员（一代 myRole 的返回值）。
  ///
  /// 【为什么用 role 而不是「是不是管理员」布尔】
  ///   一代 ForumPage.kt:510 的判定是 `role >= 1` —— 版主和管理员
  ///   都能置顶/加精/删除。用布尔会把版主挡在外面。
  final int forumRole;

  /// 帖子发生变更后通知父层刷新列表。
  final VoidCallback? onChanged;

  bool get _isModerator => forumRole >= 1;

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

  /// 回帖附件（file_selector 全平台选择，Web 拿不到真实路径则提示不支持）。
  String? _replyAttachPath;
  String? _replyAttachName;

  Future<void> _pickReplyAttach() async {
    try {
      final f = await openFile();
      if (f == null) return;
      final p = f.path;
      if (p.isEmpty || p.startsWith('blob:') || p.startsWith('http')) {
        setState(() => _replyError = '当前平台无法以文件方式上传附件');
        return;
      }
      final file = File(p);
      if (!await file.exists()) {
        setState(() => _replyError = '读取所选文件失败');
        return;
      }
      if (await file.length() > 50 * 1048576) {
        setState(() => _replyError = '附件超过 50MB 上限');
        return;
      }
      setState(() {
        _replyAttachPath = p;
        _replyAttachName = f.name;
        _replyError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _replyError = '选择文件失败: $e');
    }
  }

  void _clearReplyAttach() {
    setState(() {
      _replyAttachPath = null;
      _replyAttachName = null;
    });
  }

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
      await widget.api.reply(
        postId: widget.postId,
        content: text,
        attachPath: _replyAttachPath,
        attachName: _replyAttachName,
      );
      if (!mounted) return;
      _replyCtrl.clear();
      _replyAttachPath = null;
      _replyAttachName = null;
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

  /// 执行一次管理操作，成功后重新拉详情并通知父层刷新。
  ///
  /// 【为什么要重新拉而不是本地改状态】
  ///   置顶/加精后后端会重排列表、更新 is_pinned 等字段。
  ///   本地改容易和后端不一致（比如同时有别处改了），
  ///   重拉一次最稳，代价是一个请求。
  Future<void> _moderate(Future<void> Function() op) async {
    try {
      await op();
      await _load();
      if (!mounted) return;
      widget.onChanged?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('操作成功')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_friendly(e))),
      );
    }
  }

  /// 删帖前二次确认（删除不可逆，一代也是弹确认框）。
  Future<void> _confirmDeletePost() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => QDialog(
        title: '删除帖子',
        message: '确定删除这个帖子？删除后无法恢复。',
        confirmText: '删除',
        danger: true,
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.deletePost(widget.postId);
      if (!mounted) return;
      widget.onChanged?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已删除')),
      );
      Navigator.of(context).maybePop();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_friendly(e))),
      );
    }
  }

  /// 管理操作小按钮（一代 SmallBtn 的等价物）。
  Widget _modBtn(String label, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ),
    );
  }

  /// 下载附件：走系统浏览器/下载器（一代 ForumPage.kt:662 同款行为）。
  ///
  /// 【为什么用 url_launcher 而不是 App 内下载】
  ///   系统下载器自己处理文件名、断点、通知栏 —— 不用重复造。
  ///   externalApplication 模式保证交给真正的浏览器而不是 App 内 WebView。
  Future<void> _downloadAttach(int id, String kind) async {
    final url = kind == 'post'
        ? widget.api.postDownloadUrl(id)
        : widget.api.replyDownloadUrl(id);
    try {
      final ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
      if (!mounted) return;
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有可用的浏览器/下载器')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('打开下载失败: $e')),
      );
    }
  }

  /// 附件展示条（点击下载，照一代 AttachChip：图标+名+大小+下载图标）。
  Widget _attachChip(int id, String kind, String name, String sizeText) {
    return GestureDetector(
      onTap: () => _downloadAttach(id, kind),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AColors.surfaceAlt,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(Icons.attach_file, size: 14, color: AColors.muted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: AColors.muted),
              ),
            ),
            if (sizeText.isNotEmpty)
              Text(sizeText,
                  style: TextStyle(fontSize: 11, color: AColors.faint)),
            const SizedBox(width: 6),
            Icon(Icons.download_outlined, size: 16, color: AColors.accent),
          ],
        ),
      ),
    );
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
                        if (p.authorAvatarUrl.isNotEmpty)
                           ClipOval(
                             child: Image.network(
                               p.authorAvatarUrl,
                               width: 18,
                               height: 18,
                               fit: BoxFit.cover,
                               errorBuilder: (_, __, ___) => Icon(
                                   Icons.person_outline,
                                   size: 13,
                                   color: AColors.faint),
                             ),
                           )
                         else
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
                      _attachChip(p.id, 'post', p.attachName, p.attachSizeText),
                    ],

                    // ---------------- 版主 / 管理员操作 ----------------
                    //
                    // 【判定条件照抄一代 ForumPage.kt:510 的 role >= 1】
                    //   版主和管理员都能操作，不是只有管理员。
                    //   按钮文案也照一代：已置顶时显示「取消置顶」。
                    if (widget._isModerator) ...[
                      const SizedBox(height: QSpace.md),
                      Divider(height: 1, color: AColors.lineSoft),
                      const SizedBox(height: QSpace.sm),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _modBtn(
                            p.pinned ? '取消置顶' : '置顶',
                            AColors.danger,
                            () => _moderate(
                              () => widget.api.pinPost(widget.postId, !p.pinned),
                            ),
                          ),
                          _modBtn(
                            p.essence ? '取消加精' : '加精',
                            AColors.warning,
                            () => _moderate(
                              () => widget.api
                                  .essencePost(widget.postId, !p.essence),
                            ),
                          ),
                          _modBtn(
                            '删除',
                            AColors.muted,
                            () => _confirmDeletePost(),
                          ),
                        ],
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
                                  clipBehavior: Clip.antiAlias,
                                  alignment: Alignment.center,
                                  child: r.authorAvatarUrl.isNotEmpty
                                      ? Image.network(
                                          r.authorAvatarUrl,
                                          width: 20,
                                          height: 20,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, __, ___) => Text(
                                            (r.author.isEmpty
                                                    ? '?'
                                                    : r.author.characters.first)
                                                .toUpperCase(),
                                            style: TextStyle(
                                                fontSize: 9,
                                                fontWeight: FontWeight.w700,
                                                color: AColors.accent),
                                          ),
                                        )
                                      : Text(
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
                          if (r.attachName.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            _attachChip(
                                r.id, 'reply', r.attachName, r.attachSizeText),
                          ],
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
              // 回形针：选回帖附件（一代 ReplyBar 同款入口）
              GestureDetector(
                onTap: disabled ? null : _pickReplyAttach,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(
                    _replyAttachPath != null
                        ? Icons.attach_file
                        : Icons.attach_file_outlined,
                    size: 20,
                    color: _replyAttachPath != null
                        ? AColors.accent
                        : AColors.muted,
                  ),
                ),
              ),
              Expanded(
                child: TextField(
                  controller: _replyCtrl,
                  enabled: !disabled,
                  minLines: 1,
                  maxLines: 4,
                  style: TextStyle(fontSize: 13.5, color: AColors.ink),
                  decoration: InputDecoration(
                    hintText: _replyAttachPath != null
                        ? '附件：${_replyAttachName ?? ''}'
                        : widget.canReply
                            ? '写点什么…'
                            : '登录后才能回复',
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