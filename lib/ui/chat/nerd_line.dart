// 消息下方的技术统计行 —— 照一代 ui/RikkaNerdLine.kt 实现。
//
// 【一代的规格（逐条对照 RikkaNerdLine.kt）】
//   1. 行内三段：步数（Repeat）/ 速度（Zap）/ 上下文（Layers）
//      · 步数只在 steps > 1（真的调过工具）时显示，普通对话不占位
//      · 速度只在 tps > 0 时显示
//      · 上下文始终显示，附缓存命中量
//   2. 整行可点击 → 弹出用量详情卡片
//   3. 详情卡里：顶部上下文占用条（Canvas 分段圆角矩形）
//      + 明细行（输入 / 缓存 / 输出 / 速度 / 时长）
//   4. 状态标记：中断显示「已中断」，截断显示「回答不完整」
//   5. 文本用 labelSmall + 主题 faint 色，整体半透明，视觉退到背景
//
// 【2026-12-12 详情浮层换代】
//   一代的 RichTooltip 浮层二代无法逐字复刻，但二代已有「加号/模型选择」
//   那套 showAnchoredPopup 锚定浮层（弹簧 + 发光边框 + 从点击处长出来）。
//   详情卡改走这套：点 NerdLine → 拿自身 RenderBox 的 global Rect 当锚点
//   → showAnchoredPopup 弹出，视觉与加号/模型浮层完全一致。
import 'package:flutter/material.dart';

import '../../ai/models.dart';
import '../../theme/theme_store.dart';
import 'composer_popup.dart' show showAnchoredPopup;

/// 一轮对话的统计（对应一代 NerdStats）。
class NerdStats {
  const NerdStats({
    this.totalPrompt = 0,
    this.totalCompletion = 0,
    this.totalCached = 0,
    this.lastPrompt = 0,
    this.lastCompletion = 0,
    this.lastCached = 0,
    this.steps = 1,
    this.durationMs = 0,
    this.tps = 0,
    this.running = false,
    this.interrupted = false,
    this.truncated = false,
  });

  /// 本轮累计输入 / 输出 / 缓存 token。
  final int totalPrompt;
  final int totalCompletion;
  final int totalCached;

  /// 最后一次请求的输入 / 输出 / 缓存（上下文占用按这个算）。
  final int lastPrompt;
  final int lastCompletion;
  final int lastCached;

  /// 工具调用步数，1 表示没调工具。
  final int steps;
  final int durationMs;
  final double tps;

  final bool running;
  final bool interrupted;
  final bool truncated;

  /// 上下文占用 = 最后一次的输入 + 输出。
  int get contextTokens => lastPrompt + lastCompletion;

  /// 有没有任何可展示的数据。
  ///
  /// 【为什么要有这个判断】
  ///   网关不返回 usage 时所有字段都是 0。这时候如果照样画一行
  ///   「0 上下文」，看起来像 bug。不如整行不显示。
  bool get hasAnyData =>
      totalPrompt > 0 ||
      totalCompletion > 0 ||
      contextTokens > 0 ||
      steps > 1 ||
      tps > 0;

  /// 从 UIMessage + TokenUsage 构造。
  ///
  /// 【为什么这里要自己算 tps / duration】
  ///   一代在请求结束时把 stats 写进 message.stats 的 JSON。
  ///   二代没有持久化 stats 字段，所以用 ReasoningPart 的时间跨度
  ///   作为耗时近似（思考+正文同一轮），再用 completionTokens 除。
  static NerdStats fromMessage(
    UIMessage message, {
    int steps = 1,
    bool running = false,
    bool interrupted = false,
    bool truncated = false,
  }) {
    final usage = message.usage;
    // 耗时：优先用思考段时间，其次用消息本身的首尾
    var ms = message.reasoningElapsedMs;
    if (ms <= 0) {
      final created = message.createdAt;
      final finished = message.parts
          .whereType<ReasoningPart>()
          .map((p) => p.finishedAt)
          .firstWhere((d) => d != null, orElse: () => null);
      if (created != null && finished != null) {
        ms = finished.difference(created).inMilliseconds;
      }
    }
    final completion = usage?.completionTokens ?? 0;
    final tps = (ms > 0 && completion > 0) ? completion * 1000.0 / ms : 0.0;

    return NerdStats(
      totalPrompt: usage?.promptTokens ?? 0,
      totalCompletion: completion,
      totalCached: usage?.cachedTokens ?? 0,
      lastPrompt: usage?.promptTokens ?? 0,
      lastCompletion: completion,
      lastCached: usage?.cachedTokens ?? 0,
      steps: steps,
      durationMs: ms,
      tps: tps,
      running: running,
      interrupted: interrupted,
      truncated: truncated,
    );
  }
}

