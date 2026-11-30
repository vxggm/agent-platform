// 代码语法高亮。自创实现，不引第三方高亮库。
//
// 【为什么不引 highlight/flutter_highlight】
//   1. 那些库要么带完整语言定义（体积 2~3MB），要么只支持 5 种语言；
//   2. 它们的配色是写死的亮色系，套不进我们的 AColors 色板；
//   3. 我们只需要「扫一遍出 token」，规则两百行就能覆盖主人常用的
//      dart/kotlin/python/js/ts/json/bash/yaml/sql/go/rust/java/c/cpp/html/xml。
//
// 【算法】
//   单遍扫描，优先级固定：
//     多行注释 > 单行注释 > 字符串(含三引号/raw/模板) > 数字 > 标识符 > 符号
//   标识符命中关键字表就上关键字色，命中字面量表(true/false/null)上字面量色，
//   后面紧跟 '(' 且名字在函数表里就上函数色。
//
// 【为什么返回 List<TextSpan> 而不是 RichText】
//   调用方（MdCodeBlock）要自己控制行号、行背景、横向滚动，
//   所以这里只负责「一行文本 → 若干着色 span」，布局交给外面。
import 'package:flutter/material.dart';

import '../../theme/theme_store.dart';

/// 高亮 token 的语义类别。
enum TokKind {
  plain,
  keyword,
  string,
  number,
  comment,
  func,
  type,
  operator,
  punct,
  literal,
  annotation,
  variable,
}

/// 一套配色。全部从 AColors 派生，自动跟随明暗主题。
class CodePalette {
  const CodePalette({
    required this.plain,
    required this.keyword,
    required this.string,
    required this.number,
    required this.comment,
    required this.func,
    required this.type,
    required this.operator,
    required this.punct,
    required this.literal,
    required this.annotation,
    required this.variable,
  });

  final Color plain;
  final Color keyword;
  final Color string;
  final Color number;
  final Color comment;
  final Color func;
  final Color type;
  final Color operator;
  final Color punct;
  final Color literal;
  final Color annotation;
  final Color variable;

  /// 从当前色板生成配色。
  ///
  /// 【配色思路】
  ///   关键字 / 类型 → 用主色系的深浅两档，视觉上「同一家族」；
  ///   字符串 → 绿色系（成功色）；
  ///   数字 → 橙色系（警戒色，但降低饱和）；
  ///   注释 → 弱化到 45% 的 muted；
  ///   函数 → 主色偏亮一档，和关键字区分开但同源。
  static CodePalette of() {
    final a = AColors.accent;
    final hsv = HSVColor.fromColor(a);
    // 主色的「亮一档」用于函数名
    final bright = hsv.withValue((hsv.value + 0.12).clamp(0.0, 1.0)).toColor();
    // 主色的「暗一档」用于类型名
    final deep = hsv.withValue((hsv.value - 0.15).clamp(0.0, 1.0)).toColor();

    return CodePalette(
      plain: AColors.ink,
      keyword: a,
      string: AColors.success,
      number: AColors.warning,
      comment: AColors.muted.withValues(alpha: 0.45),
      func: bright,
      type: deep,
      operator: AColors.muted,
      punct: AColors.muted,
      literal: AColors.danger,
      annotation: AColors.warning,
      variable: AColors.ink,
    );
  }

  Color colorOf(TokKind k) {
    switch (k) {
      case TokKind.keyword:
        return keyword;
      case TokKind.string:
        return string;
      case TokKind.number:
        return number;
      case TokKind.comment:
        return comment;
      case TokKind.func:
        return func;
      case TokKind.type:
        return type;
      case TokKind.operator:
        return operator;
      case TokKind.punct:
        return punct;
      case TokKind.literal:
        return literal;
      case TokKind.annotation:
        return annotation;
      case TokKind.variable:
        return variable;
      case TokKind.plain:
        return plain;
    }
  }
}

