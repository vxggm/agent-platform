// 论坛页（FORUM）。帖子流 + 分类胶囊 + 发帖按钮。
//
// 【结构】
//   1. 分类胶囊 —— ⚠ 必须是后端真实板块，不是写死的
//   2. 帖子卡片：标题 + 摘要 + 作者头像 + 回复数 + 时间
//   3. 右下角悬浮发帖按钮（Q 弹，按下缩到 0.9）
//   4. 空态 / 加载 / 错误
//
// 【为什么分类胶囊要改成后端驱动】
//   旧版写死 `['全部','公告','教程','求助','闲聊']`：
//     · 后端真实板块（ForumApi.boards → name）可能是「综合讨论」「技术问答」
//     · 写死的分类永远匹配不上 `t.category`，点任何一个胶囊都是空列表
//   现在改成：父层把 ForumBoard 列表传进来，「全部」+ 真实板块名。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class ForumTopic {
  const ForumTopic({
    required this.id,
    required this.title,
    this.excerpt,
    this.author,
    this.authorAvatar = '',
    this.category = '',
    this.boardId = 0,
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

  /// 作者头像 URL（支持动图）。
  final String authorAvatar;

  /// 板块名（后端 board_name）。
  final String category;

  /// 板块 id —— 筛选靠它，不能靠名字（同名板块 / 改了名字会失效）。
  final int boardId;

  final int replies;
  final int views;
  final String? timeLabel;
  final bool pinned;
  final bool solved;
}

/// 分类胶囊的一项（「全部」+ 后端板块）。
class ForumCategory {
  const ForumCategory({
    required this.name,
    this.boardId = 0,
  });

  /// 显示名。「全部」时 boardId = 0。
  final String name;

  /// 0 = 全部（不筛选）。
  final int boardId;

  bool get isAll => boardId == 0;
}

class ForumPage extends StatefulWidget {
  const ForumPage({
    super.key,
    this.onBack,
    this.topics = const [],
    /// 后端真实板块。空列表时只显示「全部」，不会退化成写死的假分类。
    this.categories = const [],
    this.onOpenTopic,
    this.onCreateTopic,
    this.onRefresh,
    this.onSelectCategory,
    this.loading = false,
    this.errorText,
    this.onRetry,
  });

  final VoidCallback? onBack;
  final List<ForumTopic> topics;

  /// 由父层从 ForumApi.boards() 得到。
  final List<ForumCategory> categories;

  final ValueChanged<ForumTopic>? onOpenTopic;
  final VoidCallback? onCreateTopic;
  final VoidCallback? onRefresh;

  /// 点分类胶囊时通知父层按 boardId 重新拉数据。
  final ValueChanged<int>? onSelectCategory;

  final bool loading;
  final String? errorText;
  final VoidCallback? onRetry;

  @override
  State<ForumPage> createState() => _ForumPageState();
}

class _ForumPageState extends State<ForumPage> {
  /// 当前选中的板块 id（0 = 全部）。
  int _boardId = 0;

  /// 胶囊列表 = 「全部」 + 后端板块。
  ///
  /// 【为什么不用 categories 直接渲染】
  ///   「全部」是 UI 概念，后端没有这个板块，所以在这里拼。
  List<ForumCategory> get _caps => [
        const ForumCategory(name: '全部'),
        ...widget.categories.where((c) => !c.isAll),
      ];

  /// 本地兜底过滤。
  ///
  /// 【为什么要本地再过滤一次】
  ///   父层点胶囊后会重新请求（带 board_id），但网络期间用户看到的
  ///   应该是「已筛选后的旧数据」而不是全部帖子闪一下。
  ///   另外后端若忽略 board_id，本地过滤能保证结果正确。
  List<ForumTopic> get _filtered {
    final list = _boardId == 0
        ? List<ForumTopic>.from(widget.topics)
        : widget.topics.where((t) => t.boardId == _boardId).toList();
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
    final caps = _caps;
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: QSpace.page),
        itemCount: caps.length,
        separatorBuilder: (_, __) => const SizedBox(width: QSpace.sm),
        itemBuilder: (_, i) {
          final c = caps[i];
          final selected = c.boardId == _boardId;
          return GestureDetector(
            onTap: () {
              if (selected) return;
              setState(() => _boardId = c.boardId);
              // 通知父层按 boardId 重新拉（「全部」传 0）
              widget.onSelectCategory?.call(c.boardId);
            },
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
                c.name,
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
      return QEmpty(
        icon: Icons.forum_outlined,
        text: _boardId == 0
            ? '还没有帖子\n点右下角发第一条'
            : '这个板块还没有帖子\n点右下角发第一条',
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
                  clipBehavior: Clip.antiAlias,
                  alignment: Alignment.center,
                  child: t.authorAvatar.isNotEmpty
                      ? Image.network(
                          t.authorAvatar,
                          width: 18,
                          height: 18,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Text(
                            (t.author ?? '?').characters.first.toUpperCase(),
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: AColors.accent),
                          ),
                        )
                      : Text(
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