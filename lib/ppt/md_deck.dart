// PPT 片源模型 + Markdown 解析（AI 面向的创作格式，`---` 分页）。
//
// 【格式约定（与模板、AI 工具描述三方对齐）】
//   ---          分页
//   bg:#RRGGBB   页背景（front-matter 行）
//   # 文本        页标题（title box）
//   ## 文本       副标题（subtitle box）
//   - 文本        要点条目（bullets box，可多行）
//   ![说明](相对工作区路径)  图片（image box）
//   ```anim      动画块（target/effect/trigger/delay/dur/dir/easing）
//   target: title
//   effect: fly_in
//   trigger: after_prev
//   dur: 600
//   dir: l
//   ```
// 【盒子坐标】全部存 EMU（16:9 画布 12192000×6858000），渲染层按画布宽换算。
import 'dart:convert';

const double kPptCanvasEmuW = 12192000;
const double kPptCanvasEmuH = 6858000;

class Deck {
  Deck({required this.slides, this.name = '未命名'});
  String name;
  final List<Slide> slides;

  int get boxCount => slides.fold(0, (n, s) => n + s.boxes.length);
}

class Slide {
  Slide({this.bg = 'FFFFFF', List<PptBox>? boxes, List<AnimSpec>? anims})
    : boxes = boxes ?? [],
      anims = anims ?? [];
  String bg; // RRGGBB，无 #
  final List<PptBox> boxes;
  final List<AnimSpec> anims;
}

class PptBox {
  PptBox({
    required this.id,
    required this.kind, // title / subtitle / bullets / image / text
    this.text = '',
    this.imagePath,
    double? x,
    double? y,
    double? w,
    double? h,
    this.fontSize = 0, // 0 = 用 kind 默认
    this.color = '',
    this.align = 'l',
  }) : x = x ?? 838200,
       y = y ?? 365760,
       w = w ?? 10515600,
       h = h ?? 1200000;

  final String id; // 动画 target 与 OOXML shape id 对齐
  final String kind;
  String text;
  String? imagePath; // 工作区相对路径
  double x, y, w, h; // EMU
  double fontSize; // pt
  String color; // RRGGBB
  String align; // l / c / r

  /// 动画预设字号（百分之一磅写 OOXML 用）。
  double get effectiveFontSize {
    if (fontSize > 0) return fontSize;
    switch (kind) {
      case 'title':
        return 40;
      case 'subtitle':
        return 24;
      case 'bullets':
        return 20;
      default:
        return 18;
    }
  }
}

class AnimSpec {
  AnimSpec({
    this.target = 'box2',
    this.kind = 'entrance',
    this.effect = 'fade',
    this.trigger = 'with_click',
    this.delayMs = 0,
    this.durMs = 500,
    this.dir = 'd',
    this.easing = 'ease_out',
  });

  // 【可变】编辑页逐项下拉改值直接赋字段（a.effect = v），故全部非 final。
  String target;
  String kind;
  String effect;
  String trigger; // with_click / with_prev / after_prev / auto
  int delayMs;
  int durMs;
  String dir; // l / r / u / d
  String easing;
}

/// 解析 Markdown 片源为 Deck。容错：无 front-matter、空页、未识别行直接忽略。
Deck parseDeck(String md, {String name = '未命名'}) {
  final slides = <Slide>[];
  for (final rawPage in md.split(RegExp(r'^---\s*$', multiLine: true))) {
    final page = rawPage.trim();
    if (page.isEmpty) continue;
    final s = Slide();
    final bulletBuf = <String>[];

    void flushBullets() {
      if (bulletBuf.isEmpty) return;
      s.boxes.add(
        PptBox(
          id: 'box${s.boxes.length + 1}',
          kind: 'bullets',
          text: bulletBuf.join('\n'),
          y: 2200000,
          h: 4000000,
        ),
      );
      bulletBuf.clear();
    }

    // 保存后的 box 块保留全部属性；简写 Markdown 仍可用于模板和 AI 创作。
    final blocks = RegExp(
      r'^```(anim|box)\s*\r?\n([\s\S]*?)^```[ \t]*\r?$',
      multiLine: true,
    );

    void readLines(String chunk) {
      for (var line in chunk.split('\n')) {
        line = line.trim();
        if (line.isEmpty) continue;
        final bgM = RegExp(r'^bg:#?([0-9A-Fa-f]{6})$').firstMatch(line);
        if (bgM != null) {
          s.bg = bgM.group(1)!.toUpperCase();
          continue;
        }
        if (line.startsWith('# ') && !line.startsWith('## ')) {
          flushBullets();
          s.boxes.add(
            PptBox(
              id: 'box${s.boxes.length + 1}',
              kind: 'title',
              text: line.substring(2).trim(),
              y: 500000,
              h: 1400000,
            ),
          );
          continue;
        }
        if (line.startsWith('## ')) {
          flushBullets();
          s.boxes.add(
            PptBox(
              id: 'box${s.boxes.length + 1}',
              kind: 'subtitle',
              text: line.substring(3).trim(),
              y: 1900000,
              h: 700000,
            ),
          );
          continue;
        }
        if (line.startsWith('- ')) {
          bulletBuf.add(line.substring(2).trim());
          continue;
        }
        final imgM = RegExp(r'^!\[[^\]]*\]\(([^)]+)\)$').firstMatch(line);
        if (imgM != null) {
          flushBullets();
          s.boxes.add(
            PptBox(
              id: 'box${s.boxes.length + 1}',
              kind: 'image',
              imagePath: imgM.group(1),
              x: 3000000,
              y: 2600000,
              w: 6200000,
              h: 3600000,
            ),
          );
          continue;
        }
      }
    }

    var cursor = 0;
    for (final block in blocks.allMatches(page)) {
      readLines(page.substring(cursor, block.start));
      cursor = block.end;
      if (block.group(1) == 'box') {
        flushBullets();
        final box = _parseBox(block.group(2)!);
        if (box != null) s.boxes.add(box);
      } else {
        final spec = _parseAnimBlock(block.group(2)!);
        if (spec != null) s.anims.add(spec);
      }
    }
    readLines(page.substring(cursor));
    flushBullets();
    if (s.boxes.isNotEmpty || page.startsWith('<!-- ppt-page -->')) {
      slides.add(s);
    }
  }
  return Deck(slides: slides, name: name);
}