/// 一个已分类的片段。
class CodeToken {
  const CodeToken(this.text, this.kind);
  final String text;
  final TokKind kind;
}

/// 语言定义：关键字、类型、字面量、注释符号、字符串定界符。
class CodeLang {
  const CodeLang({
    required this.keywords,
    this.types = const {},
    this.literals = const {'true', 'false', 'null', 'nil', 'None', 'True', 'False'},
    this.lineComment = const ['//'],
    this.blockComment = const ['/*', '*/'],
    this.strings = const ['"', "'"],
    this.tripleStrings = const [],
    this.rawPrefixes = const [],
  });

  final Set<String> keywords;
  final Set<String> types;
  final Set<String> literals;
  final List<String> lineComment;

  /// [开, 闭]
  final List<String> blockComment;
  final List<String> strings;

  /// 三引号定界符（python 的 """、dart 的 '''）
  final List<String> tripleStrings;

  /// 允许出现在字符串前的原始前缀（dart 的 r、python 的 r/b/f）
  final List<String> rawPrefixes;
}

/// 语言注册表。名字忽略大小写，别名一起登记。
class CodeLangs {
  CodeLangs._();

  static const _dart = CodeLang(
    keywords: {
      'abstract', 'as', 'assert', 'async', 'await', 'break', 'case', 'catch',
      'class', 'const', 'continue', 'covariant', 'default', 'deferred', 'do',
      'dynamic', 'else', 'enum', 'export', 'extends', 'extension', 'external',
      'factory', 'final', 'finally', 'for', 'get', 'hide', 'if', 'implements',
      'import', 'in', 'interface', 'is', 'late', 'library', 'mixin', 'new',
      'on', 'operator', 'part', 'required', 'rethrow', 'return', 'sealed',
      'set', 'show', 'static', 'super', 'switch', 'sync', 'this', 'throw',
      'try', 'typedef', 'var', 'void', 'when', 'while', 'with', 'yield',
    },
    types: {
      'int', 'double', 'num', 'bool', 'String', 'List', 'Set', 'Map',
      'Future', 'Stream', 'Widget', 'BuildContext', 'Object', 'Type',
      'Iterable', 'Function', 'Duration', 'DateTime',
    },
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"', "'"],
    tripleStrings: ['"""', "'''"],
    rawPrefixes: ['r'],
  );

  static const _kotlin = CodeLang(
    keywords: {
      'as', 'break', 'class', 'continue', 'do', 'else', 'false', 'for', 'fun',
      'if', 'in', 'interface', 'is', 'null', 'object', 'package', 'return',
      'super', 'this', 'throw', 'true', 'try', 'typealias', 'typeof', 'val',
      'var', 'when', 'while', 'by', 'catch', 'constructor', 'data', 'delegate',
      'dynamic', 'field', 'file', 'finally', 'get', 'import', 'init', 'param',
      'property', 'receiver', 'set', 'setparam', 'where', 'actual', 'abstract',
      'annotation', 'companion', 'const', 'crossinline', 'expect', 'external',
      'final', 'infix', 'inline', 'inner', 'internal', 'lateinit', 'noinline',
      'open', 'operator', 'out', 'override', 'private', 'protected', 'public',
      'reified', 'sealed', 'suspend', 'tailrec', 'vararg', 'enum',
    },
    types: {
      'Int', 'Long', 'Double', 'Float', 'Boolean', 'String', 'Char', 'Byte',
      'Short', 'Unit', 'Any', 'Nothing', 'List', 'Map', 'Set', 'Array',
      'Sequence', 'Flow', 'CoroutineScope', 'State', 'MutableState',
    },
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"', "'"],
    tripleStrings: ['"""'],
  );

