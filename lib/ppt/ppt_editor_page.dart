// 手机端 PPT 编辑页 —— 演示文稿工作流（2027-01-01 推倒重写）。
//
// 【布局（竖屏）】
//   顶栏（标题 + 播放 / 保存 / ⋮）
//   → 16:9 大画布（实时渲染当前页）
//   → 胶片条（真缩略图，横滑 + 加页）
//   → 分段面板：内容 | 外观 | 动画 | 素材
//   宽屏（>=840）：左胶片列 + 右画布 + 下方分段面板。
//
// 【素材】相册选图（自动拷进工作区 ppt/assets/）/ 工作区图片 /
//   工作区 PPT 直接挑（.pptx / 加密 .pptx.enc / .deck.md）→ 预览或载入编辑。
// 【模型】直接编辑 Deck；保存 = serializeDeck → deck.md；
//   导出 = PptxWriter（可 Cocoon 加密）。
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:image_picker/image_picker.dart';

import '../theme/theme_store.dart';
import 'crypto_pptx.dart';
import 'md_deck.dart';
import 'ppt_preview_view.dart';
import 'ppt_edit_canvas.dart';
import 'ppt_templates.dart';
import 'ppt_text_layout.dart';
import 'pptx_writer.dart';
import 'quds_pptx_page.dart';

class PptEditorPage extends StatefulWidget {
  const PptEditorPage({
    super.key,
    required this.workspaceDir,
    this.deckPath = 'ppt/deck.md',
    this.exportDirectory,
  });
  final String workspaceDir;
  final String deckPath;
  final String? exportDirectory;

  @override
  State<PptEditorPage> createState() => _PptEditorPageState();
}

class _PptEditorPageState extends State<PptEditorPage> {
  Deck _deck = Deck(slides: []);
  int _sel = 0;
  String? _selBoxId; // 画布上当前选中的盒子 id（拖拽/缩放/就地编辑）
  int _tab = 0; // 0 内容 / 1 外观 / 2 动画 / 3 素材
  bool _dirty = false;
  bool _loading = true;

  static const _bgs = ['FFFFFF', 'F5F6F8', '0F4C81', '123D2F', 'B45309', '0D0D12', '7C3AED', '111827'];

  static const _effects = [
    'fade', 'fly_in', 'float_in', 'wipe', 'zoom_in', 'zoom_out', 'bounce', 'split', 'appear',
    'pulse', 'shake', 'spin', 'grow_shrink', 'flash',
    'fade_out', 'fly_out', 'shrink', 'wipe_out',
    'path_line', 'path_circle', 'path_arc',
  ];
  static const _effectLabels = {
    'fade': '淡入', 'fly_in': '飞入', 'float_in': '浮入', 'wipe': '擦除', 'zoom_in': '缩放进入',
    'zoom_out': '缩放收缩', 'bounce': '弹跳', 'split': '劈裂', 'appear': '出现',
    'pulse': '脉冲', 'shake': '抖动', 'spin': '旋转', 'grow_shrink': '放大缩小', 'flash': '闪烁',
    'fade_out': '淡出', 'fly_out': '飞出', 'shrink': '缩小退出', 'wipe_out': '擦除退出',
    'path_line': '直线路径', 'path_circle': '圆形路径', 'path_arc': '弧形路径',
  };
  static const _triggers = ['with_click', 'with_prev', 'after_prev', 'auto'];
  static const _triggerLabels = {
    'with_click': '单击时', 'with_prev': '与上一动画同时', 'after_prev': '上一动画之后', 'auto': '自动',
  };
  static const _dirs = ['l', 'r', 'u', 'd'];
  static const _dirLabels = {'l': '从左', 'r': '从右', 'u': '从上', 'd': '从下'};
  static const _easings = ['ease_out', 'ease_in', 'ease_in_out', 'linear', 'ease_out_back', 'bounce', 'spring'];
  static const _easingLabels = {
    'ease_out': '缓出', 'ease_in': '缓入', 'ease_in_out': '缓入缓出', 'linear': '线性',
    'ease_out_back': '回弹', 'bounce': '弹跳', 'spring': '弹簧',
  };

  String get _absDeckPath {
    final p = widget.deckPath;
    return p.startsWith('/') ? p : '${widget.workspaceDir}/$p';
  }

