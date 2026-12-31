// AI 的 PPT 工具面（5 个 ppt_* 工具，进 tool_modules 的 'ppt' 模块）。
//
// ppt_generate    片源（Markdown 或工作区 deck.md）→ pptx（可加密）
// ppt_preview     打开全屏动画预览（Rust 引擎通道）
// ppt_read        读工作区已有 pptx/加密 pptx 的骨架（改稿回路）
// ppt_template    把内置模板 4 套写进当前工作区
// ppt_open_editor 打开手机端 PPT 编辑页
//
// 桥接约定（与 tool_registry 一致）：
//   workspaceDir  当前对话工作区根
//   onPreview     把 PptPreviewView 推到前台（由 main.dart 注入）
//   onOpenEditor  打开编辑页（由 main.dart 注入）
import 'dart:convert';
import 'dart:io';

import '../ui/ide/ide_controller.dart';
import 'crypto_pptx.dart';
import 'md_deck.dart';
import 'ppt_templates.dart';
import 'pptx_reader.dart';
import 'pptx_writer.dart';
import '../agent/tool_types.dart';

class PptUiHooks {
  static void Function(String deckPath)? onPreviewFile;

  /// onOpenEditor(工作区根, deckPath) —— 由 main.dart 注入。
  static void Function(String workspaceDir, String deckPath)? onOpenEditor;
}

class PptToolSpecs {
  static const specs = <ToolSpec>[
    ToolSpec(
      'ppt_generate',
      '生成 PPT。source 直接给 Markdown 片源，或 source_path 给工作区相对路径；password 非空则输出 Cocoon 加密 pptx（AES-256，App 内可直接打开，别处不可）。产物写到 工作区/ppt/<name>.pptx。片源语法：--- 分页 / # 标题 / ## 副标题 / - 要点 / bg:#RRGGBB / ```anim 动画块(target/effect/trigger/dur/dir/easing)。动画效果：appear fade fly_in float_in wipe zoom_in zoom_out bounce split | pulse shake spin grow_shrink flash | fade_out fly_out shrink wipe_out | path_line path_circle path_arc。目标用 box2/box3…（box1 为标题时从 box2 起）。',
      '{"type":"object","properties":{"source":{"type":"string","description":"Markdown 片源全文"},"source_path":{"type":"string","description":"或：工作区里的 deck.md 相对路径"},"name":{"type":"string","description":"输出文件名（不带扩展名，默认 deck）"},"password":{"type":"string","description":"可选，加密导出密码"}},"required":[]}',
    ),
    ToolSpec(
      'ppt_preview',
      '全屏播放 PPT 动画预览（Rust 引擎逐帧采样）。path 为工作区里的 pptx/加密 pptx/deck.md 相对路径。',
      '{"type":"object","properties":{"path":{"type":"string"},"password":{"type":"string","description":"加密 pptx 的密码"}},"required":["path"]}',
    ),
    ToolSpec(
      'ppt_read',
      '读取 PPT 骨架用于改稿：每页文本、字号、背景、动画时间线。支持普通与 Cocoon 加密 pptx。',
      '{"type":"object","properties":{"path":{"type":"string"},"password":{"type":"string"}},"required":["path"]}',
    ),
    ToolSpec(
      'ppt_template',
      '把内置 PPT 模板写进当前工作区 ppt/ 目录（不覆盖同名文件）。id：business 商务汇报 / tech 技术分享 / edu 课程讲义 / dark 路演发布。写完提示用户可用 ppt_open_editor 或 ppt_generate 继续。',
      '{"type":"object","properties":{"id":{"type":"string","enum":["business","tech","edu","dark"]}},"required":["id"]}',
    ),
    ToolSpec(
      'ppt_open_editor',
      '打开手机端 PPT 编辑页（页列表/文本/背景/动画可视化编辑，支持导出与加密导出）。deck_path 默认 ppt/deck.md。',
      '{"type":"object","properties":{"deck_path":{"type":"string"}},"required":[]}',
    ),
  ];
}

class PptToolHandler {
  PptToolHandler({required this.workspaceDir});

  final String workspaceDir;

  String _abs(String rel) =>
      rel.startsWith('/') ? rel : '$workspaceDir/${rel.replaceFirst(RegExp(r'^/+'), '')}';

  Future<String> run(String name, Map<String, dynamic> a) async {
    try {
      switch (name) {
        case 'ppt_generate':
          return _generate(a);
        case 'ppt_preview':
          return _preview(a);
        case 'ppt_read':
          return await _read(a);
        case 'ppt_template':
          return await _template(a);
        case 'ppt_open_editor':
          return _openEditor(a);
        default:
          return jsonEncode({'ok': false, 'error': '未知 PPT 工具 $name'});
      }
    } on PptNeedPassword catch (e) {
      return jsonEncode({'ok': false, 'error': '$e', 'need_password': true});
    } on PptWrongPassword catch (e) {
      return jsonEncode({'ok': false, 'error': '$e', 'need_password': true});
    } on PptFormatException catch (e) {
      return jsonEncode({'ok': false, 'error': '$e'});
    } catch (e) {
      return jsonEncode({'ok': false, 'error': '$e'});
    }
  }