  static const _python = CodeLang(
    keywords: {
      'and', 'as', 'assert', 'async', 'await', 'break', 'class', 'continue',
      'def', 'del', 'elif', 'else', 'except', 'finally', 'for', 'from',
      'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal', 'not', 'or',
      'pass', 'raise', 'return', 'try', 'while', 'with', 'yield', 'match',
      'case',
    },
    types: {
      'int', 'float', 'str', 'bool', 'list', 'dict', 'set', 'tuple', 'bytes',
      'bytearray', 'complex', 'object', 'type', 'Exception', 'BaseException',
    },
    literals: {'True', 'False', 'None', 'NotImplemented', 'Ellipsis'},
    lineComment: ['#'],
    blockComment: [],
    strings: ['"', "'"],
    tripleStrings: ['"""', "'''"],
    rawPrefixes: ['r', 'b', 'f', 'u', 'rb', 'br', 'fr', 'rf'],
  );

  static const _js = CodeLang(
    keywords: {
      'async', 'await', 'break', 'case', 'catch', 'class', 'const', 'continue',
      'debugger', 'default', 'delete', 'do', 'else', 'export', 'extends',
      'finally', 'for', 'function', 'if', 'import', 'in', 'instanceof', 'let',
      'new', 'of', 'return', 'static', 'super', 'switch', 'this', 'throw',
      'try', 'typeof', 'var', 'void', 'while', 'with', 'yield', 'get', 'set',
      'implements', 'interface', 'package', 'private', 'protected', 'public',
    },
    types: {
      'Array', 'Object', 'String', 'Number', 'Boolean', 'Promise', 'Map', 'Set',
      'Date', 'RegExp', 'Error', 'JSON', 'Math', 'Symbol', 'BigInt',
    },
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"', "'", '`'],
  );

  static const _ts = CodeLang(
    keywords: {
      'abstract', 'as', 'async', 'await', 'break', 'case', 'catch', 'class',
      'const', 'continue', 'declare', 'default', 'delete', 'do', 'else',
      'enum', 'export', 'extends', 'finally', 'for', 'from', 'function', 'get',
      'if', 'implements', 'import', 'in', 'instanceof', 'interface', 'is',
      'keyof', 'let', 'namespace', 'new', 'of', 'private', 'protected',
      'public', 'readonly', 'return', 'set', 'static', 'super', 'switch',
      'this', 'throw', 'try', 'type', 'typeof', 'var', 'void', 'while',
      'yield',
    },
    types: {
      'string', 'number', 'boolean', 'any', 'unknown', 'never', 'void',
      'object', 'Array', 'Promise', 'Record', 'Partial', 'Readonly',
    },
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"', "'", '`'],
  );

  static const _json = CodeLang(
    keywords: {},
    types: {},
    literals: {'true', 'false', 'null'},
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"'],
  );

  static const _bash = CodeLang(
    keywords: {
      'if', 'then', 'else', 'elif', 'fi', 'for', 'while', 'until', 'do',
      'done', 'case', 'esac', 'function', 'in', 'select', 'time', 'coproc',
      'return', 'exit', 'break', 'continue', 'local', 'declare', 'export',
      'readonly', 'unset', 'shift', 'source', 'alias', 'unalias', 'set',
      'eval', 'exec', 'trap', 'wait', 'read',
    },
    types: {},
    lineComment: ['#'],
    blockComment: [],
    strings: ['"', "'", '`'],
  );

  static const _yaml = CodeLang(
    keywords: {
      'true', 'false', 'null', 'yes', 'no', 'on', 'off',
    },
    types: {},
    literals: {'true', 'false', 'null', 'yes', 'no', 'on', 'off', '~'},
    lineComment: ['#'],
    blockComment: [],
    strings: ['"', "'"],
  );

