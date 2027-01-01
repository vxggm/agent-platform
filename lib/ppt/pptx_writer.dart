// pptx 生成器（OOXML 组装，纯 Dart，六端通吃）。
//
// 【包结构】ECMA-376 PresentationML 最小完整集：
//   [Content_Types].xml ← 必须 zip 第一条；theme1.xml 缺了 PowerPoint 弹「修复」
// 【坐标】EMU：1in = 914400；16:9 = 12192000×6858000；字号 sz = 百分之一磅。
// 【编码】所有部件一律 utf8.encode（中文正文直写，严禁 .codeUnits）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'md_deck.dart';

List<int> _u(String s) => utf8.encode(s);

class PptxWriteResult {
  PptxWriteResult({required this.bytes, required this.mediaCount});
  final Uint8List bytes;
  final int mediaCount;
}

class PptxWriter {
  PptxWriter(this.deck, {
    this.slideSizeX = 12192000,
    this.slideSizeY = 6858000,
    this.resolveImage,
  });

  final Deck deck;
  final int slideSizeX;
  final int slideSizeY;
  final String Function(String path)? resolveImage;

  static const _nsA =
      'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"';
  static const _nsR =
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"';
  static const _nsP =
      'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"';

  String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '"');

  PptxWriteResult build() {
    final files = <String, List<int>>{};

    // ---- 收集媒体（按存储路径去重；需要时解析工作区相对路径）----
    final mediaIndex = <String, int>{};
    final mediaBytes = <Uint8List>[];
    final mediaExt = <String>[];
    for (final s in deck.slides) {
      for (final b in s.boxes) {
        final p = b.imagePath;
        if (p == null || p.isEmpty) continue;
        if (mediaIndex.containsKey(p)) continue;
        final f = File(resolveImage?.call(p) ?? p);
        if (!f.existsSync()) continue;
        final data = f.readAsBytesSync();
        mediaIndex[p] = mediaBytes.length;
        mediaBytes.add(data);
        final dot = p.lastIndexOf('.');
        mediaExt.add(dot < 0 ? 'png' : p.substring(dot + 1).toLowerCase());
      }
    }

    // ---- [Content_Types].xml（zip 首条）----
    final ct = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
          '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\n'
          '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\n'
          '<Default Extension="xml" ContentType="application/xml"/>\n');
    for (final e in mediaExt.toSet()) {
      ct.write('<Default Extension="$e" ContentType="${_ctForExt(e)}"/>\n');
    }
    ct.write('<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>\n'
        '<Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>\n'
        '<Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>\n'
        '<Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>\n');
    for (var i = 1; i <= deck.slides.length; i++) {
      ct.write('<Override PartName="/ppt/slides/slide$i.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>\n');
    }
    ct.write('</Types>');
    files['[Content_Types].xml'] = _u(ct.toString());

    files['_rels/.rels'] = _u('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\n'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>\n'
        '</Relationships>');

    final sldIdBuf = StringBuffer();
    for (var i = 1; i <= deck.slides.length; i++) {
      sldIdBuf.write('<p:sldId id="${255 + i}" r:id="rId$i"/>');
    }
    files['ppt/presentation.xml'] = _u('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<p:presentation $_nsP $_nsA $_nsR saveSubsetFonts="1">\n'
        '<p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>\n'
        '<p:sldIdLst>$sldIdBuf</p:sldIdLst>\n'
        '<p:sldSz cx="$slideSizeX" cy="$slideSizeY"/>\n'
        '<p:notesSz cx="6858000" cy="9144000"/>\n'
        '</p:presentation>');

    final presRels = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\n'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>\n'
          '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="theme/theme1.xml"/>\n');
    var rid = 3;
    for (var i = 1; i <= deck.slides.length; i++) {
      presRels.write('<Relationship Id="rId$rid" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide$i.xml"/>\n');
      rid++;
    }
    presRels.write('</Relationships>');
    files['ppt/_rels/presentation.xml.rels'] = _u(presRels.toString());

    files['ppt/slideMasters/slideMaster1.xml'] = _u('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<p:sldMaster $_nsP $_nsA $_nsR>\n'
        '<p:cSld><p:spTree>\n'
        '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>\n'
        '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>\n'
        '</p:spTree></p:cSld>\n'
        '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>\n'
        '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>\n'
        '</p:sldMaster>');
    files['ppt/slideMasters/_rels/slideMaster1.xml.rels'] = _u('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\n'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>\n'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>\n'
        '</Relationships>');

    files['ppt/slideLayouts/slideLayout1.xml'] = _u('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<p:sldLayout $_nsP $_nsA $_nsR type="blank" preserve="1">\n'
        '<p:cSld name="blank"><p:spTree>\n'
        '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>\n'
        '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>\n'
        '</p:spTree></p:cSld>\n'
        '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>\n'
        '</p:sldLayout>');
    files['ppt/slideLayouts/_rels/slideLayout1.xml.rels'] = _u('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\n'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/>\n'
        '</Relationships>');

    files['ppt/theme/theme1.xml'] = _u(_themeXml());

    for (var i = 0; i < deck.slides.length; i++) {
      final n = i + 1;
      files['ppt/slides/slide$n.xml'] = _u(_slideXml(deck.slides[i]));
      files['ppt/slides/_rels/slide$n.xml.rels'] =
          _u(_slideRels(deck.slides[i], mediaIndex, mediaExt));
    }
    for (var i = 0; i < mediaBytes.length; i++) {
      files['ppt/media/image${i + 1}.${mediaExt[i]}'] = mediaBytes[i];
    }

    final enc = ZipEncoder();
    final archive = Archive();
    final orderedKeys = <String>[
      '[Content_Types].xml',
      ...files.keys.where((k) => k != '[Content_Types].xml'),
    ];
    for (final k in orderedKeys) {
      archive.addFile(ArchiveFile(k, files[k]!.length, files[k]!));
    }
    return PptxWriteResult(
      bytes: Uint8List.fromList(enc.encode(archive)!),
      mediaCount: mediaBytes.length,
    );
  }

  String _ctForExt(String ext) {
    switch (ext) {
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'gif':
        return 'image/gif';
      case 'bmp':
        return 'image/bmp';
      default:
        return 'image/png';
    }
  }

  String _slideRels(Slide s, Map<String, int> mediaIndex, List<String> mediaExt) {
    final buf = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\n'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>\n');
    var rid = 2;
    for (final b in s.boxes) {
      final p = b.imagePath;
      if (p == null) continue;
      final mi = mediaIndex[p];
      if (mi == null) continue;
      buf.write('<Relationship Id="rId$rid" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/image${mi + 1}.${mediaExt[mi]}"/>\n');
      rid++;
    }
    buf.write('</Relationships>');
    return buf.toString();
  }

  String _slideXml(Slide s) {
    final buf = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
          '<p:sld $_nsP $_nsA $_nsR><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="${s.bg}"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree>\n'
          '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>\n'
          '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>\n');
    var shapeId = 2;
    var imgRid = 2;
    for (final b in s.boxes) {
      if (b.kind == 'image') {
        buf.write(_imageShape(b, shapeId, imgRid));
        imgRid++;
      } else {
        buf.write(_textBox(b, shapeId));
      }
      shapeId++;
    }
    buf.write('</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>');
    return buf.toString();
  }

  String _alignOf(String a) {
    switch (a) {
      case 'c':
        return 'ctr';
      case 'r':
        return 'r';
      default:
        return 'l';
    }
  }

  String _textBox(PptBox b, int shapeId) {
    final buf = StringBuffer()
      ..write('<p:sp><p:nvSpPr><p:cNvPr id="$shapeId" name="${_esc(b.id)}"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>\n'
          '<p:spPr><a:xfrm><a:off x="${b.x.round()}" y="${b.y.round()}"/><a:ext cx="${b.w.round()}" cy="${b.h.round()}"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>\n'
          '<p:txBody><a:bodyPr wrap="square"/><a:lstStyle/>');
    final color = b.color.isEmpty ? '1A1A1A' : b.color;
    final sz = (b.effectiveFontSize * 100).round();
    final algn = _alignOf(b.align);
    for (final line in b.text.split('\n')) {
      buf.write('<a:p><a:pPr algn="$algn"/><a:r><a:rPr lang="zh-CN" sz="$sz" dirty="0"><a:solidFill><a:srgbClr val="$color"/></a:solidFill><a:ea typeface="微软雅黑"/></a:rPr><a:t>${_esc(line)}</a:t></a:r></a:p>');
    }
    buf.write('</p:txBody></p:sp>');
    return buf.toString();
  }

  String _imageShape(PptBox b, int shapeId, int rid) {
    return '<p:pic><p:nvPicPr><p:cNvPr id="$shapeId" name="${_esc(b.id)}"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>\n'
        '<p:blipFill><a:blip r:embed="rId$rid"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>\n'
        '<p:spPr><a:xfrm><a:off x="${b.x.round()}" y="${b.y.round()}"/><a:ext cx="${b.w.round()}" cy="${b.h.round()}"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>';
  }

  String _themeXml() {
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Cocoon">\n'
        '<a:themeElements>\n'
        '<a:clrScheme name="Cocoon"><a:dk1><a:srgbClr val="1A1A1A"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1><a:dk2><a:srgbClr val="2B2D30"/></a:dk2><a:lt2><a:srgbClr val="F5F6F8"/></a:lt2><a:accent1><a:srgbClr val="0F4C81"/></a:accent1><a:accent2><a:srgbClr val="2E7D6F"/></a:accent2><a:accent3><a:srgbClr val="B0713A"/></a:accent3><a:accent4><a:srgbClr val="5B4B8A"/></a:accent4><a:accent5><a:srgbClr val="8A3B3B"/></a:accent5><a:accent6><a:srgbClr val="3A6B8A"/></a:accent6><a:hlink><a:srgbClr val="0563C1"/></a:hlink><a:folHlink><a:srgbClr val="954F72"/></a:folHlink></a:clrScheme>\n'
        '<a:fontScheme name="Cocoon"><a:majorFont><a:latin typeface="Calibri Light"/><a:ea typeface="微软雅黑"/><a:cs typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Calibri"/><a:ea typeface="微软雅黑"/><a:cs typeface=""/></a:minorFont></a:fontScheme>\n'
        '<a:fmtScheme name="Cocoon">\n'
        '<a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst>\n'
        '<a:lnStyleLst><a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst>\n'
        '<a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>\n'
        '<a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst>\n'
        '</a:fmtScheme>\n'
        '</a:themeElements>\n'
        '</a:theme>';
  }
}