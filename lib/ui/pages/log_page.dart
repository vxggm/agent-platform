// 日志中心页 —— 实时读取 AppLog 内存日志，分页加载 + 导出。
//
// 【需求（主人 2026-12-12）】
//   1. 把设置里「运行日志」占位改成真实界面
//   2. 实时读取并记录 APK 内存中的日志
//   3. 开关：打开后退出界面也继续统计；关闭后只有本界面打开时才统计
//   4. 每页显示 800 条，滑到底部再加载 800
//   5. 一键导出本次运行日志文件
//
// 【分页策略】
//   AppLog.snapshot() 是最新在后的时间序列。界面从尾部倒序取：
//   第一页显示最后 800 条（最新在前），滑底加载更早的 800 条。
//   用 ScrollController 监听像素接近 maxScrollExtent 触发加载。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/app_log.dart';
import '../../theme/theme_store.dart';
import '../design/q_design.dart';

class LogPage extends StatefulWidget {
  const LogPage({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  final _scrollCtrl = ScrollController();
  final _log = appLog;

  /// 当前已加载的日志条数（从尾部算）。每次 +800。
  int _loaded = AppLog.pageSize;
  List<LogEntry> _visible = const [];

  /// 级别筛选，null = 全部。
  LogLevel? _levelFilter;

  bool _capture = true;
  String? _toast;

  @override
  void initState() {
    super.initState();
    _capture = _log.captureEnabled;
    _log.enterLogView(); // 本界面打开：即使全局开关关，也记录
    _rebuildVisible();
    _log.addListener(_onNewLog);
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void dispose() {
    _log.removeListener(_onNewLog);
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _log.exitLogView(); // 退出：全局开关关时停止记录
    super.dispose();
  }

  /// 新日志到达：如果已加载量还没到上限，就刷新可见列表（保持实时）。
  void _onNewLog(LogEntry e) {
    if (!mounted) return;
    // 用户已上滑看历史时不打扰（只在接近底部时自动跟随）。
    final atBottom = !_scrollCtrl.hasClients ||
        _scrollCtrl.position.pixels >= _scrollCtrl.position.maxScrollExtent - 200;
    if (atBottom) setState(() => _rebuildVisible());
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels >= _scrollCtrl.position.maxScrollExtent - 80) {
      final total = _filteredSnapshot().length;
      if (_loaded < total) {
        setState(() {
          _loaded = (_loaded + AppLog.pageSize).clamp(0, total);
          _rebuildVisible();
        });
      }
    }
  }

  /// 按级别筛选后的快照（最新在后）。
  List<LogEntry> _filteredSnapshot() {
    final all = _log.snapshot();
    if (_levelFilter == null) return all;
    return all.where((e) => e.level == _levelFilter).toList(growable: false);
  }

  /// 取最后 _loaded 条，倒序（最新在前）显示。
  void _rebuildVisible() {
    final filtered = _filteredSnapshot();
    final from = filtered.length > _loaded ? filtered.length - _loaded : 0;
    final tail = filtered.sublist(from);
    _visible = tail.reversed.toList(growable: false);
  }

  Future<void> _toggleCapture(bool v) async {
    await _log.setCaptureEnabled(v);
    if (!mounted) return;
    setState(() => _capture = v);
  }

  Future<void> _export() async {
    final path = await _log.exportCurrentSessionFile();
    if (!mounted) return;
    setState(() {
      _toast = path == null ? '导出失败' : '已导出：$path';
    });
  }

  Future<void> _copyAll() async {
    await Clipboard.setData(ClipboardData(text: _log.exportText()));
    if (!mounted) return;
    setState(() => _toast = '已复制全部日志到剪贴板');
  }

  Future<void> _clear() async {
    await _log.clear();
    if (!mounted) return;
    setState(() {
      _loaded = AppLog.pageSize;
      _rebuildVisible();
      _toast = '日志已清空';
    });
  }

  @override
  Widget build(BuildContext context) {
    final total = _filteredSnapshot().length;
    return QScaffold(
      title: '运行日志',
      subtitle: '本机内存日志 · 共 ${_log.currentSessionCount} 条',
      onBack: widget.onBack ?? () => Navigator.of(context).maybePop(),
      actions: [
        IconButton(
          icon: const Icon(Icons.clear_all),
          tooltip: '清空日志',
          onPressed: _clear,
          color: AColors.muted,
        ),
      ],
      child: Column(
        children: [
          // ---------------- 控制栏 ----------------
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              children: [
                Row(
                  children: [
                    Icon(Icons.fiber_manual_record,
                        size: 14,
                        color: _capture ? AColors.success : AColors.muted),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _capture ? '持续记录（退出界面也记）' : '仅本界面记录',
                        style: TextStyle(fontSize: 12, color: AColors.inkSoft),
                      ),
                    ),
                    Switch(
                      value: _capture,
                      activeColor: AColors.accent,
                      onChanged: _toggleCapture,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: QButton(
                        label: '导出本次日志',
                        icon: Icons.file_download_outlined,
                        style: QButtonStyle.outline,
                        onTap: _export,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: QButton(
                        label: '复制全部',
                        icon: Icons.copy_all_outlined,
                        style: QButtonStyle.outline,
                        onTap: _copyAll,
                      ),
                    ),
                  ],
                ),
                if (_toast != null) ...[
                  const SizedBox(height: 6),
                  Text(_toast!,
                      style: const TextStyle(fontSize: 11, color: AColors.muted),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                ],
              ],
            ),
          ),
          // ---------------- 级别筛选 ----------------
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _filterChip(null, '全部 $total'),
                const SizedBox(width: 8),
                _filterChip(LogLevel.debug, 'DEBUG'),
                const SizedBox(width: 8),
                _filterChip(LogLevel.info, 'INFO'),
                const SizedBox(width: 8),
                _filterChip(LogLevel.warn, 'WARN'),
                const SizedBox(width: 8),
                _filterChip(LogLevel.error, 'ERROR'),
              ],
            ),
          ),
          const SizedBox(height: 4),
          // ---------------- 日志列表 ----------------
          Expanded(
            child: _visible.isEmpty
                ? Center(
                    child: Text('暂无日志',
                        style: TextStyle(fontSize: 13, color: AColors.muted)))
                : ListView.builder(
                    controller: _scrollCtrl,
                    itemCount: _visible.length + 1,
                    itemBuilder: (context, i) {
                      if (i == _visible.length) {
                        return _loaded < total
                            ? const Padding(
                                padding: EdgeInsets.all(16),
                                child: Center(
                                    child: CircularProgressIndicator(strokeWidth: 2)),
                              )
                            : Padding(
                                padding: const EdgeInsets.all(12),
                                child: Center(
                                    child: Text('已加载全部 $_loaded 条',
                                        style: TextStyle(
                                            fontSize: 11, color: AColors.faint))),
                              );
                      }
                      return _logRow(_visible[i]);
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(LogLevel? level, String label) {
    final selected = _levelFilter == level;
    return GestureDetector(
      onTap: () {
        setState(() {
          _levelFilter = level;
          _loaded = AppLog.pageSize;
          _rebuildVisible();
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected ? AColors.accentSoft : AColors.surfaceAlt,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Center(
          child: Text(label,
              style: TextStyle(
                  fontSize: 11,
                  color: selected ? AColors.accent : AColors.inkSoft,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal)),
        ),
      ),
    );
  }

  Widget _logRow(LogEntry e) {
    final color = switch (e.level) {
      LogLevel.debug => AColors.muted,
      LogLevel.info => AColors.inkSoft,
      LogLevel.warn => AColors.amber,
      LogLevel.error => AColors.danger,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: AColors.lineSoft, width: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              _timeOf(e.timeMs),
              style: TextStyle(
                  fontSize: 10,
                  color: AColors.faint,
                  fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
          Container(
            width: 16,
            child: Text(e.level.tag,
                style: TextStyle(
                    fontSize: 10, fontWeight: FontWeight.w700, color: color)),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(e.tag,
                    style: TextStyle(
                        fontSize: 10,
                        color: AColors.accent.withValues(alpha: 0.8))),
                Text(e.message,
                    style: TextStyle(fontSize: 11, color: color, height: 1.35)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _timeOf(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.hour)}:${two(d.minute)}:${two(d.second)}.${d.millisecond.toString().padLeft(3, '0')}';
  }
}