  static const _sql = CodeLang(
    keywords: {
      'select', 'from', 'where', 'insert', 'into', 'values', 'update', 'set',
      'delete', 'create', 'table', 'drop', 'alter', 'add', 'column', 'index',
      'join', 'inner', 'left', 'right', 'outer', 'on', 'group', 'by', 'order',
      'having', 'limit', 'offset', 'as', 'and', 'or', 'not', 'null', 'is',
      'in', 'between', 'like', 'distinct', 'union', 'all', 'case', 'when',
      'then', 'else', 'end', 'primary', 'key', 'foreign', 'references',
      'default', 'unique', 'constraint', 'view', 'database', 'if', 'exists',
      'count', 'sum', 'avg', 'min', 'max', 'asc', 'desc',
    },
    types: {
      'int', 'integer', 'varchar', 'text', 'char', 'date', 'datetime',
      'timestamp', 'boolean', 'decimal', 'numeric', 'float', 'double', 'blob',
      'bigint', 'smallint', 'serial',
    },
    lineComment: ['--', '#'],
    blockComment: ['/*', '*/'],
    strings: ["'", '"'],
  );

  static const _go = CodeLang(
    keywords: {
      'break', 'case', 'chan', 'const', 'continue', 'default', 'defer', 'else',
      'fallthrough', 'for', 'func', 'go', 'goto', 'if', 'import', 'interface',
      'map', 'package', 'range', 'return', 'select', 'struct', 'switch',
      'type', 'var',
    },
    types: {
      'bool', 'byte', 'complex64', 'complex128', 'error', 'float32', 'float64',
      'int', 'int8', 'int16', 'int32', 'int64', 'rune', 'string', 'uint',
      'uint8', 'uint16', 'uint32', 'uint64', 'uintptr', 'any',
    },
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"', '`'],
  );

  static const _rust = CodeLang(
    keywords: {
      'as', 'async', 'await', 'break', 'const', 'continue', 'crate', 'dyn',
      'else', 'enum', 'extern', 'fn', 'for', 'if', 'impl', 'in', 'let', 'loop',
      'match', 'mod', 'move', 'mut', 'pub', 'ref', 'return', 'self', 'static',
      'struct', 'super', 'trait', 'type', 'unsafe', 'use', 'where', 'while',
      'union', 'macro',
    },
    types: {
      'i8', 'i16', 'i32', 'i64', 'i128', 'isize', 'u8', 'u16', 'u32', 'u64',
      'u128', 'usize', 'f32', 'f64', 'bool', 'char', 'str', 'String', 'Vec',
      'Option', 'Result', 'Box', 'Rc', 'Arc', 'HashMap', 'HashSet',
    },
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"'],
    rawPrefixes: ['b', 'r'],
  );

  static const _java = CodeLang(
    keywords: {
      'abstract', 'assert', 'break', 'case', 'catch', 'class', 'const',
      'continue', 'default', 'do', 'else', 'enum', 'extends', 'final',
      'finally', 'for', 'goto', 'if', 'implements', 'import', 'instanceof',
      'interface', 'native', 'new', 'package', 'private', 'protected', 'public',
      'return', 'static', 'strictfp', 'super', 'switch', 'synchronized',
      'this', 'throw', 'throws', 'transient', 'try', 'volatile', 'while',
      'record', 'sealed', 'var',
    },
    types: {
      'boolean', 'byte', 'char', 'double', 'float', 'int', 'long', 'short',
      'void', 'String', 'Object', 'List', 'Map', 'Set', 'Integer', 'Double',
      'Boolean', 'Long',
    },
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"', "'"],
    tripleStrings: ['"""'],
  );

  static const _c = CodeLang(
    keywords: {
      'auto', 'break', 'case', 'const', 'continue', 'default', 'do', 'else',
      'enum', 'extern', 'for', 'goto', 'if', 'inline', 'register', 'restrict',
      'return', 'signed', 'sizeof', 'static', 'struct', 'switch', 'typedef',
      'union', 'unsigned', 'volatile', 'while', 'class', 'namespace', 'new',
      'delete', 'public', 'private', 'protected', 'virtual', 'template',
      'typename', 'using', 'throw', 'try', 'catch', 'nullptr', 'constexpr',
    },
    types: {
      'void', 'char', 'short', 'int', 'long', 'float', 'double', 'bool',
      'size_t', 'uint8_t', 'uint16_t', 'uint32_t', 'uint64_t', 'int8_t',
      'int16_t', 'int32_t', 'int64_t', 'string', 'vector', 'map',
    },
    lineComment: ['//'],
    blockComment: ['/*', '*/'],
    strings: ['"', "'"],
  );

