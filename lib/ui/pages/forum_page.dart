// 论坛页（FORUM）。帖子流 + 分类胶囊 + 发帖按钮。
//
// 【结构】
//   1. 分类胶囊（全部 / 公告 / 教程 / 求助 / 闲聊）
//   2. 帖子卡片：标题 + 摘要 + 作者头像 + 回复数 + 时间
//   3. 右下角悬浮发帖按钮（Q 弹，按下缩到 0.9）
//   4. 空态 / 加载 / 错误
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class ForumTopic {
  const ForumTopic({
    required this.id,
    required this.title,
    this.excerpt,
    this.author,
    this.category = '闲聊',
    this.replies = 0,
    this.views = 0,
    this.timeLabel,
    this.pinned = false,
    this.solved = false,
  });

  final String id;
  final String title;
  final String? excerpt;
  final String? author;
  final String category;
  final int replies;
  final int views;
  final String? timeLabel;
  final bool pinned;
  final bool solved;
}

class ForumPage extends StatefulWidget {
  const ForumPage({
    super.key,
    this.onBack,
    this.topics = const [],
    this.onOpenTopic,
    this.onCreateTopic,
    this.onRefresh,
    this.loading = false,
    this.errorText,
    this.onRetry,
  });

  final VoidCallback? onBack;
  final List<ForumTopic> topics;
  final ValueChanged<ForumTopic>? onOpenTopic;
  final VoidCallback? onCreateTopic;
  final VoidCallback? onRefresh;
  final bool loading;
  final String? errorText;
  final VoidCallback? onRetry;

  @override
  State<ForumPage> createState() => _ForumPageState();
}

class _ForumPageState extends State<ForumPage> {
  int _category = 0;

  static const _categories = <String>['全部', '公告', '教程', '求助', '闲聊'];

  List<ForumTopic> get _filtered {
    final list = widget.topics
        .where((t) => _category == 0 || t.category == _categories[_category])
        .toList();
    // 置顶永远在前
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return 0;
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return QScaffold(
      title: '论坛',
      subtitle: '${widget.topics.length} 个帖子',
      onBack: widget.onBack,
      actions: [
        QIconButton(
          icon: Icons.refresh,
          onTap: widget.onRefresh ?? widget.onRetry,
          background: Colors.transparent,
          size: 36,
          iconSize: 18,
        ),
      ],
      floatingAction: FloatingActionButton(
        onPressed: widget.onCreateTopic,
        backgroundColor: AColors.accent,
        foregroundColor: Colors.white,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(QRadius.button),
        ),
        child: const Icon(Icons.edit_outlined, size: 22),
      ),
      child: Column(
        children: [
          _categoryRow(),
          const SizedBox(height: QSpace.sm),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _categoryRow() {
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
        itemCount: _categories.length,
        separatorBuilder: (_, __) => const SizedBox(width: QSpace.sm),
        itemBuilder: (_, i) {
          final selected = i == _category;
          return GestureDetector(
            onTap: () => setState(() => _category = i),
            child: AnimatedContainer(
              duration: QDur.expand,
              curve: QCurves.expand,
              padding: const EdgeInsets.symmetric(
                horizontal: QSpace.lg,
                vertical: QSpace.sm,
              ),
              decoration: BoxDecoration(
                color: selected ? AColors.accent : AColors.surface,
                borderRadius: BorderRadius.circular(QRadius.pill),
                border: Border.all(
                  color: selected ? AColors.accent : AColors.lineSoft,
                  width: 1,
                ),
              ),
              child: Text(
                _categories[i],
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? Colors.white : AColors.muted,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _body() {
    if (widget.loading) {
      return Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AColors.accent,
          ),
        ),
      );
    }
    if (widget.errorText != null) {
      return QEmpty(
        icon: Icons.cloud_off_outlined,
        text: widget.errorText!,
        action: QButton(
          label: '重试',
          style: QButtonStyle.tonal,
          onTap: widget.onRetry,
        ),
      );
    }
    final items = _filtered;
    if (items.isEmpty) {
      return const QEmpty(
        icon: Icons.forum_outlined,
        text: '这个分类还没有帖子\n点右下角发第一条',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
        QSpace.page,
        0,
        QSpace.page,
        96, // 给悬浮按钮留位置
      ),
      itemCount: items.length,
      itemBuilder: (_, i) => QStaggeredIn(
        index: i,
        child: Padding(
          padding: const EdgeInsets.only(bottom: QSpace.sm),
          child: _topicCard(items[i]),
        ),
      ),
    );
  }

  Widget _topicCard(ForumTopic t) {
    return QCard(
      padding: EdgeInsets.zero,
      radius: QRadius.card,
      shadow: false,
      onTap: () => widget.onOpenTopic?.call(t),
      child: Padding(
        padding: const EdgeInsets.all(QSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 标题行：置顶标签 + 标题 + 已解决
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (t.pinned)
                  Container(
                    margin: const EdgeInsets.only(right: QSpace.sm, top: 1),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: AColors.dangerSoft,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '置顶',
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                        color: AColors.danger,
                      ),
                    ),
                  ),
                Expanded(
                  child: Text(
                    t.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                      color: AColors.ink,
                    ),
                  ),
                ),
                if (t.solved)
                  Padding(
                    padding: const EdgeInsets.only(left: QSpace.xs),
                    child: Icon(
                      Icons.check_circle,
                      size: 15,
                      color: AColors.success,
                    ),
                  ),
              ],
            ),
            if (t.excerpt != null) ...[
              const SizedBox(height: QSpace.xs),
              Text(
                t.excerpt!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: AColors.muted,
                ),
              ),
            ],
            const SizedBox(height: QSpace.md),
            // 元信息行
            Row(
              children: [
                Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: AColors.accentSoft,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    (t.author ?? '?').characters.first.toUpperCase(),
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: AColors.accent,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    t.author ?? '匿名',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: AColors.muted),
                  ),
                ),
                const SizedBox(width: QSpace.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: AColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    t.category,
                    style: TextStyle(fontSize: 9.5, color: AColors.muted),
                  ),
                ),
                const Spacer(),
                Icon(
                  Icons.chat_bubble_outline,
                  size: 12,
                  color: AColors.faint,
                ),
                const SizedBox(width: 2),
                Text(
                  '${t.replies}',
                  style: TextStyle(fontSize: 10.5, color: AColors.faint),
                ),
                const SizedBox(width: QSpace.sm),
                Icon(Icons.visibility_outlined, size: 12, color: AColors.faint),
                const SizedBox(width: 2),
                Text(
                  '${t.views}',
                  style: TextStyle(fontSize: 10.5, color: AColors.faint),
                ),
                if (t.timeLabel != null) ...[
                  const SizedBox(width: QSpace.sm),
                  Text(
                    t.timeLabel!,
                    style: TextStyle(fontSize: 10.5, color: AColors.faint),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}