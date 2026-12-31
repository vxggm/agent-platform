// pptx 读取器（解 zip + 命名空间不敏感正则解析）。
//
// 【能力】文本框（文本/位置/字号）、页背景、图片（rels→media 解到临时目录）、
//   标准动画计时树（p:timing 的 presetClass/presetID/spid/delay 尽力还原）。
// 【加密】调用方先过 PptCrypto.readMaybeEncrypted 拿到明文 zip 字节再进来。
// 【id 对齐】shape 的 cNvPr id 从 2 起编，box id = 'box<spid>'，
//   与 Cocoon 片源动画 target 及 p:spTgt spid 三方一致。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'crypto_pptx.dart';
import 'md_deck.dart';

class PptxReadResult {
  PptxReadResult({required this.deck, required this.mediaCount});
  final Deck deck;
  final int mediaCount;
}

class PptxReader {
  /// [extractDir] 图片解包目录（建议工作区 ppt/assets/）。
  static PptxReadResult read(Uint8List zipBytes, {String extractDir = ''}) {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    final slideNames = archive.files
        .where((f) =>
            !f.isDirectory &&
            RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(f.name))
        .map((f) => f.name)
        .toList()
      ..sort(_bySlideNum);
    if (slideNames.isEmpty) {
      throw const PptFormatException('pptx 里没有幻灯片（ppt/slides/slideN.xml）');
    }

    final slides = <Slide>[];
    var mediaCount = 0;
    for (final name in slideNames) {
      final xml = utf8Xml(archive, name);
      final relsXml = utf8Xml(archive, _relsOf(name));
      final s = Slide();

      // 背景
      final bgM = RegExp(r'<p:bg>.*?srgbClr val="([0-9A-Fa-f]{6})"',
              dotAll: true)
          .firstMatch(xml);
      if (bgM != null) s.bg = bgM.group(1)!.toUpperCase();

      // 文本框与图片（按出现顺序，shape id 取 cNvPr id）
      final spBlocks = RegExp(r'<p:sp>[\s\S]*?</p:sp>').allMatches(xml);
      for (final m in spBlocks) {
        final blk = m.group(0)!;
        final idM = RegExp(r'<p:cNvPr id="(\d+)"').firstMatch(blk);
        final spid = idM == null ? slides.length + 2 : int.parse(idM.group(1)!);
        final texts =
            RegExp(r'<a:t>([\s\S]*?)</a:t>').allMatches(blk).map((e) => _xmlUnesc(e.group(1)!));
        final text = texts.join('\n').trim();
        if (text.isEmpty) continue;
        final off = RegExp(r'<a:off x="(-?\d+)" y="(-?\d+)"/>').firstMatch(blk);
        final ext = RegExp(r'<a:ext cx="(\d+)" cy="(\d+)"/>').firstMatch(blk);
        final szM = RegExp(r'sz="(\d+)"').firstMatch(blk);
        final colM = RegExp(r'<a:solidFill><a:srgbClr val="([0-9A-Fa-f]{6})"/>')
            .firstMatch(blk);
        final algnM = RegExp(r'algn="(ctr|r)"').firstMatch(blk);
        s.boxes.add(PptBox(
          id: 'box$spid',
          kind: s.boxes.isEmpty ? 'title' : 'text',
          text: text,
          x: off == null ? 838200 : double.parse(off.group(1)!),
          y: off == null ? 365760 : double.parse(off.group(2)!),
          w: ext == null ? 10515600 : double.parse(ext.group(1)!),
          h: ext == null ? 1200000 : double.parse(ext.group(2)!),
          fontSize: szM == null ? 0 : int.parse(szM.group(1)!) / 100.0,
          color: colM == null ? '' : colM.group(1)!.toUpperCase(),
          align: algnM == null ? 'l' : (algnM.group(1) == 'ctr' ? 'c' : 'r'),
        ));
      }

      // 图片框
      final picBlocks = RegExp(r'<p:pic>[\s\S]*?</p:pic>').allMatches(xml);
      for (final m in picBlocks) {
        final blk = m.group(0)!;
        final idM = RegExp(r'<p:cNvPr id="(\d+)"').firstMatch(blk);
        final spid = idM == null ? 90 + mediaCount : int.parse(idM.group(1)!);
        final ridM =
            RegExp(r'<a:blip r:embed="(rId\d+)"').firstMatch(blk);
        if (ridM == null) continue;
        final target = _relsTarget(relsXml, ridM.group(1)!);
        if (target == null) continue;
        final mediaPath = 'ppt/${target.replaceAll('../', '')}'; // ../media/x → ppt/media/x
        final f = archive.files.where((e) => e.name == mediaPath).firstOrNull;
        if (f == null) continue;
        final dot = mediaPath.lastIndexOf('.');
        final ext2 = dot < 0 ? 'png' : mediaPath.substring(dot + 1);
        final outPath = extractDir.isEmpty
            ? '${Directory.systemTemp.path}/cocoon-ppt-media-${DateTime.now().millisecondsSinceEpoch}-$mediaCount.$ext2'
            : '$extractDir/media$mediaCount.$ext2';
        final out = File(outPath);
        out.parent.createSync(recursive: true);
        out.writeAsBytesSync(f.content as List<int>);
        final off = RegExp(r'<a:off x="(-?\d+)" y="(-?\d+)"/>').firstMatch(blk);
        final ext3 = RegExp(r'<a:ext cx="(\d+)" cy="(\d+)"/>').firstMatch(blk);
        s.boxes.add(PptBox(
          id: 'box$spid',
          kind: 'image',
          imagePath: outPath,
          x: off == null ? 3000000 : double.parse(off.group(1)!),
          y: off == null ? 2600000 : double.parse(off.group(2)!),
          w: ext3 == null ? 6200000 : double.parse(ext3.group(1)!),
          h: ext3 == null ? 3600000 : double.parse(ext3.group(2)!),
        ));
        mediaCount++;
      }

      // 动画（p:timing 尽力还原）
      _parseTiming(xml, s);

      if (s.boxes.isNotEmpty) slides.add(s);
    }
    return PptxReadResult(
      deck: Deck(slides: slides, name: '导入'),
      mediaCount: mediaCount,
    );
  }