  static const _markup = CodeLang(
    keywords: {},
    types: {},
    literals: {},
    lineComment: [],
    blockComment: ['<!--', '-->'],
    strings: ['"', "'"],
  );

  static final Map<String, CodeLang> _byName = {
    'dart': _dart,
    'kotlin': _kotlin, 'kt': _kotlin, 'kts': _kotlin,
    'python': _python, 'py': _python, 'py3': _python,
    'javascript': _js, 'js': _js, 'jsx': _js, 'mjs': _js, 'cjs': _js,
    'typescript': _ts, 'ts': _ts, 'tsx': _ts,
    'json': _json, 'jsonc': _json, 'json5': _json,
    'bash': _bash, 'sh': _bash, 'shell': _bash, 'zsh': _bash, 'console': _bash,
    'yaml': _yaml, 'yml': _yaml,
    'sql': _sql, 'mysql': _sql, 'postgresql': _sql, 'psql': _sql,
    'go': _go, 'golang': _go,
    'rust': _rust, 'rs': _rust,
    'java': _java,
    'c': _c, 'h': _c, 'cpp': _c, 'c++': _c, 'cc': _c, 'hpp': _c, 'cxx': _c,
    'html': _markup, 'xml': _markup, 'svg': _markup, 'vue': _markup,
  };

  /// 按语言名查定义；查不到返回 null（调用方走纯文本）。
  static CodeLang? forName(String? lang) {
    if (lang == null) return null;
    return _byName[lang.trim().toLowerCase()];
  }

  /// 支持的语言数（用于 UI 提示）。
  static int get supportedCount => _byName.length;
}

/// 高亮器。
class CodeHighlighter {
  CodeHighlighter._();