PptBox? _parseBox(String block) {
  final Map<String, dynamic> data;
  try {
    final Object? decoded = jsonDecode(block);
    if (decoded is! Map<String, dynamic>) return null;
    data = decoded;
  } on FormatException {
    return null;
  }
  final id = data['id'];
  final kind = data['kind'];
  if (id is! String ||
      id.isEmpty ||
      kind is! String ||
      !const ['title', 'subtitle', 'bullets', 'image', 'text'].contains(kind)) {
    return null;
  }
  double? number(String key, {bool positive = false}) {
    final value = data[key];
    if (value is! num || !value.isFinite || (positive && value <= 0))
      return null;
    return value.toDouble();
  }

  String? string(String key) =>
      data[key] is String ? data[key] as String : null;
  final color = string('color') ?? '';
  final align = string('align');
  return PptBox(
    id: id,
    kind: kind,
    text: string('text') ?? '',
    imagePath: string('imagePath'),
    x: number('x'),
    y: number('y'),
    w: number('w', positive: true),
    h: number('h', positive: true),
    fontSize: number('fontSize', positive: true) ?? 0,
    color: RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(color) ? color : '',
    align: align == 'c' || align == 'r' ? align! : 'l',
  );
}

AnimSpec? _parseAnimBlock(String block) {
  String? target, kind, effect, trigger, dir, easing;
  var delay = 0, dur = 500;
  for (var l in block.split('\n')) {
    l = l.trim();
    final i = l.indexOf(':');
    if (i <= 0) continue;
    final k = l.substring(0, i).trim().toLowerCase();
    final v = l.substring(i + 1).trim();
    switch (k) {
      case 'target':
        target = v;
      case 'kind':
        kind = v;
      case 'effect':
        effect = v;
      case 'trigger':
        trigger = v;
      case 'delay':
        delay = int.tryParse(v) ?? 0;
      case 'dur':
        dur = int.tryParse(v) ?? 500;
      case 'dir':
        dir = v;
      case 'easing':
        easing = v;
    }
  }
  if (target == null || effect == null) return null;
  // effect → kind 推断（写片源时可省 kind）
  kind ??= _inferKind(effect);
  if (kind == null) return null;
  return AnimSpec(
    target: target,
    kind: kind,
    effect: effect,
    trigger: trigger ?? 'with_click',
    delayMs: delay,
    durMs: dur,
    dir: dir ?? 'd',
    easing: easing ?? 'ease_out',
  );
}

String? _inferKind(String effect) {
  const entrance = [
    'appear',
    'fade',
    'fly_in',
    'float_in',
    'wipe',
    'zoom_in',
    'zoom_out',
    'bounce',
    'split',
  ];
  const emphasis = ['pulse', 'shake', 'spin', 'grow_shrink', 'flash'];
  const exit = ['fade_out', 'fly_out', 'shrink', 'wipe_out'];
  const motion = ['path_line', 'path_circle', 'path_arc'];
  if (entrance.contains(effect)) return 'entrance';
  if (emphasis.contains(effect)) return 'emphasis';
  if (exit.contains(effect)) return 'exit';
  if (motion.contains(effect)) return 'motion';
  return null;
}

/// Deck → Markdown（编辑器保存用，与 parseDeck 可往返）。
String serializeDeck(Deck d) {
  final buf = StringBuffer();
  for (var i = 0; i < d.slides.length; i++) {
    final s = d.slides[i];
    if (i > 0) buf.writeln('---');
    if (s.boxes.isEmpty) buf.writeln('<!-- ppt-page -->');
    buf.writeln('bg:#${s.bg}');
    for (final b in s.boxes) {
      buf.writeln('```box');
      buf.writeln(
        jsonEncode({
          'id': b.id,
          'kind': b.kind,
          if (b.text.isNotEmpty) 'text': b.text,
          if (b.imagePath != null) 'imagePath': b.imagePath,
          'x': b.x,
          'y': b.y,
          'w': b.w,
          'h': b.h,
          if (b.fontSize != 0) 'fontSize': b.fontSize,
          if (b.color.isNotEmpty) 'color': b.color,
          if (b.align != 'l') 'align': b.align,
        }),
      );
      buf.writeln('```');
    }
    for (final a in s.anims) {
      buf.writeln('```anim');
      buf.writeln('target: ${a.target}');
      buf.writeln('effect: ${a.effect}');
      buf.writeln('kind: ${a.kind}');
      if (a.trigger != 'with_click') buf.writeln('trigger: ${a.trigger}');
      if (a.delayMs != 0) buf.writeln('delay: ${a.delayMs}');
      if (a.durMs != 500) buf.writeln('dur: ${a.durMs}');
      if (a.dir != 'd') buf.writeln('dir: ${a.dir}');
      if (a.easing != 'ease_out') buf.writeln('easing: ${a.easing}');
      buf.writeln('```');
    }
  }
  return buf.toString();
}
