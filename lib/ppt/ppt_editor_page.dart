// 手机端 PPT 编辑页（单手可用，不依赖桌面布局）。
//
// 【结构】左侧页列表（增删/上下移）+ 右侧属性面板（文本/背景/动画/导出）。
// 【模型】直接编辑 Deck 对象，保存 = serializeDeck 写工作区 deck.md；
//   导出 = PptxWriter 生成 pptx（可选 Cocoon 加密）。
// 【动画】逐条增删改：效果 20 种 / 触发 4 种 / 方向 4 种 / 缓动 7 种 / 时长延迟。
import 'dart:io';

import 'package:flutter/material.dart';

import 'md_deck.dart';
import 'ppt_preview_view.dart';
import 'ppt_templates.dart';
import 'pptx_writer.dart';
import 'crypto_pptx.dart';

class PptEditorPage extends StatefulWidget {
  const PptEditorPage({
    super.key,
    required this.workspaceDir,
    this.deckPath = 'ppt/deck.md',
  });

  final String workspaceDir;
  final String deckPath;

  @override
  State<PptEditorPage> createState() => _PptEditorPageState();
}

class _PptEditorPageState extends State<PptEditorPage> {
  Deck _deck = Deck(slides: []);
  int _sel = 0;
  bool _dirty = false;
  bool _loading = true;

  String get _absDeckPath {
    final p = widget.deckPath;
    return p.startsWith('/') ? p : '${widget.workspaceDir}/$p';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final f = File(_absDeckPath);
    if (f.existsSync()) {
      _deck = parseDeck(f.readAsStringSync(), name: 'deck');
    } else {
      // 【首次打开直接铺模板】工作区还没有 ppt/deck.md 时，
      //   把商务汇报模板写进工作区（deck.md + README），用户一进来就有东西可改。
      for (final e in pptTemplates.first.files.entries) {
        final abs = '${widget.workspaceDir}/${e.key}';
        final tf = File(abs);
        if (!tf.existsSync()) {
          await tf.parent.create(recursive: true);
          await tf.writeAsString(e.value);
        }
      }
      final f2 = File(_absDeckPath);
      _deck = f2.existsSync()
          ? parseDeck(f2.readAsStringSync(), name: 'deck')
          : parseDeck(_blankDeck(), name: 'deck');
    }
    if (_deck.slides.isEmpty) _deck = parseDeck(_blankDeck());
    setState(() => _loading = false);
  }

  static String _blankDeck() => 'bg:#0F4C81\n# 新演示文稿\n## 副标题\n- 第一个要点';

  void _markDirty() {
    _dirty = true;
    setState(() {});
  }

  Slide? get _slide =>
      _deck.slides.isEmpty ? null : _deck.slides[_sel.clamp(0, _deck.slides.length - 1)];

  Future<void> _save() async {
    final f = File(_absDeckPath);
    await f.parent.create(recursive: true);
    await f.writeAsString(serializeDeck(_deck));
    setState(() => _dirty = false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已保存 ${widget.deckPath}'), duration: const Duration(milliseconds: 1200)));
    }
  }