  /// 把源码切成「行 → token 列表」。
  ///
  /// 【为什么要按行返回】
  ///   代码块需要行号 + 每行独立背景 + 横向滚动。
  ///   如果整个文件一把 tokenize，跨行注释/字符串会被切断，
  ///   所以这里用「跨行状态」把多行注释、三引号字符串连续标记出来。
  static List<List<CodeToken>> highlight(String code, String? lang) {
    final def = CodeLangs.forName(lang);
    // 没匹配到语言：整块当纯文本，一行一个 token
    if (def == null) {
      return code.split('\n').map((l) => [CodeToken(l, TokKind.plain)]).toList();
    }

    final src = code.replaceAll('\r\n', '\n');
    final out = <List<CodeToken>>[];
    final line = <CodeToken>[];
    final buf = StringBuffer();
    var bufKind = TokKind.plain;

    // 跨行状态
    String? openBlockComment; // 正在多行注释里，值为闭合符
    String? openTriple; // 正在三引号字符串里

    void flush() {
      if (buf.isEmpty) return;
      line.add(CodeToken(buf.toString(), bufKind));
      buf.clear();
      bufKind = TokKind.plain;
    }

    void push(String t, TokKind k) {
      if (t.isEmpty) return;
      if (bufKind != k) {
        flush();
        bufKind = k;
      }
      buf.write(t);
    }

    void endLine() {
      flush();
      out.add(List<CodeToken>.from(line));
      line.clear();
    }

    var i = 0;
    while (i < src.length) {
      final ch = src[i];

      // 换行
      if (ch == '\n') {
        endLine();
        i++;
        continue;
      }

      // ---- 处于多行注释中 ----
      if (openBlockComment != null) {
        if (src.startsWith(openBlockComment!, i)) {
          push(openBlockComment!, TokKind.comment);
          i += openBlockComment!.length;
          openBlockComment = null;
        } else {
          push(ch, TokKind.comment);
          i++;
        }
        continue;
      }

      // ---- 处于三引号字符串中 ----
      if (openTriple != null) {
        if (src.startsWith(openTriple!, i)) {
          push(openTriple!, TokKind.string);
          i += openTriple!.length;
          openTriple = null;
        } else {
          push(ch, TokKind.string);
          i++;
        }
        continue;
      }

      // ---- 多行注释开 ----
      if (def.blockComment.length == 2 &&
          src.startsWith(def.blockComment[0], i)) {
        push(def.blockComment[0], TokKind.comment);
        i += def.blockComment[0].length;
        openBlockComment = def.blockComment[1];
        continue;
      }

      // ---- 单行注释 ----
      var matchedLineComment = false;
      for (final lc in def.lineComment) {
        if (lc.isNotEmpty && src.startsWith(lc, i)) {
          // 一路吃到行尾
          final nl = src.indexOf('\n', i);
          final end = nl < 0 ? src.length : nl;
          push(src.substring(i, end), TokKind.comment);
          i = end;
          matchedLineComment = true;
          break;
        }
      }
      if (matchedLineComment) continue;

      // ---- 三引号字符串开 ----
      var matchedTriple = false;
      for (final t in def.tripleStrings) {
        if (src.startsWith(t, i)) {
          push(t, TokKind.string);
          i += t.length;
          openTriple = t;
          matchedTriple = true;
          break;
        }
      }
      if (matchedTriple) continue;

      // ---- 普通字符串 ----
      var matchedString = false;
      for (final q in def.strings) {
        if (src.startsWith(q, i)) {
          final start = i;
          i += q.length;
          // 找同定的闭合符，跳过转义
          while (i < src.length) {
            if (src[i] == '\\') {
              i += 2;
              continue;
            }
            if (src.startsWith(q, i)) {
              i += q.length;
              break;
            }
            // 单行字符串遇到换行就断（除了反引号/模板）
            if (src[i] == '\n' && q != '`') break;
            i++;
          }
          push(src.substring(start, i.clamp(0, src.length)), TokKind.string);
          matchedString = true;
          break;
        }
      }
      if (matchedString) continue;

      // ---- 数字 ----
      if (_isDigit(ch) ||
          (ch == '.' && i + 1 < src.length && _isDigit(src[i + 1]))) {
        final start = i;
        if (src.startsWith('0x', i) || src.startsWith('0X', i)) {
          i += 2;
          while (i < src.length && _isHex(src[i])) {
            i++;
          }
        } else {
          while (i < src.length && (_isDigit(src[i]) || src[i] == '.')) {
            i++;
          }
          // 科学计数 e/E
          if (i < src.length && (src[i] == 'e' || src[i] == 'E')) {
            final save = i;
            i++;
            if (i < src.length && (src[i] == '+' || src[i] == '-')) i++;
            if (i < src.length && _isDigit(src[i])) {
              while (i < src.length && _isDigit(src[i])) {
                i++;
              }
            } else {
              i = save;
            }
          }
          // 类型后缀 f/F/d/D/l/L/u/U
          while (i < src.length && 'fFdDlLuU'.contains(src[i])) {
            i++;
          }
        }
        push(src.substring(start, i), TokKind.number);
        continue;
      }

      // ---- 注解 / 属性（@xxx）----
      if (ch == '@' && i + 1 < src.length && _isIdentStart(src[i + 1])) {
        final start = i;
        i++;
        while (i < src.length && _isIdentPart(src[i])) {
          i++;
        }
        push(src.substring(start, i), TokKind.annotation);
        continue;
      }

      // ---- 标识符 ----
      if (_isIdentStart(ch)) {
        final start = i;
        while (i < src.length && _isIdentPart(src[i])) {
          i++;
        }
        final word = src.substring(start, i);

        // 后面紧跟 ( 的是函数调用
        var j = i;
        while (j < src.length && (src[j] == ' ' || src[j] == '\t')) {
          j++;
        }
        final isCall = j < src.length && src[j] == '(';

        TokKind kind;
        if (def.keywords.contains(word)) {
          kind = TokKind.keyword;
        } else if (def.literals.contains(word)) {
          kind = TokKind.literal;
        } else if (def.types.contains(word)) {
          kind = TokKind.type;
        } else if (isCall) {
          kind = TokKind.func;
        } else if (word.isNotEmpty && _isUpperStart(word)) {
          // 首字母大写的未知名，多半是类/类型，给类型色（视觉更清晰）
          kind = TokKind.type;
        } else {
          kind = TokKind.plain;
        }
        push(word, kind);
        continue;
      }

      // ---- 运算符 ----
      if ('+-*/%=<>!&|^~?:'.contains(ch)) {
        final start = i;
        while (i < src.length && '+-*/%=<>!&|^~?:'.contains(src[i])) {
          i++;
        }
        push(src.substring(start, i), TokKind.operator);
        continue;
      }

      // ---- 标点 ----
      if ('(){}[],;.'.contains(ch)) {
        push(ch, TokKind.punct);
        i++;
        continue;
      }

      // ---- 其他（空白、中文等）----
      push(ch, TokKind.plain);
      i++;
    }
    endLine();

    // 末尾如果多出一个空行（源码以换行结尾），去掉
    if (out.isNotEmpty &&
        out.last.length == 1 &&
        out.last.first.text.isEmpty) {
      out.removeLast();
    }
    return out;
  }

