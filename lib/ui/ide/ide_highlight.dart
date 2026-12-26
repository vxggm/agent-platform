// IDE 语法高亮与文件图标配置（全中文名称，多语言覆盖）。
//
// 基于 re_editor 0.10 + re_highlight 0.0.3（纯 Dart，全平台通用）。
// 高亮规则通过 CodeHighlightThemeModeExtension（Mode.themeMode）转成
// CodeHighlightTheme，主题跟随深浅色切换。
import 'package:flutter/material.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/styles/atom-one-dark.dart';
import 'package:re_highlight/styles/atom-one-light.dart';

class IdeHighlight {
  IdeHighlight._();

  static String languageOf(String path) {
    final name = path.split('/').last.toLowerCase();
    final dot = name.lastIndexOf('.');
    final ext = dot >= 0 ? name.substring(dot + 1) : '';
    switch (ext) {
      case 'java':
        return 'java';
      case 'kt':
      case 'kts':
        return 'kotlin';
      case 'xml':
        return 'xml';
      case 'dart':
        return 'dart';
      case 'py':
        return 'python';
      case 'js':
      case 'mjs':
      case 'cjs':
        return 'javascript';
      case 'ts':
        return 'typescript';
      case 'css':
        return 'css';
      case 'json':
        return 'json';
      case 'md':
      case 'markdown':
        return 'markdown';
      case 'yaml':
      case 'yml':
        return 'yaml';
      case 'sh':
      case 'bash':
        return 'bash';
      case 'c':
      case 'h':
      case 'cpp':
      case 'cc':
      case 'hpp':
        return 'cpp';
      case 'cs':
        return 'csharp';
      case 'go':
        return 'go';
      case 'rs':
        return 'rust';
      case 'sql':
        return 'sql';
      case 'html':
      case 'htm':
        return 'xml';
      default:
        if (name == 'dockerfile') return 'bash';
        if (name == 'makefile') return 'bash';
        return 'plain';
    }
  }

  static String languageLabel(String path) {
    switch (languageOf(path)) {
      case 'java':
        return 'Java';
      case 'kotlin':
        return 'Kotlin';
      case 'xml':
        return path.toLowerCase().endsWith('.html') ||
                path.toLowerCase().endsWith('.htm')
            ? 'HTML'
            : 'XML';
      case 'dart':
        return 'Dart';
      case 'python':
        return 'Python';
      case 'javascript':
        return 'JavaScript';
      case 'typescript':
        return 'TypeScript';
      case 'css':
        return 'CSS';
      case 'json':
        return 'JSON';
      case 'markdown':
        return 'Markdown';
      case 'yaml':
        return 'YAML';
      case 'bash':
        return 'Shell';
      case 'cpp':
        return 'C/C++';
      case 'csharp':
        return 'C#';
      case 'go':
        return 'Go';
      case 'rust':
        return 'Rust';
      case 'sql':
        return 'SQL';
      default:
        return '文本';
    }
  }

  static CodeHighlightTheme _themeFor(String lang, bool dark) {
    final theme = dark ? atomOneDarkTheme : atomOneLightTheme;
    final map = <String, CodeHighlightThemeMode>{};
    switch (lang) {
      case 'java':
        map['java'] = langJava.themeMode;
        break;
      case 'kotlin':
        map['kotlin'] = langKotlin.themeMode;
        break;
      case 'xml':
        map['xml'] = langXml.themeMode;
        break;
      case 'dart':
        map['dart'] = langDart.themeMode;
        break;
      case 'python':
        map['python'] = langPython.themeMode;
        break;
      case 'javascript':
        map['javascript'] = langJavascript.themeMode;
        break;
      case 'typescript':
        map['typescript'] = langTypescript.themeMode;
        break;
      case 'css':
        map['css'] = langCss.themeMode;
        break;
      case 'json':
        map['json'] = langJson.themeMode;
        break;
      case 'markdown':
        map['markdown'] = langMarkdown.themeMode;
        break;
      case 'yaml':
        map['yaml'] = langYaml.themeMode;
        break;
      case 'bash':
        map['bash'] = langBash.themeMode;
        break;
      case 'cpp':
        map['cpp'] = langCpp.themeMode;
        break;
      case 'csharp':
        map['csharp'] = langCsharp.themeMode;
        break;
      case 'go':
        map['go'] = langGo.themeMode;
        break;
      case 'rust':
        map['rust'] = langRust.themeMode;
        break;
      case 'sql':
        map['sql'] = langSql.themeMode;
        break;
      default:
        break;
    }
    return CodeHighlightTheme(languages: map, theme: theme);
  }

  static CodeEditorStyle style({
    required String path,
    required bool dark,
    required Color backgroundColor,
    required Color textColor,
    required Color accentColor,
    required Color lineColor,
    double fontSize = 13.5,
  }) {
    return CodeEditorStyle(
      fontSize: fontSize,
      fontHeight: 1.5,
      fontFamily: 'monospace',
      textColor: textColor,
      backgroundColor: backgroundColor,
      hintTextColor: textColor.withValues(alpha: 0.4),
      cursorColor: accentColor,
      cursorWidth: 2,
      cursorLineColor: lineColor.withValues(alpha: 0.08),
      selectionColor: accentColor.withValues(alpha: 0.22),
      codeTheme: _themeFor(languageOf(path), dark),
    );
  }

  /// 彩色文件图标（语言辨识度一眼可见）。
  static IconData fileIcon(String path) {
    final name = path.split('/').last.toLowerCase();
    if (name.endsWith('.java')) return Icons.coffee_outlined;
    if (name.endsWith('.kt') || name.endsWith('.kts')) return Icons.bolt_outlined;
    if (name.endsWith('.dart')) return Icons.flutter_dash;
    if (name.endsWith('.py')) return Icons.terminal_outlined;
    if (name.endsWith('.json')) return Icons.data_object;
    if (name.endsWith('.md') || name.endsWith('.markdown')) {
      return Icons.description_outlined;
    }
    if (name.endsWith('.html') || name.endsWith('.htm')) return Icons.html;
    if (name.endsWith('.xml')) return Icons.code;
    if (name.endsWith('.css')) return Icons.palette_outlined;
    if (name.endsWith('.js') || name.endsWith('.ts')) return Icons.javascript;
    if (name.endsWith('.png') || name.endsWith('.jpg') || name.endsWith('.webp')) {
      return Icons.image_outlined;
    }
    if (name.endsWith('.apk')) return Icons.android;
    if (name.endsWith('.sh')) return Icons.terminal;
    return Icons.insert_drive_file_outlined;
  }

  static Color fileIconColor(String path, Color fallback) {
    final name = path.split('/').last.toLowerCase();
    if (name.endsWith('.java')) return const Color(0xFFE76F00);
    if (name.endsWith('.kt') || name.endsWith('.kts')) {
      return const Color(0xFF7F52FF);
    }
    if (name.endsWith('.dart')) return const Color(0xFF0175C2);
    if (name.endsWith('.xml') || name.endsWith('.html')) {
      return const Color(0xFF009688);
    }
    if (name.endsWith('.json')) return const Color(0xFF8D6E63);
    if (name.endsWith('.md')) return const Color(0xFF5C6BC0);
    if (name.endsWith('.css')) return const Color(0xFF2965F1);
    if (name.endsWith('.js') || name.endsWith('.ts')) {
      return const Color(0xFFD7A900);
    }
    if (name.endsWith('.py')) return const Color(0xFF3572A5);
    if (name.endsWith('.apk')) return const Color(0xFF3DDC84);
    return fallback;
  }
}