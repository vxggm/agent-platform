// 发帖页 —— 接 ForumApi.createPost（一代 ForumStore.kt:144）。
//
// 【一代的接口规格】
//   POST /api/forum_action.php
//   {action:"post", board_id, title, content, token}
//   ⚠ action 必须是 "post"，不是 "new_post"。
//
// 【为什么必须选板块】
//   后端按 board_id 归档，不给就无法发帖。一代也是先选板块再填内容。
//   所以进入本页时若没有板块数据，会先拉一次 boards()。
//
// 【附件】
//   file_selector.openFile() 全平台选文件（Android SAF / iOS 挑选器 /
//   Web File API / 桌面原生对话框）。选中后复制进临时目录再上传 ——
//   SAF 返回的是 content:// 缓存路径，file_selector 已落地为真实
//   文件路径，直接可用； Web 平台拿不到路径，提示不支持。
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../data/backend_api.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class CreatePostPage extends StatefulWidget {
  const CreatePostPage({
    super.key,
    required this.api,
    this.onBack,
    this.onCreated,
    this.initialBoardId,
  });

  final ForumApi api;
  final VoidCallback? onBack;

  /// 发帖成功回调（父层刷新列表）。
  final VoidCallback? onCreated;

  /// 预选板块（从当前选中的胶囊带过来）。
  final int? initialBoardId;

  @override
  State<CreatePostPage> createState() => _CreatePostPageState();
}

class _CreatePostPageState extends State<CreatePostPage> {
  List<ForumBoard> _boards = const [];
  int? _boardId;

  final _title = TextEditingController();
  final _content = TextEditingController();

  bool _loadingBoards = true;
  bool _sending = false;
  String? _error;

  /// 已选附件（临时目录里的真实文件路径 + 原始文件名）。
  /// Web 平台 XFile.path 可能是 blob: URL —— dart:io File 无法读，
  /// 那就不允许作为附件上传（按钮提示）。
  String? _attachPath;
  String? _attachName;