  String _generate(Map<String, dynamic> a) {
    String md;
    final src = '${a['source'] ?? ''}';
    final srcPath = '${a['source_path'] ?? ''}'.trim();
    if (src.trim().isNotEmpty) {
      md = src;
    } else if (srcPath.isNotEmpty) {
      final f = File(_abs(srcPath));
      if (!f.existsSync()) return jsonEncode({'ok': false, 'error': '片源不存在：$srcPath'});
      md = f.readAsStringSync();
    } else {
      return jsonEncode({'ok': false, 'error': 'source 与 source_path 至少给一个'});
    }

    final name = ('${a['name'] ?? 'deck'}'.trim().isEmpty ? 'deck' : '${a['name']}')
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final deck = parseDeck(md, name: name);
    if (deck.slides.isEmpty) {
      return jsonEncode({'ok': false, 'error': '片源解析后 0 页：检查 --- 分页与 # 标题'});
    }
    // 图片相对路径 → 工作区绝对路径
    for (final s in deck.slides) {
      for (final b in s.boxes) {
        final p = b.imagePath;
        if (p != null && p.isNotEmpty && !p.startsWith('/')) {
          b.imagePath = _abs(p);
        }
      }
    }
    var bytes = PptxWriter(deck).build().bytes;
    final password = '${a['password'] ?? ''}';
    final suffix = password.isEmpty ? 'pptx' : 'pptx.enc';
    final outPath = _abs('ppt/$name.$suffix');
    if (password.isNotEmpty) {
      bytes = PptCrypto.encryptBytes(bytes, password);
    }
    final f = File(outPath);
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes);
    IdeController.instance.log('AI 生成 PPT：${IdeController.instance.relOf(outPath)}（${deck.slides.length} 页，${bytes.length} 字节）');
    return jsonEncode({
      'ok': true,
      'file': IdeController.instance.relOf(outPath),
      'slides': deck.slides.length,
      'boxes': deck.boxCount,
      'bytes': bytes.length,
      'encrypted': password.isNotEmpty,
      'hint': '调 ppt_preview 可全屏播放动画',
    });
  }

  String _preview(Map<String, dynamic> a) {
    final path = '${a['path'] ?? ''}'.trim();
    if (path.isEmpty) return jsonEncode({'ok': false, 'error': '缺少 path'});
    final abs = _abs(path);
    if (!File(abs).existsSync()) return jsonEncode({'ok': false, 'error': '文件不存在：$path'});
    PptUiHooks.onPreviewFile?.call(abs);
    return jsonEncode({'ok': true, 'previewing': path});
  }

  Future<String> _read(Map<String, dynamic> a) async {
    final path = '${a['path'] ?? ''}'.trim();
    if (path.isEmpty) return jsonEncode({'ok': false, 'error': '缺少 path'});
    final abs = _abs(path);
    final f = File(abs);
    if (!f.existsSync()) return jsonEncode({'ok': false, 'error': '文件不存在：$path'});

    final lower = abs.toLowerCase();
    Deck deck;
    if (lower.endsWith('.pptx') || lower.endsWith('.pptx.enc')) {
      final password = '${a['password'] ?? ''}';
      final zipBytes = PptCrypto.readMaybeEncrypted(abs, password);
      final r = PptxReader.read(zipBytes, extractDir: _abs('ppt/assets'));
      deck = r.deck;
    } else {
      deck = parseDeck(f.readAsStringSync());
    }
    return jsonEncode({
      'ok': true,
      'slides': [for (final s in deck.slides) {
        'bg': s.bg,
        'boxes': [for (final b in s.boxes) {
          'id': b.id,
          'kind': b.kind,
          'text': b.text,
          'font_size_pt': b.effectiveFontSize,
        }],
        'anims': [for (final an in s.anims) {
          'target': an.target,
          'effect': an.effect,
          'trigger': an.trigger,
          'dur_ms': an.durMs,
        }],
      }],
    });
  }

  Future<String> _template(Map<String, dynamic> a) async {
    final id = '${a['id'] ?? 'business'}';
    final t = pptTemplateById(id);
    final written = <String>[];
    final skipped = <String>[];
    for (final e in t.files.entries) {
      final abs = _abs(e.key);
      final f = File(abs);
      if (f.existsSync()) {
        skipped.add(e.key);
        continue;
      }
      await f.parent.create(recursive: true);
      await f.writeAsString(e.value);
      written.add(e.key);
    }
    await IdeController.instance.refreshTree();
    return jsonEncode({
      'ok': true,
      'template': t.name,
      'written': written,
      'skipped_existing': skipped,
      'hint': 'ppt_open_editor 打开编辑，或 ppt_generate source_path=ppt/xxx.deck.md 直接出包',
    });
  }

  String _openEditor(Map<String, dynamic> a) {
    final dp = ('${a['deck_path'] ?? ''}'.trim().isEmpty
        ? 'ppt/deck.md'
        : '${a['deck_path']}');
    PptUiHooks.onOpenEditor?.call(workspaceDir, dp);
    return jsonEncode({'ok': true, 'opened': dp});
  }
}