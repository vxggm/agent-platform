// 浏览器自动化控制层 —— 照 Operit2 RuntimeBrowserAutomationController 1:1 移植。
//
// 【真源】
//   reference/Operit2-2.0.0-preview.49/apps/flutter/app/lib/core/host/browser/
//     RuntimeBrowserAutomationController.dart（724 行）
//   RuntimeBrowserOwnerHost.dart（_execute switch + _dialogOpeningTools）
//
// 【核心机制（照抄，不自创）】
//   · 所有动作靠 JS 注入：controller.runJavaScript / runJavaScriptReturningResult
//   · snapshot：注入 JS 收集 a,button,input,textarea,select,[role]，给每个元素 ref=el:N
//   · click/type/hover/selectOption/drag：靠 _resolverScript（ref `el:0` 或 CSS selector）解析元素
//   · evaluate：把 function 包成 (fn)(element) 执行
//   · runCode：异步函数体，结果存 window slot 轮询（WebView 不 await Promise）
//
// 【双端驱动】
//   · Android：BrowserDriver → workspace2/browser MethodChannel（系统 WebView 内核）
//   · 桌面：BrowserDriver → CDP over WebSocket（chrome-headless-shell）
library;

import 'dart:convert';

/// 浏览器驱动接口（平台实现）。
abstract class BrowserDriver {
  Future<String> navigate(String url);
  Future<void> navigateBack();
  Future<void> close();
  Future<void> closeAll();
  Future<String> tabs(String action, {String? url, int? index});
  Future<Object?> runJavaScript(String script, {bool returningResult = false});
  bool get available;
}

/// 照二代 snapshot() 的 JS（逐字）。
const String kSnapshotScript = r'''
JSON.stringify((function() {
  const selector = 'a,button,input,textarea,select,[role]';
  const result = [];
  function collect(doc, framePath, originX, originY) {
    Array.from(doc.querySelectorAll(selector)).slice(0, 200).forEach(function(el, index) {
      const rect = el.getBoundingClientRect();
      const label = el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.title || '';
      result.push({
        ref: framePath.concat([index]).join(':'),
        tag: el.tagName.toLowerCase(),
        role: el.getAttribute('role') || '',
        label: String(label).trim().slice(0, 160),
        text: (el.innerText || el.value || label || '').trim().slice(0, 160),
        x: Math.round(originX + rect.x),
        y: Math.round(originY + rect.y),
        width: Math.round(rect.width),
        height: Math.round(rect.height)
      });
    });
    Array.from(doc.querySelectorAll('iframe')).forEach(function(frame, frameIndex) {
      try {
        const rect = frame.getBoundingClientRect();
        if (frame.contentDocument) {
          collect(frame.contentDocument, framePath.concat(['f' + frameIndex]), originX + rect.x, originY + rect.y);
        }
      } catch (error) {}
    });
  }
  collect(document, ['el'], 0, 0);
  return result.slice(0, 300);
})())
''';

/// 照二代 _resolverScript(selectorOrRef)（逐字）。
String resolverScript(String selectorOrRef) {
  final encoded = jsonEncode(selectorOrRef);
  return '''
(function() {
  const target = $encoded;
  const selector = 'a,button,input,textarea,select,[role]';
  const refParts = target.split(':');
  if (refParts[0] === 'el') {
    let doc = document;
    for (let index = 1; index < refParts.length - 1; index++) {
      const frameMatch = /^f(\\d+)\$/.exec(refParts[index]);
      if (!frameMatch) return null;
      const frame = Array.from(doc.querySelectorAll('iframe'))[Number(frameMatch[1])];
      if (!frame || !frame.contentDocument) return null;
      doc = frame.contentDocument;
    }
    return Array.from(doc.querySelectorAll(selector))[Number(refParts[refParts.length - 1])] || null;
  }
  return document.querySelector(target);
})()
''';
}

/// 照二代 click(selector)。
String clickScript(String selector) =>
    '${resolverScript(selector)}?.click();';

/// 照二代 type(selector, text)。
String typeScript(String selector, String text) => '''
var el = ${resolverScript(selector)};
if (el) {
  el.focus();
  el.value = ${jsonEncode(text)};
  el.dispatchEvent(new Event('input', { bubbles: true }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
}
''';

/// 照二代 pressKey(key)。
String pressKeyScript(String key) => '''
document.activeElement && document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {
  key: ${jsonEncode(key)},
  bubbles: true
}));
''';

/// 照二代 selectOption(selector, values)。
String selectOptionScript(String selector, List<String> values) => '''
var el = ${resolverScript(selector)};
if (el) {
  const values = ${jsonEncode(values)};
  Array.from(el.options || []).forEach(function(option) {
    option.selected = values.indexOf(option.value) >= 0 || values.indexOf(option.text) >= 0;
  });
  el.dispatchEvent(new Event('input', { bubbles: true }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
}
''';

/// 照二代 hover(selector)。
String hoverScript(String selector) => '''
var el = ${resolverScript(selector)};
if (el) {
  const rect = el.getBoundingClientRect();
  el.dispatchEvent(new MouseEvent('mouseover', {
    bubbles: true,
    clientX: rect.left + rect.width / 2,
    clientY: rect.top + rect.height / 2
  }));
  el.dispatchEvent(new MouseEvent('mousemove', {
    bubbles: true,
    clientX: rect.left + rect.width / 2,
    clientY: rect.top + rect.height / 2
  }));
}
''';