  Future<void> _export({bool encrypt = false}) async {
    final writer = PptxWriter(_deck);
    final res = writer.build();
    var bytes = res.bytes;
    var outPath = '${widget.workspaceDir}/ppt/deck.pptx';
    if (encrypt) {
      final ctrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('加密导出'),
          content: TextField(
            controller: ctrl,
            obscureText: true,
            decoration: const InputDecoration(labelText: '设置密码（AES-256）'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('确定')),
          ],
        ),
      );
      if (ok != true || ctrl.text.isEmpty) return;
      bytes = PptCrypto.encryptBytes(bytes, ctrl.text);
      outPath = '${widget.workspaceDir}/ppt/deck-enc.pptx';
    }
    final f = File(outPath);
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bytes);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('已导出 ${f.path.split('/').last}（${bytes.length} 字节）'),
        duration: const Duration(milliseconds: 1600),
      ));
    }
  }

  void _preview() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => Scaffold(
        backgroundColor: const Color(0xFF0C0D10),
        body: SafeArea(child: PptPreviewView(deck: _deck, autoplay: true, showClose: true,
          onClose: () => Navigator.of(context).pop())),
      ),
    ));
  }

  void _addSlide() {
    _deck.slides.add(Slide());
    _sel = _deck.slides.length - 1;
    _markDirty();
  }

  void _delSlide() {
    if (_deck.slides.length <= 1) return;
    _deck.slides.removeAt(_sel);
    _sel = _sel.clamp(0, _deck.slides.length - 1);
    _markDirty();
  }

  void _moveSlide(int delta) {
    final to = _sel + delta;
    if (to < 0 || to >= _deck.slides.length) return;
    final s = _deck.slides.removeAt(_sel);
    _deck.slides.insert(to, s);
    _sel = to;
    _markDirty();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final s = _slide!;
    return Scaffold(
      appBar: AppBar(
        title: Text(_dirty ? 'PPT 编辑 ●' : 'PPT 编辑'),
        actions: [
          IconButton(onPressed: _save, icon: const Icon(Icons.save_outlined), tooltip: '保存 deck.md'),
          IconButton(onPressed: _preview, icon: const Icon(Icons.play_circle_outline), tooltip: '播放'),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'pptx') _export(false);
              if (v == 'enc') _export(true);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'pptx', child: Text('导出 pptx')),
              PopupMenuItem(value: 'enc', child: Text('加密导出（AES-256）')),
            ],
          ),
        ],
      ),
      body: Row(
        children: [
          // 页列表
          Container(
            width: 96,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Column(
              children: [
                Expanded(
                  child: ListView.builder(
                    itemCount: _deck.slides.length,
                    itemBuilder: (context, i) {
                      final sel = i == _sel;
                      return InkWell(
                        onTap: () => setState(() => _sel = i),
                        child: Container(
                          margin: const EdgeInsets.all(4),
                          height: 54,
                          decoration: BoxDecoration(
                            color: Color(int.parse('FF${_deck.slides[i].bg}', radix: 16)),
                            border: Border.all(
                              color: sel ? Theme.of(context).colorScheme.primary : Colors.black26,
                              width: sel ? 2 : 1,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          padding: const EdgeInsets.all(4),
                          alignment: Alignment.topLeft,
                          child: Text(
                            _deck.slides[i].boxes.firstOrNullText,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 9,
                              color: _isDark(_deck.slides[i].bg) ? Colors.white : Colors.black87,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  IconButton(icon: const Icon(Icons.add, size: 18), onPressed: _addSlide, tooltip: '加页'),
                  IconButton(icon: const Icon(Icons.delete_outline, size: 18), onPressed: _delSlide, tooltip: '删页'),
                ]),
                Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                  IconButton(icon: const Icon(Icons.arrow_upward, size: 16), onPressed: () => _moveSlide(-1)),
                  IconButton(icon: const Icon(Icons.arrow_downward, size: 16), onPressed: () => _moveSlide(1)),
                ]),
              ],
            ),
          ),
          // 属性面板
          Expanded(child: _PropertyPanel(slide: s, onChanged: _markDirty)),
        ],
      ),
    );
  }

  static bool _isDark(String bg) {
    if (bg.length != 6) return false;
    final r = int.parse(bg.substring(0, 2), radix: 16);
    final g = int.parse(bg.substring(2, 4), radix: 16);
    final b = int.parse(bg.substring(4, 6), radix: 16);
    return 0.299 * r + 0.587 * g + 0.114 * b < 128;
  }
}

extension _FirstBoxText on Slide {
  String get firstOrNullText {
    for (final b in boxes) {
      if (b.kind == 'title' || b.kind == 'subtitle') return b.text;
    }
    return boxes.isEmpty ? '(空页)' : boxes.first.text;
  }
}

/// 右侧属性面板：文本 / 背景 / 动画 三段。
class _PropertyPanel extends StatelessWidget {
  const _PropertyPanel({required this.slide, required this.onChanged});
  final Slide slide;
  final VoidCallback onChanged;

  static const _bgs = ['FFFFFF', 'F5F6F8', '0F4C81', '123D2F', 'B45309', '0D0D12'];
  static const _effects = [
    'fade', 'fly_in', 'float_in', 'wipe', 'zoom_in', 'zoom_out', 'bounce', 'split', 'appear',
    'pulse', 'shake', 'spin', 'grow_shrink', 'flash',
    'fade_out', 'fly_out', 'shrink', 'wipe_out',
    'path_line', 'path_circle', 'path_arc',
  ];
  static const _triggers = ['with_click', 'with_prev', 'after_prev', 'auto'];
  static const _dirs = ['l', 'r', 'u', 'd'];
  static const _easings = ['ease_out', 'ease_in', 'ease_in_out', 'linear', 'ease_out_back', 'bounce', 'spring'];

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // 背景色
        Row(children: [
          const Text('背景', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(width: 8),
          for (final bg in _bgs)
            GestureDetector(
              onTap: () {
                slide.bg = bg;
                onChanged();
              },
              child: Container(
                margin: const EdgeInsets.only(right: 6),
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: Color(int.parse('FF$bg', radix: 16)),
                  border: Border.all(color: slide.bg == bg ? Colors.blue : Colors.black26, width: slide.bg == bg ? 2 : 1),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
        ]),
        const Divider(height: 20),
        // 文本框们
        for (final b in slide.boxes) _boxEditor(context, b),
        const Divider(height: 20),
        // 动画
        Row(children: [
          const Text('动画', style: TextStyle(fontWeight: FontWeight.w600)),
          const Spacer(),
          TextButton.icon(
            onPressed: () {
              final firstBox = slide.boxes.isEmpty ? 'box2' : slide.boxes.first.id;
              slide.anims.add(AnimSpec(target: firstBox, kind: 'entrance', effect: 'fade'));
              onChanged();
            },
            icon: const Icon(Icons.add, size: 16),
            label: const Text('加动画'),
          ),
        ]),
        for (var i = 0; i < slide.anims.length; i++) _animEditor(context, i),
      ],
    );
  }

  Widget _boxEditor(BuildContext context, PptBox b) {
    final ctrl = TextEditingController(text: b.text);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          b.kind == 'title' ? '标题' : b.kind == 'subtitle' ? '副标题' : b.kind == 'bullets' ? '要点' : '图片',
          style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.primary),
        ),
        if (b.kind != 'image')
          TextField(
            controller: ctrl,
            maxLines: b.kind == 'title' ? 1 : 5,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
            onChanged: (v) {
              b.text = v;
              onChanged();
            },
          )
        else
          Text(b.imagePath ?? '（未设置图片路径）', style: const TextStyle(fontSize: 11)),
        if (b.kind == 'bullets')
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(children: [
              const Text('对齐', style: TextStyle(fontSize: 11)),
              const SizedBox(width: 6),
              for (final (v, label) in [('l', '左'), ('c', '中'), ('r', '右')])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(label, style: const TextStyle(fontSize: 11)),
                    selected: b.align == v,
                    onSelected: (_) {
                      b.align = v;
                      onChanged();
                    },
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ]),
          ),
      ]),
    );
  }

  Widget _animEditor(BuildContext context, int i) {
    final a = slide.anims[i];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('#${i + 1} → ${a.target}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.delete_outline, size: 16),
            onPressed: () {
              slide.anims.removeAt(i);
              onChanged();
            },
          ),
        ]),
        Wrap(spacing: 6, runSpacing: 4, children: [
          _drop<String>(
            '目标', a.target,
            slide.boxes.map((b) => b.id).toList(),
            (v) { a.target = v; onChanged(); },
          ),
          _drop<String>('效果', a.effect, _effects, (v) {
            a.effect = v;
            const entr = ['appear', 'fade', 'fly_in', 'float_in', 'wipe', 'zoom_in', 'zoom_out', 'bounce', 'split'];
            const emph = ['pulse', 'shake', 'spin', 'grow_shrink', 'flash'];
            const exit = ['fade_out', 'fly_out', 'shrink', 'wipe_out'];
            const motion = ['path_line', 'path_circle', 'path_arc'];
            a.kind = entr.contains(v) ? 'entrance' : emph.contains(v) ? 'emphasis' : exit.contains(v) ? 'exit' : 'motion';
            onChanged();
          }),
          _drop<String>('触发', a.trigger, _triggers, (v) { a.trigger = v; onChanged(); }),
          _drop<String>('方向', a.dir, _dirs, (v) { a.dir = v; onChanged(); }),
          _drop<String>('缓动', a.easing, _easings, (v) { a.easing = v; onChanged(); }),
          _drop<int>('时长', a.durMs, [300, 500, 800, 1200], (v) { a.durMs = v; onChanged(); }),
          _drop<int>('延迟', a.delayMs, [0, 100, 200, 500], (v) { a.delayMs = v; onChanged(); }),
        ]),
      ]),
    );
  }

  Widget _drop<T>(String label, T value, List<T> items, ValueChanged<T> on) {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Text('$label ', style: const TextStyle(fontSize: 11)),
      DropdownButton<T>(
        value: items.contains(value) ? value : items.first,
        items: [for (final it in items) DropdownMenuItem(value: it, child: Text('$it', style: const TextStyle(fontSize: 11)))],
        onChanged: (v) { if (v != null) on(v); },
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
      ),
    ]);
  }
}