/// 消息下方的技术统计行。点击弹出用量详情（锚定浮层）。
class NerdLine extends StatefulWidget {
  const NerdLine({
    super.key,
    required this.stats,
    this.color,
  });

  final NerdStats stats;
  final Color? color;

  @override
  State<NerdLine> createState() => _NerdLineState();
}

class _NerdLineState extends State<NerdLine> {
  /// 拿自身的 RenderBox 位置作为浮层锚点（点击行后从这一行长出来）。
  final GlobalKey _anchorKey = GlobalKey();

  NerdStats get stats => widget.stats;

  @override
  Widget build(BuildContext context) {
    if (!stats.hasAnyData) return const SizedBox.shrink();
    // 3.2.0：labelSmall + secondary.copy(alpha = 0.5f)
    final fg = widget.color ?? AColors.faint;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showDetails(context),
      child: Container(
        key: _anchorKey,
        // 3.2.0：clip(RoundedCornerShape(8.dp)) + padding(horizontal 4, vertical 2)
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Wrap(
          // 3.2.0：horizontalArrangement = spacedBy(6.dp)
          spacing: 6,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            // 状态：中断 / 截断，让用户分清「我自己停的」和「上游断了」
            if (stats.interrupted) _item(fg, Icons.stop_circle_outlined, '已中断'),
            if (stats.truncated) _item(fg, Icons.warning_amber, '回答不完整'),
            // 步数：只在真调过工具时出现
            if (stats.steps > 1)
              _item(fg, Icons.repeat, '${stats.steps} 步'),
            // 速度：有耗时才出现
            if (stats.tps > 0)
              _item(fg, Icons.bolt, '${fmtTps(stats.tps)} tok/s'),
            // 上下文：始终显示
            _item(
              fg,
              Icons.layers_outlined,
              '${fmtInt(stats.contextTokens)} 上下文',
              suffix: stats.lastCached > 0
                  ? '（已缓存 ${fmtInt(stats.lastCached)}）'
                  : null,
              trailing: stats.running ? ' …' : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _item(
    Color color,
    IconData icon,
    String text, {
    String? suffix,
    String? trailing,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      // 3.2.0：StatsItem horizontalArrangement = spacedBy(1.dp)，图标 12dp
      children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 1),
        Text(
          text,
          // 3.2.0：labelSmall
          style: TextStyle(fontSize: 11, color: color),
        ),
        if (suffix != null)
          Text(
            suffix,
            style: TextStyle(fontSize: 11, color: color),
          ),
        if (trailing != null)
          Text(
            trailing,
            style: TextStyle(fontSize: 11, color: color),
          ),
      ],
    );
  }

  /// 用量详情浮层（复用加号/模型选择那套 showAnchoredPopup）。
  void _showDetails(BuildContext context) {
    final ro = _anchorKey.currentContext?.findRenderObject();
    Rect anchor;
    if (ro is RenderBox && ro.hasSize) {
      anchor = ro.localToGlobal(Offset.zero) & ro.size;
    } else {
      final media = MediaQuery.of(context);
      anchor = Rect.fromLTWH(media.size.width / 2, media.size.height - 60, 1, 1);
    }

    showAnchoredPopup<void>(
      context: context,
      anchorRect: anchor,
      alignment: Alignment.bottomLeft,
      maxWidth: 300,
      maxHeight: 420,
      builder: (ctx, anim, dismiss) => _NerdDetailsBody(
        stats: stats,
        onClose: () => dismiss.value = true,
      ),
    );
  }
}

/// 用量详情卡内容（放进锚定浮层的 PopupSurface 里）。
/// 对应一代 NerdUsageDetails：上下文分段条 + 明细行。
class _NerdDetailsBody extends StatelessWidget {
  const _NerdDetailsBody({required this.stats, required this.onClose});
  final NerdStats stats;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.data_usage_outlined, size: 16, color: AColors.accent),
              const SizedBox(width: 8),
              Text('用量',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AColors.ink)),
              const Spacer(),
              GestureDetector(
                onTap: onClose,
                child: Icon(Icons.close, size: 16, color: AColors.muted),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // 锚点靠近屏幕顶部时浮层高度会被 clamp 到 140，
          // 用 ConstrainedBox + 滚动兜底，明细再多也不裁切。
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ContextBar(stats: stats),
                  const SizedBox(height: 14),
                  // 明细：调过工具用「总输入 / 缓存总量 / 总输出」，
                  // 否则用「输入 / 缓存 / 输出」（一代同样区分）
                  if (stats.steps > 1) ...[
                    _row('步数', '${stats.steps}'),
                    _row('总输入', fmtInt(stats.totalPrompt)),
                    if (stats.totalCached > 0)
                      _row('缓存总量', fmtInt(stats.totalCached)),
                    _row('总输出', fmtInt(stats.totalCompletion)),
                  ] else ...[
                    _row('输入', fmtInt(stats.totalPrompt)),
                    if (stats.totalCached > 0)
                      _row('缓存', fmtInt(stats.totalCached)),
                    _row('输出', fmtInt(stats.totalCompletion)),
                  ],
                  if (stats.tps > 0)
                    _row('速度', '${fmtTps(stats.tps)} tok/s'),
                  if (stats.durationMs > 0)
                    _row('时长',
                        '${(stats.durationMs / 1000).toStringAsFixed(1)}s'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: AColors.muted),
            ),
          ),
          Text(
            value,
            style: TextStyle(
                fontSize: 12,
                color: AColors.ink,
                fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ],
      ),
    );
  }
}

