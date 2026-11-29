// SSE 传输层。把 HTTP 字节流切成 SseEvent。
//
// 【为什么不能用 http 包的 client.send 直接读】
//   SSE 是长连接，逐行到达。用 `response.stream.transform(utf8.decoder)` 
//   再按行切，会碰到三个坑：
//     1. 一个 UTF-8 字符可能被切在两个 chunk 之间 → 必须保留残字节
//     2. 一行可能被切成两个 chunk → 必须保留残行
//     3. \r\n / \r / \n 三种行尾都要认（okhttp 的 Options 就是这么干的）
//
// 【事件边界】
//   SSE 规范：空行 = 一个事件结束。
//   一个事件里可以有多行 data，要按 \n 拼接（不是覆盖）。
//
// 【只认 data 字段】
//   我们不用 id / retry 的语义（重连由上层决定），但 event 字段
//   Claude / Google 需要它来区分事件类型，所以保留。
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'models.dart';
import 'stream_decoder.dart';

/// 流式 SSE 解析器。喂字节，吐 SseEvent。
class SseParser {
  SseParser({required this.onEvent, this.onComment});

  /// 每解析出一个完整事件就回调。
  final void Function(SseEvent event) onEvent;

  /// 注释行（以 : 开头），可用来做心跳。
  final void Function(String comment)? onComment;

  // 残行缓冲（跨 chunk）
  final StringBuffer _lineBuf = StringBuffer();

  // 当前事件累积
  String? _curEvent;
  String? _curId;
  final StringBuffer _curData = StringBuffer();
  bool _hasData = false;

  // 跨 chunk 的 UTF-8 残字节
  final List<int> _pendingBytes = <int>[];

  /// 喂入一批原始字节。
  void feed(Uint8List bytes) {
    final text = _decodeUtf8(bytes);
    if (text.isEmpty) return;

    for (final ch in text.split('')) {
      if (ch == '\n') {
        _handleLine(_lineBuf.toString());
        _lineBuf.clear();
      } else if (ch == '\r') {
        // \r 单独出现也是行尾；后面的 \n 会被当成空行，
        // 这里用标记吞掉紧邻的 \n
        _handleLine(_lineBuf.toString());
        _lineBuf.clear();
        _swallowLf = true;
      } else {
        if (_swallowLf) {
          _swallowLf = false;
          if (ch == '\n') continue;
        }
        _lineBuf.write(ch);
      }
    }
  }

  bool _swallowLf = false;

  /// 流结束：把残留行和未闭合事件都吐出来。
  void close() {
    if (_lineBuf.isNotEmpty) {
      _handleLine(_lineBuf.toString());
      _lineBuf.clear();
    }
    _dispatch();
  }

  void _handleLine(String line) {
    if (_swallowLf) {
      _swallowLf = false;
      if (line.isEmpty) return;
    }

    // 空行 = 事件结束
    if (line.isEmpty) {
      _dispatch();
      return;
    }

    // 注释行
    if (line.startsWith(':')) {
      onComment?.call(line.substring(1).trim());
      return;
    }

    // 字段解析
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    // 规范：冒号后若有一个空格要去掉
    if (value.startsWith(' ')) value = value.substring(1);

    switch (field) {
      case 'data':
        // 多行 data 用 \n 拼接
        if (_hasData) _curData.write('\n');
        _curData.write(value);
        _hasData = true;
        break;
      case 'event':
        _curEvent = value;
        break;
      case 'id':
        _curId = value;
        break;
      case 'retry':
        // 我们不自动重连，忽略
        break;
      default:
        // 未知字段忽略
        break;
    }
  }

  void _dispatch() {
    if (!_hasData) {
      // 只有 event 没有 data 的事件丢弃（规范允许）
      _curEvent = null;
      _curId = null;
      return;
    }
    final event = SseEvent(
      id: _curId,
      event: _curEvent,
      data: _curData.toString(),
    );
    _curData.clear();
    _curEvent = null;
    _curId = null;
    _hasData = false;
    onEvent(event);
  }

  /// 跨 chunk 安全的 UTF-8 解码。
  String _decodeUtf8(Uint8List bytes) {
    _pendingBytes.addAll(bytes);
    if (_pendingBytes.isEmpty) return '';

    // 找到最后一个完整字符的边界
    var cut = _pendingBytes.length;
    var back = 0;
    while (back < 4 && back < _pendingBytes.length) {
      final b = _pendingBytes[_pendingBytes.length - 1 - back];
      if ((b & 0xC0) == 0x80) {
        back++;
        continue;
      }
      int need;
      if ((b & 0x80) == 0) {
        need = 1;
      } else if ((b & 0xE0) == 0xE0) {
        need = 3;
      } else if ((b & 0xF0) == 0xF0) {
        need = 4;
      } else if ((b & 0xC0) == 0xC0) {
        need = 2;
      } else {
        need = 1;
      }
      final have = back + 1;
      if (have < need) cut = _pendingBytes.length - have;
      break;
    }

    if (cut <= 0) return '';
    final complete = _pendingBytes.sublist(0, cut);
    final rest = _pendingBytes.sublist(cut);
    _pendingBytes
      ..clear()
      ..addAll(rest);

    try {
      return utf8.decode(complete, allowMalformed: true);
    } catch (_) {
      return String.fromCharCodes(complete);
    }
  }
}

/// 把 SSE 流 + 解码器组装成一条可消费的流。
///
/// 用法：
///   final stream = runSseStream(
///     responseStream: res.stream,
///     decoderFactory: () => ChatCompletionsStreamDecoder(),
///   );
///   await for (final chunk in stream) { ... }
Stream<StreamChunk> runSseStream({
  required Stream<List<int>> responseStream,
  required StreamChunkDecoder Function() decoderFactory,
}) async* {
  final decoder = decoderFactory();
  final controller = StreamController<StreamChunk>();

  final parser = SseParser(
    onEvent: (event) {
      try {
        final result = decoder.accept(event);
        for (final c in result.chunks) {
          if (!controller.isClosed) controller.add(c);
        }
        if (result.completed) {
          // provider 说结束了，通知上层可以断连
          if (!controller.isClosed) {
            controller.close();
          }
        }
      } catch (e, st) {
        if (!controller.isClosed) {
          controller.addError(e, st);
          controller.close();
        }
      }
    },
  );

  final sub = responseStream.listen(
    (data) => parser.feed(
      data is Uint8List ? data : Uint8List.fromList(data),
    ),
    onError: (Object e, StackTrace st) {
      if (!controller.isClosed) {
        controller.addError(e, st);
        controller.close();
      }
    },
    onDone: () {
      parser.close();
      // 收尾：decoder 可能还有未发的 Finish
      for (final c in decoder.onClosed()) {
        if (!controller.isClosed) controller.add(c);
      }
      if (!controller.isClosed) controller.close();
    },
    cancelOnError: true,
  );

  try {
    await for (final chunk in controller.stream) {
      yield chunk;
    }
  } finally {
    await sub.cancel();
  }
}