  String _resolveImage(String p) => p.startsWith('/') ? p : '${widget.workspaceDir}/$p';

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
      // 【首次打开：把商务模板直接铺成 ppt/deck.md】
      //   用户一进来看到 6 页成稿，不是空白页。
      final tpl = pptTemplates.first;
      final src = tpl.files['ppt/business.deck.md'] ?? '';
      final dest = File(_absDeckPath);
      await dest.parent.create(recursive: true);
      await dest.writeAsString(src);
      for (final e in tpl.files.entries) {
        if (e.key == 'ppt/business.deck.md') continue;
        final tf = File('${widget.workspaceDir}/${e.key}');
        if (!tf.existsSync()) {
          await tf.parent.create(recursive: true);
          await tf.writeAsString(e.value);
        }
      }
      _deck = parseDeck(src, name: 'deck');
    }
    if (_deck.slides.isEmpty) _deck = parseDeck(_blankDeck());
    setState(() => _loading = false);
  }

  static String _blankDeck() => 'bg:#0F4C81\n# 新演示文稿\n## 副标题\n- 第一个要点';

  Slide? get _slide =>
      _deck.slides.isEmpty ? null : _deck.slides[_sel.clamp(0, _deck.slides.length - 1)];

  void _markDirty() {
    _dirty = true;
    setState(() {});
  }

  Future<void> _save() async {
    final f = File(_absDeckPath);
    await f.parent.create(recursive: true);
    await f.writeAsString(serializeDeck(_deck));
    setState(() => _dirty = false);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('已保存 ${widget.deckPath}'),
        duration: const Duration(milliseconds: 1200),
      ));
    }
  }

  Future<void> _export({bool encrypt = false}) async {
    final res = PptxWriter(_deck, resolveImage: _resolveImage).build();
    var bytes = res.bytes;
    final outputDir = widget.exportDirectory ?? '${widget.workspaceDir}/ppt';
    var outPath = '$outputDir/deck.pptx';
    if (encrypt) {
      final ctrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('加密导出'),
          content: TextField(
            controller: ctrl,
            obscureText: true,
            autofocus: true,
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
      outPath = '$outputDir/deck-enc.pptx';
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

  void _preview() => _showDeck(_deck, initialPage: _sel);

  void _showDeck(Deck deck, {int initialPage = 0}) {
    final page = QudsPptxPage.fromDeck(deck,
      directory: Directory('${widget.workspaceDir}/ppt'),
      resolveImage: _resolveImage,
      initialPage: initialPage,
    );
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));
  }

  // ---------------- 页操作 ----------------

  void _addSlide() {
    _deck.slides.add(Slide());
    _sel = _deck.slides.length - 1;
    _selBoxId = null;
    _markDirty();
  }

  void _delSlide() {
    if (_deck.slides.length <= 1) return;
    _deck.slides.removeAt(_sel);
    _sel = _sel.clamp(0, _deck.slides.length - 1);
    _selBoxId = null;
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

  // ---------------- 素材 ----------------

  String _nextBoxId(Slide s) {
    var maxN = 1;
    for (final b in s.boxes) {
      final m = RegExp(r'box(\d+)').firstMatch(b.id);
      if (m != null) {
        final n = int.tryParse(m.group(1)!) ?? 0;
        if (n > maxN) maxN = n;
      }
    }
    return 'box${maxN + 1}';
  }

  List<File> _scanWorkspace({bool ppt = false, bool images = false}) {
    final out = <File>[];
    final root = Directory(widget.workspaceDir);
    if (!root.existsSync()) return out;
    void walk(Directory d, int depth) {
      if (depth > 4) return;
      try {
        for (final e in d.listSync(followLinks: false)) {
          final name = e.path.split('/').last;
          if (name.startsWith('.')) continue;
          if (e is Directory) {
            if (name == 'build' || name == '.dart_tool' || name == 'assets_old') continue;
            walk(e, depth + 1);
          } else if (e is File) {
            final lower = name.toLowerCase();
            if (ppt) {
              if (lower.endsWith('.pptx') ||
                  lower.endsWith('.pptx.enc') ||
                  (lower.endsWith('.md') && (e.path.contains('/ppt/') || lower.contains('deck')))) {
                out.add(e);
              }
            }
            if (images) {
              if (lower.endsWith('.png') ||
                  lower.endsWith('.jpg') ||
                  lower.endsWith('.jpeg') ||
                  lower.endsWith('.gif') ||
                  lower.endsWith('.webp')) {
                out.add(e);
              }
            }
          }
        }
      } catch (_) {}
    }

    walk(root, 0);
    return out;
  }

  Future<void> _insertImage() async {
    final s = _slide;
    if (s == null) return;
    final src = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 14),
          Text('插入图片', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AColors.ink)),
          const SizedBox(height: 8),
          ListTile(
            leading: Icon(Icons.photo_library_outlined, color: AColors.accent),
            title: const Text('从相册选择'),
            subtitle: const Text('自动拷贝进工作区 ppt/assets/'),
            onTap: () => Navigator.pop(ctx, 'gallery'),
          ),
          ListTile(
            leading: Icon(Icons.folder_open_outlined, color: AColors.accent),
            title: const Text('从工作区选择'),
            subtitle: const Text('工作区里的 png / jpg / gif / webp'),
            onTap: () => Navigator.pop(ctx, 'workspace'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (src == null) return;
    String? rel;
    if (src == 'gallery') {
      final x = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (x == null) return;
      final ext = x.path.contains('.') ? x.path.split('.').last : 'png';
      final dir = Directory('${widget.workspaceDir}/ppt/assets');
      await dir.create(recursive: true);
      final dest = '${dir.path}/img_${DateTime.now().millisecondsSinceEpoch}.$ext';
      await File(x.path).copy(dest);
      rel = 'ppt/assets/${dest.split('/').last}';
    } else {
      final files = _scanWorkspace(images: true);
      if (files.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('工作区里没有图片（png / jpg / gif / webp）')));
        }
        return;
      }
      rel = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: AColors.surface,
        isScrollControlled: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
        builder: (ctx) => SafeArea(
          child: SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.5,
            child: ListView.builder(
              itemCount: files.length,
              itemBuilder: (c, i) {
                final f = files[i];
                final r = f.path.startsWith(widget.workspaceDir)
                    ? f.path.substring(widget.workspaceDir.length + 1)
                    : f.path;
                return ListTile(
                  dense: true,
                  leading: Icon(Icons.image_outlined, size: 18, color: AColors.accent),
                  title: Text(f.path.split('/').last, style: const TextStyle(fontSize: 13)),
                  subtitle: Text(r, style: TextStyle(fontSize: 11, color: AColors.muted)),
                  onTap: () => Navigator.pop(ctx, r),
                );
              },
            ),
          ),
        ),
      );
    }
    if (rel == null) return;
    s.boxes.add(PptBox(
      id: _nextBoxId(s),
      kind: 'image',
      imagePath: rel,
      x: 3000000,
      y: 2600000,
      w: 6200000,
      h: 3600000,
    ));
    HapticFeedback.selectionClick();
    _markDirty();
  }

  void _insertTextBox() {
    final s = _slide;
    if (s == null) return;
    s.boxes.add(PptBox(
      id: _nextBoxId(s),
      kind: 'text',
      text: '新文本',
      x: 838200,
      y: 3200000,
      w: 6000000,
      h: 800000,
    ));
    _markDirty();
  }

  Future<Deck?> _readDeckFile(File f) async {
    try {
      return parseDeck(await f.readAsString(), name: f.uri.pathSegments.last);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('打开失败：$error')));
      return null;
    }
  }

  Future<Uint8List?> _readPptxBytes(File f) async {
    final raw = await f.readAsBytes();
    var password = '';
    if (PptCrypto.isCocoonEncrypted(raw)) {
      if (!mounted) return null;
      final ctrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('该 PPT 已加密'),
          content: TextField(
            controller: ctrl,
            obscureText: true,
            autofocus: true,
            decoration: const InputDecoration(labelText: '输入密码'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('解密')),
          ],
        ),
      );
      if (ok != true) return null;
      password = ctrl.text;
    }
    try {
      return PptCrypto.readMaybeEncrypted(f.path, password);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('打开失败：$e')));
      }
      return null;
    }
  }

  bool _importingPptx = false;

  Future<void> _importPptx() async {
    if (_importingPptx) return;
    setState(() => _importingPptx = true);
    Directory? incomplete;
    try {
      final selected = await openFile(acceptedTypeGroups: [
        if (Platform.isAndroid)
          const XTypeGroup(label: 'PPTX', mimeTypes: [
            'application/vnd.openxmlformats-officedocument.presentationml.presentation',
            'application/octet-stream',
          ])
        else if (Platform.isIOS)
          const XTypeGroup(label: 'PPTX', uniformTypeIdentifiers: [
            'org.openxmlformats.presentationml.presentation',
          ])
        else
          const XTypeGroup(label: 'PPTX', extensions: ['pptx']),
      ]);
      if (selected == null || !mounted) return;
      if (!selected.name.toLowerCase().endsWith('.pptx')) {
        throw const FormatException('请选择 .pptx 文件');
      }
      final bytes = await selected.readAsBytes();
      if (!mounted) return;
      final root = Directory('${widget.workspaceDir}/ppt/imports').absolute;
      await root.create(recursive: true);
      final dir = await root.createTemp('deck-');
      incomplete = dir;
      await File('${dir.path}/original.pptx').writeAsBytes(bytes);
      if (!mounted) return;
      incomplete = null;
      Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => QudsPptxPage(bytes: bytes, title: selected.name, directory: dir),
      ));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导入失败：$error')),
        );
      }
    } finally {
      final abandoned = incomplete;
      if (abandoned != null) {
        try {
          await abandoned.delete(recursive: true);
        } on FileSystemException {
          // Preserve the original error shown by the import operation.
        }
      }
      if (mounted) setState(() => _importingPptx = false);
    }
  }

  Future<bool> _showWorkspacePptx(File file, {bool preview = false}) async {
    final lower = file.path.toLowerCase();
    final encrypted = lower.endsWith('.pptx.enc');
    if (!lower.endsWith('.pptx') && !encrypted) return false;
    try {
      final original = await file.readAsBytes();
      final bytes = encrypted ? await _readPptxBytes(file) : original;
      if (bytes == null || !mounted) return true;
      final dir = preview ? file.parent : await QudsPptxPage.keepOriginal(widget.workspaceDir, original, encrypted: encrypted);
      if (mounted) {
        Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => QudsPptxPage(
          bytes: bytes, title: file.uri.pathSegments.last, directory: dir, preview: preview,
        )));
      }
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('打开失败：$error')));
    }
    return true;
  }

  Future<void> _showWorkspacePpts() async {
    final files = _scanWorkspace(ppt: true);
    if (files.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('工作区里还没有 PPT（.pptx / .pptx.enc / .deck.md）')));
      }
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.55,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text('工作区 PPT',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AColors.ink)),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: files.length,
                itemBuilder: (c, i) {
                  final f = files[i];
                  final rel = f.path.startsWith(widget.workspaceDir)
                      ? f.path.substring(widget.workspaceDir.length + 1)
                      : f.path;
                  final isMd = f.path.toLowerCase().endsWith('.md');
                  return ListTile(
                    dense: true,
                    leading: Icon(isMd ? Icons.description_outlined : Icons.slideshow,
                        size: 18, color: AColors.accent),
                    title: Text(f.path.split('/').last,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    subtitle: Text(rel, style: TextStyle(fontSize: 11, color: AColors.muted)),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: '预览',
                        icon: Icon(Icons.play_circle_outline, size: 20, color: AColors.accent),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          if (await _showWorkspacePptx(f, preview: true)) return;
                          final deck = await _readDeckFile(f);
                          if (deck != null && deck.slides.isNotEmpty && mounted) _showDeck(deck);
                        },
                      ),
                      IconButton(
                        tooltip: '载入编辑',
                        icon: Icon(Icons.edit_outlined, size: 18, color: AColors.ink),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          if (await _showWorkspacePptx(f)) return;
                          final deck = await _readDeckFile(f);
                          if (deck == null || deck.slides.isEmpty || !mounted) return;
                          setState(() {
                            _deck = deck;
                            _sel = 0;
                            _selBoxId = null;
                            _dirty = true;
                          });
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text('已载入 ${f.path.split('/').last}（保存将写回 ${widget.deckPath}）'),
                              duration: const Duration(milliseconds: 1600),
                            ));
                          }
                        },
                      ),
                    ]),
                  );
                },
              ),
            ),
          ]),
        ),
      ),
    );
  }

  // ---------------- 动画编辑 sheet ----------------

  Future<void> _editAnim(int i) async {
    final s = _slide;
    if (s == null || i >= s.anims.length) return;
    final a = s.anims[i];
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        Widget drop<T>(String label, T value, List<T> items, String Function(T) labelOf, ValueChanged<T> on) {
          final v = items.contains(value) ? value : items.first;
          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: [
              SizedBox(width: 64, child: Text(label, style: TextStyle(fontSize: 12, color: AColors.muted))),
              Expanded(
                child: DropdownButton<T>(
                  value: v,
                  isExpanded: true,
                  isDense: true,
                  items: [for (final it in items) DropdownMenuItem(value: it, child: Text(labelOf(it), style: const TextStyle(fontSize: 13)))],
                  onChanged: (nv) {
                    if (nv != null) {
                      on(nv);
                      setS(() {});
                      _markDirty();
                    }
                  },
                ),
              ),
            ]),
          );
        }

        final targets = s.boxes.isEmpty ? ['box2'] : s.boxes.map((b) => b.id).toList();
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, 14 + MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('动画 ${i + 1}', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AColors.ink)),
              const SizedBox(height: 8),
              drop<String>('目标', a.target, targets, (v) => v, (v) => a.target = v),
              drop<String>('效果', a.effect, _effects, (v) => _effectLabels[v] ?? v, (v) {
                a.effect = v;
                const entr = ['appear', 'fade', 'fly_in', 'float_in', 'wipe', 'zoom_in', 'zoom_out', 'bounce', 'split'];
                const emph = ['pulse', 'shake', 'spin', 'grow_shrink', 'flash'];
                const exit = ['fade_out', 'fly_out', 'shrink', 'wipe_out'];
                a.kind = entr.contains(v) ? 'entrance' : emph.contains(v) ? 'emphasis' : exit.contains(v) ? 'exit' : 'motion';
              }),
              drop<String>('触发', a.trigger, _triggers, (v) => _triggerLabels[v] ?? v, (v) => a.trigger = v),
              drop<String>('方向', a.dir, _dirs, (v) => _dirLabels[v] ?? v, (v) => a.dir = v),
              drop<String>('缓动', a.easing, _easings, (v) => _easingLabels[v] ?? v, (v) => a.easing = v),
              drop<int>('时长', a.durMs, [300, 500, 800, 1200], (v) => '${v}ms', (v) => a.durMs = v),
              drop<int>('延迟', a.delayMs, [0, 100, 200, 500], (v) => '${v}ms', (v) => a.delayMs = v),
            ]),
          ),
        );
      }),
    );
  }

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final size = MediaQuery.of(context).size;
    final landscape = size.width > size.height;
    // 【横版】宽屏（>=840）或手机横屏都走横版三栏：
    //   左胶片列 + 中画布 + 右编辑面板。竖屏才走上下堆叠。
    final wide = size.width >= 840 || landscape;
    final s = _slide!;
    return Scaffold(
      backgroundColor: AColors.paper,
      appBar: AppBar(
        backgroundColor: AColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        toolbarHeight: landscape ? 40 : 50,
        automaticallyImplyLeading: true,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(_dirty ? '演示文稿 ●' : '演示文稿',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AColors.ink)),
            Text('${_sel + 1} / ${_deck.slides.length} 页 · ${widget.workspaceDir.split('/').last}',
                style: TextStyle(fontSize: 10.5, color: AColors.muted)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '放映',
            onPressed: _preview,
            icon: Icon(Icons.play_arrow_rounded, size: 26, color: Colors.green.shade600),
          ),
          IconButton(
            tooltip: '保存',
            onPressed: _save,
            icon: Icon(Icons.save_outlined, size: 20, color: AColors.ink),
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, size: 21, color: AColors.ink),
            onSelected: (v) {
              if (v == 'pptx') _export(encrypt: false);
              if (v == 'enc') _export(encrypt: true);
              if (v == 'workspace') _showWorkspacePpts();
              if (v == 'import') _importPptx();
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'import', enabled: !_importingPptx, child: const Text('导入 PPTX…')),
              PopupMenuItem(value: 'pptx', child: Text('导出 pptx')),
              PopupMenuItem(value: 'enc', child: Text('加密导出（AES-256）')),
              PopupMenuItem(value: 'workspace', child: Text('工作区 PPT…')),
            ],
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: AColors.lineSoft),
        ),
      ),
      body: wide ? _buildWide(s) : _buildPhone(s),
    );
  }

  Widget _editCanvas(Slide slide) => PptEditCanvas(
        key: ObjectKey(slide),
        slide: slide,
        resolveImage: _resolveImage,
        selectedId: _selBoxId,
        onSelect: (id) {
          if (id != _selBoxId) setState(() => _selBoxId = id);
        },
        onChanged: _markDirty,
      );

  void _selectSlide(int index) => setState(() {
        _sel = index;
        _selBoxId = null;
      });

  void _removeBox(PptBox box) {
    final slide = _slide;
    if (slide == null || !slide.boxes.remove(box)) return;
    slide.anims.removeWhere((anim) => anim.target == box.id);
    if (_selBoxId == box.id) _selBoxId = null;
    _markDirty();
  }

  Widget _selectionBar(Slide slide) {
    final box = slide.boxes.where((b) => b.id == _selBoxId).firstOrNull;
    if (box == null) return const SizedBox(height: 48);
    final isImage = box.kind == 'image';
    return SizedBox(
      height: 48,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(children: [
          Expanded(child: Text(
            isImage ? '拖动角柄调整尺寸' : '字号',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: AColors.muted),
          )),
          if (!isImage) _fontControls(box),
          IconButton(
            tooltip: '删除所选元素',
            onPressed: () => _removeBox(box),
            icon: const Icon(Icons.delete_outline, size: 20),
          ),
        ]),
      ),
    );
  }

  Widget _buildPhone(Slide s) {
    return LayoutBuilder(builder: (context, constraints) => Column(
      children: [
        // Leave space for the tool bar and filmstrip when the keyboard opens.
        Container(
          constraints: BoxConstraints(maxHeight: (constraints.maxHeight - 180).clamp(0.0, double.infinity).toDouble()),
          color: const Color(0xFF0B0C0F),
          padding: const EdgeInsets.all(10),
          child: Center(
            heightFactor: 1,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: _editCanvas(s),
              ),
            ),
          ),
        ),
        _selectionBar(s),
        // 胶片条
        _buildFilmStrip(),
        // 分段面板
        _buildTabBar(),
        Expanded(child: _buildPanel(s)),
      ],
    ));
  }

  Widget _buildWide(Slide s) {
    final landscape = MediaQuery.of(context).size.width > MediaQuery.of(context).size.height;
    // 【横版三栏】左胶片列 | 中画布（+ 页导航）| 右编辑面板
    //   手机横屏（高度 ~390）必须把面板放右边，堆在下边会挤扁画布。
    return Row(
      children: [
        SizedBox(width: landscape ? 128 : 150, child: _buildFilmStripVertical()),
        Expanded(
          child: Column(
            children: [
              Expanded(
                child: Container(
                  color: const Color(0xFF0B0C0F),
                  padding: EdgeInsets.all(landscape ? 8 : 14),
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: _editCanvas(s),
                      ),
                    ),
                  ),
                ),
              ),
              // 画布下方一条细导航
              Container(
                height: 34,
                color: const Color(0xFF12141A),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.chevron_left, size: 20, color: Colors.white70),
                      onPressed: _sel > 0 ? () => _selectSlide(_sel - 1) : null,
                    ),
                    Text('${_sel + 1} / ${_deck.slides.length}',
                        style: const TextStyle(fontSize: 11, color: Colors.white60)),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.chevron_right, size: 20, color: Colors.white70),
                      onPressed: _sel < _deck.slides.length - 1
                          ? () => _selectSlide(_sel + 1)
                          : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          width: landscape ? 300 : 330,
          child: Column(
            children: [
              _selectionBar(s),
              _buildTabBar(),
              Expanded(child: _buildPanel(s)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _thumb(int i) {
    final sel = i == _sel;
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() {
          _sel = i;
          _selBoxId = null;
        });
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        margin: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: sel ? AColors.accent : AColors.line,
            width: sel ? 2 : 1,
          ),
          boxShadow: sel
              ? [BoxShadow(color: AColors.accent.withValues(alpha: 0.35), blurRadius: 8)]
              : null,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: PptCanvas(deck: _deck, pageIndex: i, resolveImage: _resolveImage),
          ),
        ),
      ),
    );
  }

  Widget _buildFilmStrip() {
    return Container(
      height: 76,
      color: AColors.surface,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              itemCount: _deck.slides.length,
              itemBuilder: (context, i) => SizedBox(width: 106, child: Center(child: _thumb(i))),
            ),
          ),
          _stripBtn(Icons.add, '加页', _addSlide),
          _stripBtn(Icons.delete_outline, '删页', _delSlide),
          _stripBtn(Icons.arrow_upward, '上移', () => _moveSlide(-1)),
          _stripBtn(Icons.arrow_downward, '下移', () => _moveSlide(1)),
        ],
      ),
    );
  }

  Widget _buildFilmStripVertical() {
    return Container(
      color: AColors.surface,
      child: Column(
        children: [
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(6),
              itemCount: _deck.slides.length,
              itemBuilder: (context, i) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _thumb(i),
              ),
            ),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            _stripBtn(Icons.add, '加页', _addSlide),
            _stripBtn(Icons.delete_outline, '删页', _delSlide),
          ]),
        ],
      ),
    );
  }

  Widget _stripBtn(IconData icon, String tip, VoidCallback onTap) {
    return Tooltip(
      message: tip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 18, color: AColors.muted),
        ),
      ),
    );
  }

  Widget _buildTabBar() {
    const labels = ['内容', '外观', '动画', '素材'];
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AColors.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _tab = i);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  decoration: BoxDecoration(
                    color: _tab == i ? AColors.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    boxShadow: _tab == i
                        ? [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 6, offset: const Offset(0, 1))]
                        : null,
                  ),
                  child: Text(
                    labels[i],
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: _tab == i ? FontWeight.w700 : FontWeight.w500,
                      color: _tab == i ? AColors.accent : AColors.muted,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPanel(Slide s) {
    switch (_tab) {
      case 0:
        return _buildContentPanel(s);
      case 1:
        return _buildLookPanel(s);
      case 2:
        return _buildAnimPanel(s);
      default:
        return _buildMaterialPanel(s);
    }
  }

  // ---------------- 内容面板 ----------------

  Widget _buildContentPanel(Slide s) {
    if (s.boxes.isEmpty) {
      return Center(
        child: TextButton.icon(
          onPressed: _insertTextBox,
          icon: const Icon(Icons.text_fields, size: 18),
          label: const Text('添加文本框'),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      children: [
        for (final b in s.boxes)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _boxCard(b),
          ),
      ],
    );
  }

  Widget _boxCard(PptBox b) {
    final kindLabel = switch (b.kind) {
      'title' => '标题',
      'subtitle' => '副标题',
      'bullets' => '要点',
      'image' => '图片',
      _ => '文本',
    };
    final icon = switch (b.kind) {
      'title' => Icons.title,
      'subtitle' => Icons.short_text,
      'bullets' => Icons.format_list_bulleted,
      'image' => Icons.image_outlined,
      _ => Icons.text_fields,
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: AColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AColors.lineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(icon, size: 15, color: AColors.accent),
            const SizedBox(width: 5),
            Text(kindLabel,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AColors.accent)),
            const Spacer(),
            GestureDetector(
              onTap: () => _removeBox(b),
              child: Icon(Icons.close, size: 15, color: AColors.muted.withValues(alpha: 0.7)),
            ),
          ]),
          const SizedBox(height: 6),
          if (b.kind == 'image')
            Row(children: [
              Icon(Icons.image_outlined, size: 14, color: AColors.muted),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  b.imagePath ?? '（未设置图片）',
                  style: TextStyle(fontSize: 11.5, color: AColors.muted),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ])
          else
            TextFormField(
              key: ValueKey('tf-$_sel-${b.id}-${b.kind}'),
              initialValue: b.text,
              maxLines: b.kind == 'title' ? 1 : 4,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: AColors.line),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              ),
              onChanged: (v) {
                b.text = v;
                _dirty = true;
              },
            ),
        ],
      ),
    );
  }

  // ---------------- 外观面板 ----------------

  Widget _buildLookPanel(Slide s) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      children: [
        Text('页面背景', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AColors.ink)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final bg in _bgs)
            GestureDetector(
              onTap: () {
                s.bg = bg;
                _markDirty();
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Color(int.parse('FF$bg', radix: 16)),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: s.bg == bg ? AColors.accent : AColors.line,
                    width: s.bg == bg ? 2.5 : 1,
                  ),
                ),
                child: s.bg == bg
                    ? Icon(Icons.check, size: 16,
                        color: _isDark(bg) ? Colors.white : Colors.black87)
                    : null,
              ),
            ),
        ]),
        const SizedBox(height: 16),
        Text('字号', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AColors.ink)),
        const SizedBox(height: 6),
        for (final b in s.boxes.where((b) => b.kind != 'image'))
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: [
              Expanded(
                child: Text(
                  (b.text.isEmpty ? b.id : b.text.split('\n').first),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: AColors.muted),
                ),
              ),
              _fontControls(b),
            ]),
          ),
      ],
    );
  }

  Widget _fontControls(PptBox box) {
    final pt = box.effectiveFontSize;
    void step(double delta) {
      box.fontSize = (pt + delta).clamp(8.0, 96.0).toDouble();
      growPptTextFrame(box, context);
      _markDirty();
    }

    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        tooltip: '减小字号',
        onPressed: pt > 8 ? () => step(-2) : null,
        icon: const Icon(Icons.remove, size: 18),
      ),
      SizedBox(
        width: 48,
        child: Text('${pt.round()} pt', textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AColors.ink),
        ),
      ),
      IconButton(
        tooltip: '增大字号',
        onPressed: pt < 96 ? () => step(2) : null,
        icon: const Icon(Icons.add, size: 18),
      ),
    ]);
  }

  // ---------------- 动画面板 ----------------

  Widget _buildAnimPanel(Slide s) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      children: [
        Row(children: [
          Text('本页动画（${s.anims.length}）',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AColors.ink)),
          const Spacer(),
          TextButton.icon(
            onPressed: () {
              final firstBox = s.boxes.isEmpty ? 'box2' : s.boxes.first.id;
              s.anims.add(AnimSpec(target: firstBox, kind: 'entrance', effect: 'fade'));
              _markDirty();
            },
            icon: const Icon(Icons.add, size: 16),
            label: const Text('添加动画'),
          ),
        ]),
        if (s.anims.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              '还没有动画。添加后可在放映时逐条播放；\n点任一条可改目标 / 效果 / 触发 / 方向 / 缓动 / 时长。',
              style: TextStyle(fontSize: 12, color: AColors.muted, height: 1.5),
            ),
          ),
        for (var i = 0; i < s.anims.length; i++)
          _animRow(s, i),
      ],
    );
  }

  Widget _animRow(Slide s, int i) {
    final a = s.anims[i];
    final targetText = _boxPreview(s, a.target);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _editAnim(i),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: AColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AColors.lineSoft),
          ),
          child: Row(children: [
            Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AColors.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text('${i + 1}',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AColors.accent)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${_effectLabels[a.effect] ?? a.effect} → $targetText',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AColors.ink)),
                Text(
                  '${_triggerLabels[a.trigger] ?? a.trigger} · ${a.durMs}ms · ${_easingLabels[a.easing] ?? a.easing}',
                  style: TextStyle(fontSize: 10.5, color: AColors.muted),
                ),
              ]),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.delete_outline, size: 17, color: AColors.muted),
              onPressed: () {
                s.anims.removeAt(i);
                _markDirty();
              },
            ),
          ]),
        ),
      ),
    );
  }

  String _boxPreview(Slide s, String id) {
    for (final b in s.boxes) {
      if (b.id == id) {
        final t = b.text.split('\n').first;
        return t.isEmpty ? id : t;
      }
    }
    return id;
  }

  // ---------------- 素材面板 ----------------

  Widget _buildMaterialPanel(Slide s) {
    final images = s.boxes.where((b) => b.kind == 'image').toList();
    final wsPpts = _scanWorkspace(ppt: true);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
      children: [
        Row(children: [
          Expanded(
            child: _materialBtn(
              Icons.add_photo_alternate_outlined,
              '插入图片',
              '相册 / 工作区',
              _insertImage,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _materialBtn(
              Icons.text_fields,
              '文本框',
              '加一个文本框',
              _insertTextBox,
            ),
          ),
        ]),
        const SizedBox(height: 14),
        Text('本页图片（${images.length}）',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AColors.ink)),
        const SizedBox(height: 6),
        if (images.isEmpty)
          Text('本页还没有图片。点「插入图片」从相册或工作区选。',
              style: TextStyle(fontSize: 12, color: AColors.muted)),
        for (final b in images)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: AColors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AColors.lineSoft),
            ),
            child: Row(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 54,
                  height: 34,
                  child: Image.file(
                    File(_resolveImage(b.imagePath ?? '')),
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      color: AColors.surfaceAlt,
                      child: Icon(Icons.broken_image_outlined, size: 16, color: AColors.muted),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  b.imagePath ?? '',
                  style: TextStyle(fontSize: 11, color: AColors.muted),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.delete_outline, size: 17, color: AColors.muted),
                onPressed: () {
                  s.boxes.remove(b);
                  _markDirty();
                },
              ),
            ]),
          ),
        const SizedBox(height: 14),
        Row(children: [
          Text('工作区 PPT（${wsPpts.length}）',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AColors.ink)),
          const Spacer(),
          TextButton(
            onPressed: _showWorkspacePpts,
            child: const Text('打开列表'),
          ),
        ]),
        if (wsPpts.isEmpty)
          Text('工作区还没有 .pptx / .pptx.enc / .deck.md 文件。',
              style: TextStyle(fontSize: 12, color: AColors.muted)),
        for (final f in wsPpts.take(8))
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              f.path.toLowerCase().endsWith('.md') ? Icons.description_outlined : Icons.slideshow,
              size: 18,
              color: AColors.accent,
            ),
            title: Text(f.path.split('/').last, style: const TextStyle(fontSize: 12.5)),
            onTap: _showWorkspacePpts,
          ),
      ],
    );
  }

  Widget _materialBtn(IconData icon, String title, String sub, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AColors.lineSoft),
        ),
        child: Row(children: [
          Icon(icon, size: 20, color: AColors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AColors.ink)),
              Text(sub, style: TextStyle(fontSize: 10.5, color: AColors.muted)),
            ]),
          ),
        ]),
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