/// 上下文占用条（对应一代 NerdContextBar）。
///
/// 【为什么分段画而不是一条进度条】
///   用户最关心的是「多少是缓存的（省钱）、多少是新输入、输出占多少」。
///   一条纯色进度条只能说「用了多少」，说不清构成。
///
/// 【容量怎么算】
///   二代没有模型的 contextLength 字段，所以 capacity 取「已用量」，
///   整条铺满不画空余段 —— 一代在 contextLength 为 null 时行为一致。
class _ContextBar extends StatelessWidget {
  const _ContextBar({required this.stats});

  final NerdStats stats;

  @override
  Widget build(BuildContext context) {
    final segments = <_Seg>[
      if (stats.lastCached > 0)
        _Seg('缓存', stats.lastCached, AColors.accent),
      if (stats.lastPrompt - stats.lastCached > 0)
        _Seg(
          '输入',
          stats.lastPrompt - stats.lastCached,
          AColors.accent.withValues(alpha: 0.45),
        ),
      if (stats.lastCompletion > 0)
        _Seg('输出', stats.lastCompletion, AColors.violet),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '上下文',
                style: TextStyle(fontSize: 12, color: AColors.muted),
              ),
            ),
            Text(
              fmtInt(stats.contextTokens),
              style: TextStyle(fontSize: 12, color: AColors.ink),
            ),
          ],
        ),
        const SizedBox(height: 6),
        // 轨道 / 分段条都靠 CustomPaint 画，和一代的 Canvas 一致
        SizedBox(
          height: 8,
          width: double.infinity,
          child: CustomPaint(
            painter: _BarPainter(segments: segments),
          ),
        ),
        if (segments.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: [
              for (final s in segments)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: s.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${s.label} ${fmtInt(s.tokens)}',
                      style: TextStyle(fontSize: 10.5, color: AColors.muted),
                    ),
                  ],
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Seg {
  const _Seg(this.label, this.tokens, this.color);
  final String label;
  final int tokens;
  final Color color;
}

class _BarPainter extends CustomPainter {
  _BarPainter({required this.segments});

  final List<_Seg> segments;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    final track = Paint()..color = AColors.lineSoft;
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, radius);

    // 先铺底轨
    canvas.drawRRect(rrect, track);

    if (segments.isEmpty) return;

    final gap = 2.0;
    final total = segments.fold<int>(0, (a, b) => a + b.tokens);
    if (total <= 0) return;

    final available = size.width - gap * (segments.length - 1);
    var x = 0.0;
    for (final s in segments) {
      if (x >= size.width) break;
      // 太小的段至少画成一个圆点直径，否则肉眼看不出
      final w = (s.tokens / total * available).clamp(size.height, size.width);
      final rect = Rect.fromLTWH(
        x,
        0,
        w.clamp(0.0, size.width - x),
        size.height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, radius),
        Paint()..color = s.color,
      );
      x += w + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _BarPainter old) =>
      old.segments.length != segments.length ||
      !_sameSegs(old.segments, segments);

  static bool _sameSegs(List<_Seg> a, List<_Seg> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i].tokens != b[i].tokens || a[i].label != b[i].label) return false;
    }
    return true;
  }
}

/// 千分位整数（对齐一代 fmtInt）。
String fmtInt(int v) {
  final s = v.toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return buf.toString();
}

/// 一位小数（对齐一代 fmtTps）。
String fmtTps(double v) => v.toStringAsFixed(1);