/// 照二代 drag(startSelector, endSelector)。
String dragScript(String startSelector, String endSelector) => '''
var start = ${resolverScript(startSelector)};
var end = ${resolverScript(endSelector)};
if (start && end) {
  const startRect = start.getBoundingClientRect();
  const endRect = end.getBoundingClientRect();
  const startX = startRect.left + startRect.width / 2;
  const startY = startRect.top + startRect.height / 2;
  const endX = endRect.left + endRect.width / 2;
  const endY = endRect.top + endRect.height / 2;
  start.dispatchEvent(new MouseEvent('mousedown', {
    bubbles: true,
    clientX: startX,
    clientY: startY
  }));
  document.dispatchEvent(new MouseEvent('mousemove', {
    bubbles: true,
    clientX: endX,
    clientY: endY
  }));
  end.dispatchEvent(new MouseEvent('mouseup', {
    bubbles: true,
    clientX: endX,
    clientY: endY
  }));
  end.dispatchEvent(new DragEvent('drop', { bubbles: true }));
}
''';

/// 照二代 evaluateFunction(function, selector)。
String evaluateScript(String function, {String? selector}) {
  final target = selector?.trim();
  if (target == null || target.isEmpty) return '($function)()';
  return '($function)(${resolverScript(target)})';
}

/// 照二代 waitForText 的 JS（owner 轮询用）。
String waitForTextScript(String text, bool present) => '''
(function() {
  const found = !!document.body && document.body.innerText.includes(${jsonEncode(text)});
  return found === $present;
})()
''';

/// 把任意结果转成字符串（照二代 _stringify）。
String stringify(Object? value) {
  if (value is String) return value;
  return jsonEncode(value);
}

/// 工具层执行器：解析参数 → 调 driver → 返回给模型。
class BrowserAutomation {
  BrowserAutomation(this.driver);
  final BrowserDriver driver;

  Future<String> execute(String tool, Map<String, dynamic> args) async {
    if (!driver.available) {
      return '错误：浏览器内核未就绪。安卓用系统 WebView；桌面请在「下载环境」安装 Chrome Headless Shell。';
    }
    String req(String name) {
      final v = (args[name] ?? args[name.replaceFirst('browser_', '')] ?? '').toString().trim();
      if (v.isEmpty) throw StateError('Missing parameter: $name');
      return v;
    }
    String? opt(String name) {
      final v = (args[name] ?? '').toString().trim();
      return v.isEmpty ? null : v;
    }
    String target(Map<String, dynamic> a) {
      final ref = opt('ref');
      if (ref != null) return ref;
      final sel = opt('selector');
      if (sel != null) return sel;
      throw StateError('ref or selector is required');
    }

    switch (tool) {
      case 'browser_navigate':
        return driver.navigate(req('url'));
      case 'browser_navigate_back':
        await driver.navigateBack();
        return 'OK';
      case 'browser_close':
        await driver.close();
        return 'OK';
      case 'browser_close_all':
        await driver.closeAll();
        return 'OK';
      case 'browser_tabs':
        return driver.tabs(req('action'), url: opt('url'),
            index: args['index'] is int ? args['index'] as int : null);
      case 'browser_snapshot':
        return stringify(await driver.runJavaScript(kSnapshotScript,
            returningResult: true));
      case 'browser_click':
        await driver.runJavaScript(clickScript(target(args)));
        return 'OK';
      case 'browser_type':
        await driver.runJavaScript(typeScript(target(args), req('text')));
        if (args['submit'] == true) {
          await driver.runJavaScript(pressKeyScript('Enter'));
        }
        return 'OK';
      case 'browser_hover':
        await driver.runJavaScript(hoverScript(target(args)));
        return 'OK';
      case 'browser_drag':
        await driver.runJavaScript(dragScript(req('startRef'), req('endRef')));
        return 'OK';
      case 'browser_press_key':
        await driver.runJavaScript(pressKeyScript(req('key')));
        return 'OK';
      case 'browser_select_option':
        final values = args['values'] is List
            ? (args['values'] as List).map((e) => '$e').toList()
            : (jsonDecode(req('values')) as List).map((e) => '$e').toList();
        await driver.runJavaScript(selectOptionScript(target(args), values));
        return 'OK';
      case 'browser_evaluate':
        return stringify(await driver.runJavaScript(
            evaluateScript(req('function'), selector: opt('ref')),
            returningResult: true));
      case 'browser_wait_for':
        final timeText = opt('time');
        if (timeText != null) {
          await Future<void>.delayed(
              Duration(milliseconds: (double.parse(timeText) * 1000).round()));
          return 'OK';
        }
        final text = opt('text');
        if (text != null) {
          // owner 轮询（照二代 _waitForText，10 秒超时）
          final deadline = DateTime.now().add(const Duration(seconds: 10));
          while (DateTime.now().isBefore(deadline)) {
            final r = await driver.runJavaScript(waitForTextScript(text, true),
                returningResult: true);
            if (r == true || r == 'true') return 'OK';
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          return '（等待超时：未找到文本 $text）';
        }
        final gone = opt('textGone');
        if (gone != null) {
          final deadline = DateTime.now().add(const Duration(seconds: 10));
          while (DateTime.now().isBefore(deadline)) {
            final r = await driver.runJavaScript(waitForTextScript(gone, false),
                returningResult: true);
            if (r == true || r == 'true') return 'OK';
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          return '（等待超时：文本 $gone 仍存在）';
        }
        throw StateError('time, text, or textGone is required');
      case 'browser_console_messages':
      case 'browser_network_requests':
        return '[]'; // 由 driver 后续补，先返回空数组契约
      case 'browser_take_screenshot':
        return '错误：截图由平台层 captureScreenshot 实现，当前 driver 未返回';
      default:
        throw StateError('Unknown browser automation tool: $tool');
    }
  }
}