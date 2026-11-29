#!/usr/bin/env python3
"""粗粒度「符号可见性」检查。

【为什么需要】
  dart2js 只会报 "Type 'X' not found" / "'AColors' isn't defined"，
  但不告诉你**是哪个 import 缺了**。40 个文件的工程里，
  这类错误一次能刷出几十条（实测 profile_page 缺一个 import
  → 19 条 AColors 未定义）。

  本脚本做一件很朴素的事：
    对每个文件，收集它用到的「已知项目符号」，
    再看这些符号定义在哪个文件里，
    如果该文件没有被 import（直接或间接），就报出来。

【已知局限，故意写清】
  · 只检查一份「关键符号表」（下面 HANDLERS 常量），
    不是完整类型系统，避免误报淹没真问题
  · 只做一层 import 可达性判断，不展开传递闭包
    （项目里没有 export 中转，一层足够）
"""
import pathlib
import re
import sys

LIB = pathlib.Path("lib")

# 符号 -> 定义所在文件（相对 lib）
# 只登记「被跨文件反复引用、且曾经漏 import」的关键符号
SYMBOLS = {
    "AColors": "theme/theme_store.dart",
    "ChatAccent": "theme/theme_store.dart",
    "ChatMuted": "theme/theme_store.dart",
    "ThemeStore": "theme/theme_store.dart",
    "APalette": "theme/palette.dart",
    "AccentTheme": "theme/palette.dart",
    "QCard": "ui/design/q_design.dart",
    "QButton": "ui/design/q_design.dart",
    "QSpace": "ui/design/q_design.dart",
    "QRadius": "ui/design/q_design.dart",
    "QScaffold": "ui/design/q_design.dart",
    "QEmpty": "ui/design/q_design.dart",
    "QSettingRow": "ui/design/q_design.dart",
    "QSectionTitle": "ui/design/q_design.dart",
    "QStaggeredIn": "ui/design/q_design.dart",
    "QSegmented": "ui/design/q_design.dart",
    "QDialog": "ui/design/q_design.dart",
    "QIconButton": "ui/design/q_design.dart",
    "QDur": "ui/design/q_design.dart",
    "QCurves": "ui/design/q_design.dart",
    "SessionMode": "ui/chat/top_bar.dart",
    "SessionItem": "ui/chat/sidebar.dart",
    "SessionSidebar": "ui/chat/sidebar.dart",
    "sizeClassOf": "ui/chat/responsive_shell.dart",
    "SizeClass": "ui/chat/responsive_shell.dart",
    "kSidebarWidth": "ui/chat/responsive_shell.dart",
    "kChatContentMaxWidth": "ui/chat/responsive_shell.dart",
    "RikkaBubble": "ui/chat/bubble.dart",
    "BreathingDots": "ui/chat/bubble.dart",
    "RikkaFileChip": "ui/chat/bubble.dart",
    "RikkaImageTile": "ui/chat/bubble.dart",
    "AgentComposer": "ui/chat/composer.dart",
    "ComposerAttachment": "ui/chat/composer.dart",
    "MarkdownBody": "ui/chat/markdown_body.dart",
    "MdTable": "ui/chat/markdown.dart",
    "MdCodeBlock": "ui/chat/markdown.dart",
    "ChainOfThought": "ui/chat/chain_of_thought.dart",
    "CotStep": "ui/chat/chain_of_thought.dart",
    "ChatController": "ui/chat/chat_controller.dart",
    "ChatMessage": "ui/chat/chat_controller.dart",
    "ChatPhase": "ui/chat/chat_controller.dart",
    "LiveChatPage": "ui/chat/live_chat_page.dart",
    "AppShell": "ui/app_shell.dart",
    "AppRoute": "ui/app_shell.dart",
    "AiClient": "ai/ai_client.dart",
    "ProviderKind": "ai/ai_client.dart",
    "ProviderConfig": "ai/ai_client.dart",
    "AiHttpException": "ai/ai_client.dart",
    "UIMessage": "ai/models.dart",
    "UIMessagePart": "ai/models.dart",
    "MessageRole": "ai/models.dart",
    "TextPart": "ai/models.dart",
    "ReasoningPart": "ai/models.dart",
    "ToolPart": "ai/models.dart",
    "ImagePart": "ai/models.dart",
    "StreamChunk": "ai/models.dart",
    "TokenUsage": "ai/models.dart",
    "AiProtocolException": "ai/models.dart",
}

IMPORT_RE = re.compile(r"""^\s*import\s+['"]([^'"]+)['"]""", re.M)
# 排除「自己定义」与「注释里提到」
WORD_RE_TMPL = r"\b{}\b"


def resolve(src: pathlib.Path, imp: str) -> pathlib.Path | None:
    if imp.startswith("package:") or imp.startswith("dart:"):
        # package:workspace2/xxx -> lib/xxx
        if imp.startswith("package:workspace2/"):
            return LIB / imp[len("package:workspace2/"):]
        return None
    return (src.parent / imp).resolve()


def main() -> int:
    files = sorted(LIB.rglob("*.dart"))
    problems = []

    for f in files:
        rel = f.relative_to(LIB).as_posix()
        text = f.read_text(encoding="utf-8")

        # 本文件直接 import 的目标（rel 形式）
        imported = set()
        for m in IMPORT_RE.finditer(text):
            t = resolve(f, m.group(1))
            if t is not None and t.is_file():
                try:
                    imported.add(t.relative_to(LIB.resolve()).as_posix())
                except ValueError:
                    pass

        # 去掉注释行再找符号，避免注释里的名字误报
        code_lines = []
        for line in text.splitlines():
            s = line.lstrip()
            if s.startswith("//") or s.startswith("*") or s.startswith("/*"):
                continue
            code_lines.append(line)
        code = "\n".join(code_lines)

        for sym, def_file in SYMBOLS.items():
            if def_file == rel:
                continue  # 自己定义的
            if not re.search(WORD_RE_TMPL.format(re.escape(sym)), code):
                continue  # 没用
            if def_file in imported:
                continue  # 已 import
            problems.append((rel, sym, def_file))

    if not problems:
        print("✅ 关键符号的 import 全部到位")
        return 0

    print(f"发现 {len(problems)} 处缺 import：\n")
    by_file: dict[str, list] = {}
    for rel, sym, df in problems:
        by_file.setdefault(rel, []).append((sym, df))

    for rel, items in by_file.items():
        print(f"  {rel}")
        seen = set()
        for sym, df in items:
            key = (sym, df)
            if key in seen:
                continue
            seen.add(key)
            print(f"      用了 {sym:<20} 但没 import  '{df}'")

    return 1


if __name__ == "__main__":
    sys.exit(main())