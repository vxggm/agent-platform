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
  })  : x = x ?? 838200,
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
    required this.target,
    required this.kind, // entrance / emphasis / exit / motion
    required this.effect,
    this.trigger = 'with_click',
    this.delayMs = 0,
    this.durMs = 500,
    this.dir = 'd',
    this.easing = 'ease_out',
  });

  final String target;
  final String kind;
  final String effect;
  final String trigger; // with_click / with_prev / after_prev / auto
  final int delayMs;
  final int durMs;
  final String dir; // l / r / u / d
  final String easing;
}

/// 解析 Markdown 片源为 Deck。容错：无 front-matter、空页、未识别行直接忽略。
Deck parseDeck(String md, {String name = '未命名'}) {
  final slides = <Slide>[];
  for (final rawPage in md.split(RegExp(r'^---\s*$', multiLine: true))) {
    final page = rawPage.trim();
    if (page.isEmpty) continue;
    final s = Slide();
    final lines = page.split('\n');
    var bulletBuf = <String>[];

    void flushBullets() {
      if (bulletBuf.isEmpty) return;
      s.boxes.add(PptBox(
        id: 'box${s.boxes.length + 1}',
        kind: 'bullets',
        text: bulletBuf.join('\n'),
        y: 2200000,
        h: 4000000,
      ));
      bulletBuf = [];
    }

    // 动画块先抽出来，避免混进行解析
    final animRe = RegExp(r'```anim\n([\s\S]*?)```');
    final animMatches = animRe.allMatches(page);
    var body = page.replaceAll(animRe, '');

    for (var line in body.split('\n')) {
      line = line.trim();
      if (line.isEmpty) continue;
      final bgM = RegExp(r'^bg:#?([0-9A-Fa-f]{6})$').firstMatch(line);
      if (bgM != null) {
        s.bg = bgM.group(1)!.toUpperCase();
        continue;
      }
      if (line.startsWith('# ') && !line.startsWith('## ')) {
        flushBullets();
        s.boxes.add(PptBox(
          id: 'box${s.boxes.length + 1}',
          kind: 'title',
          text: line.substring(2).trim(),
          y: 500000,
          h: 1400000,
        ));
        continue;
      }
      if (line.startsWith('## ')) {
        flushBullets();
        s.boxes.add(PptBox(
          id: 'box${s.boxes.length + 1}',
          kind: 'subtitle',
          text: line.substring(3).trim(),
          y: 1900000,
          h: 700000,
        ));
        continue;
      }
      if (line.startsWith('- ')) {
        bulletBuf.add(line.substring(2).trim());
        continue;
      }
      final imgM = RegExp(r'^!\[[^\]]*\]\(([^)]+)\)$').firstMatch(line);
      if (imgM != null) {
        flushBullets();
        s.boxes.add(PptBox(
          id: 'box${s.boxes.length + 1}',
          kind: 'image',
          imagePath: imgM.group(1),
          x: 3000000,
          y: 2600000,
          w: 6200000,
          h: 3600000,
        ));
        continue;
      }
    }
    flushBullets();

    for (final am in animMatches) {
      final spec = _parseAnimBlock(am.group(1) ?? '');
      if (spec != null) s.anims.add(spec);
    }
    if (s.boxes.isNotEmpty) slides.add(s);
  }
  return Deck(slides: slides, name: name);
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
  const entrance = ['appear', 'fade', 'fly_in', 'float_in', 'wipe', 'zoom_in', 'zoom_out', 'bounce', 'split'];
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
    buf.writeln('bg:#${s.bg}');
    for (final b in s.boxes) {
      switch (b.kind) {
        case 'title':
          buf.writeln('# ${b.text}');
        case 'subtitle':
          buf.writeln('## ${b.text}');
        case 'bullets':
          for (final l in b.text.split('\n')) {
            buf.writeln('- $l');
          }
        case 'image':
          buf.writeln('![图](${b.imagePath ?? ''})');
        default:
          buf.writeln(b.text);
      }
    }
    if (s.anims.isNotEmpty) {
      buf.writeln('```anim');
      for (final a in s.anims) {
        buf.writeln('target: ${a.target}');
        buf.writeln('effect: ${a.effect}');
        if (a.trigger != 'with_click') buf.writeln('trigger: ${a.trigger}');
        if (a.delayMs != 0) buf.writeln('delay: ${a.delayMs}');
        if (a.durMs != 500) buf.writeln('dur: ${a.durMs}');
        if (a.dir != 'd') buf.writeln('dir: ${a.dir}');
        if (a.easing != 'ease_out') buf.writeln('easing: ${a.easing}');
      }
      buf.writeln('```');
    }
  }
  return buf.toString();
}
