// 图片缓存 —— 解决「流式每刷新一次图片就重绘一次」。
//
// 【根因（2026-12-04 主人实测）】
//   live_chat_page.dart 里原本这样渲染：
//     MemoryImage(_decodeBase64(img.url))     ← 每次 build 都新建！
//   问题有三层：
//     1) 每次 build 都 base64Decode 一次（大图 = 几 MB 解码）
//     2) new MemoryImage(bytes) 的 == 判断基于 bytes 实例身份，
//        新 Uint8List ≠ 旧 Uint8List → Flutter 认为图片换了 → 重新解码
//     3) 流式输出每个 token 都触发 build → 图片每秒重绘几十次，
//        观感就是「刷新一下就闪一下」
//
// 【解法】按 dataUrl 内容做 key 缓存：
//   · 同一张图的 Uint8List 只解一次，MemoryImage 只建一次
//   · 实例身份稳定 → Flutter 直接复用已解码的图像缓存
//   · 用 LRU 上限 24 张，避免长会话把内存吃穿
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

class ChatImageCache {
  ChatImageCache._();

  static const int _maxEntries = 24;

  /// dataUrl → MemoryImage 实例（identity 稳定，Flutter 不会重复解码）
  static final LinkedHashMap<String, MemoryImage> _providers =
      LinkedHashMap<String, MemoryImage>();

  /// dataUrl → 原始字节（给需要 bytes 的地方复用，避免二次解码）
  static final LinkedHashMap<String, Uint8List> _bytes =
      LinkedHashMap<String, Uint8List>();

  /// 取一个稳定的 ImageProvider。
  ///
  /// 【关键】同一个 dataUrl 永远返回**同一个实例**，
  ///   这样 widget 重建时 Flutter 的 imageCache 能直接命中。
  static ImageProvider provider(String dataUrl) {
    final hit = _providers[dataUrl];
    if (hit != null) {
      // LRU：命中就移到末尾
      _providers.remove(dataUrl);
      _providers[dataUrl] = hit;
      return hit;
    }
    final bytes = bytesOf(dataUrl);
    final img = MemoryImage(bytes);
    _providers[dataUrl] = img;
    _evictIfNeeded();
    return img;
  }

  /// 取原始字节（也做缓存，避免重复 base64Decode）。
  static Uint8List bytesOf(String dataUrl) {
    final hit = _bytes[dataUrl];
    if (hit != null) {
      _bytes.remove(dataUrl);
      _bytes[dataUrl] = hit;
      return hit;
    }
    final bytes = _decode(dataUrl);
    _bytes[dataUrl] = bytes;
    _evictIfNeeded();
    return bytes;
  }

  static Uint8List _decode(String dataUrl) {
    // data:image/png;base64,xxxx → 从 ';base64,' 之后开始解
    var s = dataUrl;
    final idx = s.indexOf(';base64,');
    if (idx >= 0) s = s.substring(idx + 8);
    try {
      return const Base64Codec().decode(s);
    } catch (_) {
      return Uint8List(0);
    }
  }

  static void _evictIfNeeded() {
    while (_providers.length > _maxEntries) {
      final oldest = _providers.keys.first;
      _providers.remove(oldest);
    }
    while (_bytes.length > _maxEntries) {
      final oldest = _bytes.keys.first;
      _bytes.remove(oldest);
    }
  }

  /// 清空（切会话/退出时可选调用）。
  static void clear() {
    _providers.clear();
    _bytes.clear();
  }
}