  static String utf8Xml(Archive archive, String name) {
    for (final f in archive.files) {
      if (f.name == name) {
        // 【必须 utf8.decode】fromCharCodes 会把 UTF-8 字节逐个当字符 → 中文全乱码
        //   （2027-01-01 截图实测：'ä¸­æ–‡' 这种就是它干的）。
        return utf8.decode(f.content as List<int>, allowMalformed: true);
      }
    }
    return '';
  }

  static int _bySlideNum(String a, String b) {
    final na = RegExp(r'slide(\d+)\.xml').firstMatch(a)!.group(1)!;
    final nb = RegExp(r'slide(\d+)\.xml').firstMatch(b)!.group(1)!;
    return int.parse(na).compareTo(int.parse(nb));
  }

  static String _relsOf(String slideName) =>
      slideName.replaceFirst('ppt/slides/', 'ppt/slides/_rels/') + '.rels';

  static String? _relsTarget(String relsXml, String rid) {
    final m = RegExp(
            '<Relationship[^>]*Id="$rid"[^>]*Target="([^"]+)"')
        .firstMatch(relsXml);
    return m?.group(1);
  }

  static String _xmlUnesc(String s) => s
      .replaceAll('\u0026lt;', '<')
      .replaceAll('\u0026gt;', '>')
      .replaceAll('\u0026quot;', '"')
      .replaceAll('\u0026apos;', "'")
      .replaceAll('\u0026amp;', '\u0026');

  // ---------- 标准动画计时树（尽力还原） ----------

  // presetID 映射：只列常见的，未知效果回落到 fade / pulse / fade_out
  static const _entrMap = {
    1: 'appear', 2: 'fly_in', 10: 'fade', 12: 'float_in', 16: 'split',
    22: 'wipe', 23: 'zoom_in', 9: 'fade',
  };
  static const _emphMap = {
    6: 'grow_shrink', 8: 'spin', 26: 'pulse', 35: 'pulse', 32: 'shake',
  };
  static const _exitMap = {
    1: 'shrink', 2: 'fly_out', 10: 'fade_out', 22: 'wipe_out',
  };

  static void _parseTiming(String xml, Slide s) {
    final timingM =
        RegExp(r'<p:timing>[\s\S]*?</p:timing>').firstMatch(xml);
    if (timingM == null) return;
    final t = timingM.group(0)!;
    // 每个动画 = 一段含 presetClass 的 cTn + 后随的 spTgt + cond delay
    final ctBlocks = RegExp(r'<p:cTn[^>]*presetClass="(?:entr|emph|exit)"[^>]*/?>')
        .allMatches(t);
    for (final cm in ctBlocks) {
      final tag = cm.group(0)!;
      final cls = RegExp(r'presetClass="(entr|emph|exit)"').firstMatch(tag)!.group(1)!;
      final pid =
          int.tryParse(RegExp(r'presetID="(\d+)"').firstMatch(tag)?.group(1) ?? '') ?? 0;
      final sub =
          int.tryParse(RegExp(r'presetSubtype="(-?\d+)"').firstMatch(tag)?.group(1) ?? '') ?? 0;
      final dur =
          int.tryParse(RegExp(r'dur="(\d+)"').firstMatch(tag)?.group(1) ?? '') ?? 500;
      // 往后找最近的 spTgt spid
      final after = t.substring(cm.end);
      final tgtM = RegExp(r'<p:spTgt spid="(\d+)"').firstMatch(after);
      if (tgtM == null) continue;
      final target = 'box${tgtM.group(1)}';
      final delayM = RegExp(r'<p:cond delay="(\d+)"').firstMatch(after);
      final delay = delayM == null ? 0 : int.parse(delayM.group(1)!);
      String effect;
      switch (cls) {
        case 'entr':
          effect = _entrMap[pid] ?? 'fade';
        case 'emph':
          effect = _emphMap[pid] ?? 'pulse';
        default:
          effect = _exitMap[pid] ?? 'fade_out';
      }
      var dir = 'd';
      if (effect == 'fly_in' || effect == 'fly_out' || effect == 'wipe') {
        // 子类型位掩码：1=fromTop 2=fromRight 4=fromBottom 8=fromLeft
        if (sub & 1 != 0) {
          dir = 'd';
        } else if (sub & 2 != 0) {
          dir = 'l';
        } else if (sub & 4 != 0) {
          dir = 'u';
        } else if (sub & 8 != 0) {
          dir = 'r';
        }
      }
      s.anims.add(AnimSpec(
        target: target,
        kind: cls == 'entr'
            ? 'entrance'
            : cls == 'emph'
                ? 'emphasis'
                : 'exit',
        effect: effect,
        trigger: delay > 0 ? 'after_prev' : 'with_click',
        delayMs: delay,
        durMs: dur,
        dir: dir,
      ));
    }
  }
}

extension _FirstOrNull<E> on Iterable<E> {
  E? get firstOrNull => isEmpty ? null : first;
}