  /// 把一行 token 转成 TextSpan 列表。
  static List<TextSpan> spansOf(
    List<CodeToken> tokens,
    TextStyle base,
    CodePalette palette,
  ) {
    return tokens
        .map((t) => TextSpan(
              text: t.text,
              style: base.copyWith(color: palette.colorOf(t.kind)),
            ))
        .toList();
  }

  static bool _isDigit(String c) {
    final u = c.codeUnitAt(0);
    return u >= 0x30 && u <= 0x39;
  }

  static bool _isHex(String c) {
    final u = c.codeUnitAt(0);
    return (u >= 0x30 && u <= 0x39) ||
        (u >= 0x41 && u <= 0x46) ||
        (u >= 0x61 && u <= 0x66);
  }

  static bool _isIdentStart(String c) {
    final u = c.codeUnitAt(0);
    return (u >= 0x41 && u <= 0x5A) ||
        (u >= 0x61 && u <= 0x7A) ||
        u == 0x5F ||
        u == 0x24 ||
        u > 0x7F;
  }

  static bool _isIdentPart(String c) {
    if (_isIdentStart(c)) return true;
    return _isDigit(c);
  }

  static bool _isUpperStart(String w) {
    final u = w.codeUnitAt(0);
    return u >= 0x41 && u <= 0x5A;
  }

  /// 把一行的 token 列表转成可渲染的 TextSpan 列表。
  ///
  /// 【为什么要单独一个方法】
  ///   highlight() 只负责语义分类（跟 UI 无关，方便单测）；
  ///   颜色和样式由渲染层决定，所以拆成两步。
  ///   baseStyle 传来代码块的等宽样式，颜色按 token 类别覆盖。
  static List<InlineSpan> spansOf(
    List<CodeToken> tokens,
    TextStyle baseStyle,
    CodePalette palette,
  ) {
    // 空行必须给一个占位 span，否则这一行高度塌成 0，行号会错位
    if (tokens.isEmpty) {
      return [TextSpan(text: ' ', style: baseStyle)];
    }
    return [
      for (final t in tokens)
        TextSpan(
          text: t.text,
          style: t.kind == TokKind.plain
              ? baseStyle
              : baseStyle.copyWith(color: palette.colorOf(t.kind)),
        ),
    ];
  }
}