  Future<void> _pickAttach() async {
    try {
      final f = await openFile();
      if (f == null) return;
      final p = f.path;
      if (p.isEmpty || p.startsWith('blob:') || p.startsWith('http')) {
        setState(() => _error = '当前平台无法以文件方式上传附件');
        return;
      }
      final file = File(p);
      if (!await file.exists()) {
        setState(() => _error = '读取所选文件失败');
        return;
      }
      if (await file.length() > 50 * 1048576) {
        setState(() => _error = '附件超过 50MB 上限');
        return;
      }
      setState(() {
        _attachPath = p;
        _attachName = f.name;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '选择文件失败: $e');
    }
  }

  void _clearAttach() {
    setState(() {
      _attachPath = null;
      _attachName = null;
    });
  }

  @override
  void initState() {
    super.initState();
    _boardId = widget.initialBoardId;
    _loadBoards();
  }

  @override
  void dispose() {
    _title.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _loadBoards() async {
    try {
      final list = await widget.api.boards();
      if (!mounted) return;
      setState(() {
        _boards = list;
        _loadingBoards = false;
        // 没预选且只有一个板块时直接选中，少一步操作
        if (_boardId == null || _boardId == 0) {
          _boardId = list.isNotEmpty ? list.first.id : null;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingBoards = false;
        _error = _friendly(e);
      });
    }
  }

  Future<void> _submit() async {
    if (_sending) return;
    if (_boardId == null || _boardId == 0) {
      setState(() => _error = '请选择板块');
      return;
    }
    if (_title.text.trim().isEmpty) {
      setState(() => _error = '请填写标题');
      return;
    }
    if (_content.text.trim().isEmpty) {
      setState(() => _error = '请填写正文');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.api.createPost(
        boardId: _boardId!,
        title: _title.text.trim(),
        content: _content.text.trim(),
        attachPath: _attachPath,
        attachName: _attachName,
      );
      if (!mounted) return;
      widget.onCreated?.call();
      if (!mounted) return;
      Navigator.of(context).maybePop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _friendly(e));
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
      title: '发帖',
      subtitle: '选择板块并填写内容',
      onBack: widget.onBack ?? () => Navigator.of(context).maybePop(),
      child: _loadingBoards
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                QSpace.page,
                QSpace.sm,
                QSpace.page,
                32,
              ),
              children: [
                // 板块选择
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 6),
                  child: Text(
                    '板块',
                    style: TextStyle(fontSize: 12, color: AColors.muted),
                  ),
                ),
                if (_boards.isEmpty)
                  QCard(
                    child: Text(
                      '后端没有返回任何板块，无法发帖。\n请稍后重试或联系管理员。',
                      style: TextStyle(fontSize: 12, color: AColors.muted),
                    ),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final b in _boards)
                        GestureDetector(
                          onTap: _sending
                              ? null
                              : () => setState(() => _boardId = b.id),
                          child: AnimatedContainer(
                            duration: QDur.expand,
                            curve: QCurves.expand,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: _boardId == b.id
                                  ? AColors.accent
                                  : AColors.surface,
                              borderRadius:
                                  BorderRadius.circular(QRadius.pill),
                              border: Border.all(
                                color: _boardId == b.id
                                    ? AColors.accent
                                    : AColors.lineSoft,
                              ),
                            ),
                            child: Text(
                              b.name,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: _boardId == b.id
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: _boardId == b.id
                                    ? Colors.white
                                    : AColors.muted,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),

                                const SizedBox(height: 18),

                // 附件（可选）
                if (_attachPath == null)
                  TextButton.icon(
                    onPressed: _sending ? null : _pickAttach,
                    icon: Icon(Icons.attach_file,
                        size: 16, color: AColors.muted),
                    label: Text('添加附件（≤50MB）',
                        style: TextStyle(
                            fontSize: 12.5, color: AColors.muted)),
                  )
                else
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 8),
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
                            _attachName ?? '附件',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12, color: AColors.muted),
                          ),
                        ),
                        GestureDetector(
                          onTap: _sending ? null : _clearAttach,
                          child: Icon(Icons.close,
                              size: 16, color: AColors.faint),
                        ),
                      ],
                    ),
                  ),

                const SizedBox(height: 8),

                // 标题
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 6),
                  child: Text(
                    '标题',
                    style: TextStyle(fontSize: 12, color: AColors.muted),
                  ),
                ),
                TextField(
                  controller: _title,
                  enabled: !_sending,
                  maxLength: 60,
                  style: TextStyle(fontSize: 14, color: AColors.ink),
                  decoration: InputDecoration(
                    hintText: '一句话说清问题或主题',
                    counterStyle:
                        TextStyle(fontSize: 10, color: AColors.faint),
                    filled: true,
                    fillColor: AColors.surfaceAlt,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                  ),
                ),

                const SizedBox(height: 8),

                // 正文
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 6),
                  child: Text(
                    '正文',
                    style: TextStyle(fontSize: 12, color: AColors.muted),
                  ),
                ),
                TextField(
                  controller: _content,
                  enabled: !_sending,
                  maxLines: 10,
                  minLines: 6,
                  style: TextStyle(fontSize: 14, color: AColors.ink),
                  decoration: InputDecoration(
                    hintText: '详细描述，支持换行',
                    filled: true,
                    fillColor: AColors.surfaceAlt,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                  ),
                ),

                if (_error != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AColors.dangerSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.error_outline,
                          size: 16,
                          color: AColors.danger,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _error!,
                            style: TextStyle(
                              fontSize: 12,
                              color: AColors.danger,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 22),
                QButton(
                  label: _sending ? '发布中…' : '发布',
                  pill: true,
                  expand: true,
                  loading: _sending,
                  enabled: !_sending && _boards.isNotEmpty,
                  onTap: _submit,
                ),
              ],
            ),
    );
  }
}