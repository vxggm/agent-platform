// 消息元数据格式化 —— 从 Operit2 MessageHeaderMetadata 精选移植。
//
// 【真源】
//   Operit2-2.0.0-preview.44/.../style/MessageHeaderMetadata.dart（604 行）
//
// 【为什么只抄这 3 个函数（别的都不抄）】
//   真源 604 行里：
//     · 约 60% 是 Operit2 的偏好开关分支（showRoleName / showModelProvider /
//       showMessageTokenStats / showMessageTimingStats ... 共 8 个）
//       —— 我们不做这些设置项，搬来就是死代码
//     · 约 30% 我们已有等价实现（nerd_line.dart 的 token 统计、缓存、速度）
//     · 只有下面这 3 个是真缺的，合计不到 70 行
//
// 【抄来的 3 样东西】
//   ① formatSmartMessageTimestamp：智能时间戳
//        今天    → 14:32
//        今年    → 12-04 14:32
//        往年    → 2025-12-04 14:32
//      为什么重要：消息多了以后，用户分不清「哪条是刚才说的」。
//      固定格式会占很宽，这种按时间远近逐级加长的写法既省地方又能分辨。
//   ② formatCompactTokenCount / formatTokenSpeed：数字压缩
//        1234 → 1.2k    150000 → 150k    1500000 → 1.5M
//        25.4 → 25.4 t/s    120.0 → 120 t/s（≥100 不带小数）
//      为什么重要：token 数动辄五六位数，不压缩会把元数据行撑得很长。
//   ③ formatCompactTimingStats：等待 + 输出耗时分开显示
//        "◷ 0.8s+3.2s"
//      为什么重要：只给总时长的话，用户不知道「慢」是慢在排队还是慢在生成。
//      分开之后一眼就能看出是上游拥堵还是模型本身慢。
//
// 【一个都没改的数值】
//   k 阈值 1000      → 千
//   100k 阈值        → 100000（超过则取整不带小数）
//   M 阈值 1000000   → 百万
//   速度 ≥100 取整
//   60s 阈值         → m+s 格式
import 'dart:math' as math;

/// 智能时间戳：按「距今多远」逐级加长。
///
/// 【为什么不用固定格式】
///   固定 `yyyy-MM-dd HH:mm` 每条消息占 16 个字符宽，
///   在手机上会把元数据行挤爆。而绝大多数消息都是「今天」的，
///   只显示 `14:32` 就够了。
String formatSmartMessageTimestamp(DateTime time, {DateTime? now}) {
  final current = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');

  final timePart = '${two(time.hour)}:${two(time.minute)}';

  final sameDay = time.year == current.year &&
      time.month == current.month &&
      time.day == current.day;
  if (sameDay) return timePart;

  final monthDay = '${two(time.month)}-${two(time.day)} $timePart';
  if (time.year == current.year) return monthDay;

  return '${time.year}-$monthDay';
}

/// token 数压缩：1234 → 1.2k，150000 → 150k，1500000 → 1.5M。
///
/// 【逐段对应真源 formatCompactTokenCount】
///   < 1000       原样
///   < 100000     保留 1 位小数，`.0` 去掉（1.0k → 1k）
///   < 1000000    取整（150000 → 150k）
///   >= 1000000   保留 1 位小数 + M
String formatCompactTokenCount(int count) {
  if (count < 1000) return count.toString();

  if (count < 100000) {
    final v = (count / 1000).toStringAsFixed(1);
    return v.endsWith('.0')
        ? '${v.substring(0, v.length - 2)}k'
        : '${v}k';
  }

  if (count < 1000000) {
    return '${(count / 1000).round()}k';
  }

  final m = (count / 1000000).toStringAsFixed(1);
  return m.endsWith('.0') ? '${m.substring(0, m.length - 2)}M' : '${m}M';
}

/// 生成速度：tokens / 秒。
///
/// 【真源规则】≥100 时取整（120 而不是 120.0），
/// 否则保留 1 位小数且去掉 `.0`。
String formatTokenSpeed(int outputTokens, int outputDurationMs) {
  if (outputTokens <= 0 || outputDurationMs <= 0) return '';
  final speed = (outputTokens * 1000.0) / outputDurationMs;
  if (!speed.isFinite || speed <= 0) return '0 t/s';
  if (speed >= 100) return '${speed.round()} t/s';
  final s = speed.toStringAsFixed(1);
  return s.endsWith('.0')
      ? '${s.substring(0, s.length - 2)} t/s'
      : '$s t/s';
}

/// 耗时：毫秒 → 紧凑文本。
///
/// 【真源规则】
///   ≥ 60s  → `2m05s`（秒补两位）
///   < 60s  → `3.2s`
String formatDurationSeconds(int durationMs) {
  if (durationMs <= 0) return '0.0s';
  if (durationMs >= 60000) {
    final minutes = durationMs ~/ 60000;
    final seconds = ((durationMs % 60000) / 1000).round();
    return '${minutes}m${seconds.toString().padLeft(2, '0')}s';
  }
  return '${(durationMs / 1000).toStringAsFixed(1)}s';
}

/// 等待 + 输出耗时合并成一个片段：`◷ 0.8s+3.2s`。
///
/// 【为什么合并成一个】
///   真源把这个片段和 token 统计一起塞进同一行元数据，
///   用 ` · ` 分隔。拆成两个字段反而要多处理一次连接逻辑。
String formatCompactTimingStats({
  required int waitDurationMs,
  required int outputDurationMs,
}) {
  if (waitDurationMs <= 0 && outputDurationMs <= 0) return '';
  final wait = formatDurationSeconds(math.max(0, waitDurationMs));
  final out = formatDurationSeconds(math.max(0, outputDurationMs));
  return '◷ $wait+$out';
}