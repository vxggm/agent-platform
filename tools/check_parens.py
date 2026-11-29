#!/usr/bin/env python3
"""粗粒度括号配平检查，用来快速定位 Dart 文件里
"Can't find ')' to match '('" 这类语法错误的真实位置。

【为什么需要】
  dart2js 报错行号往往是**发现不匹配的那一行**，而不是真正缺失的位置。
  例如 composer.dart 报 262 行 `Expanded(`，
  但真正的括号丢失可能在更早的 100 多行处。

【局限（明确写清，避免误信）】
  · 只做括号计数，不识别字符串/注释里的括号
    （本项目代码里括号出现在字符串里的情况极少，
      若有会误报，届时人工复核）
  · 只报「第一个不平衡点」，不做 AST 分析

用法：
  python3 tools/check_parens.py lib/ui/chat/composer.dart
  python3 tools/check_parens.py lib        # 检查整个目录
"""
import pathlib
import sys


def strip_strings_and_comments(src: str) -> str:
    """把字符串/注释内容替换成空格，保留长度与换行，便于定位。"""
    out = []
    i = 0
    n = len(src)
    state = "code"  # code | line_comment | block_comment | sq | dq | bt
    while i < n:
        c = src[i]
        nxt = src[i + 1] if i + 1 < n else ""

        if state == "code":
            if c == "/" and nxt == "/":
                state = "line_comment"
                out.append("  ")
                i += 2
                continue
            if c == "/" and nxt == "*":
                state = "block_comment"
                out.append("  ")
                i += 2
                continue
            if c in ("'", '"'):
                state = "sq" if c == "'" else "dq"
                out.append(" ")
                i += 1
                continue
            if c == "`":
                state = "bt"
                out.append(" ")
                i += 1
                continue
            out.append(c)
            i += 1
            continue

        if state == "line_comment":
            if c == "\n":
                state = "code"
                out.append("\n")
            else:
                out.append(" ")
            i += 1
            continue

        if state == "block_comment":
            if c == "*" and nxt == "/":
                state = "code"
                out.append("  ")
                i += 2
                continue
            out.append("\n" if c == "\n" else " ")
            i += 1
            continue

        # 字符串内
        if c == "\\":
            out.append("  ")
            i += 2
            continue
        if (state == "sq" and c == "'") or (state == "dq" and c == '"') or (
            state == "bt" and c == "`"
        ):
            state = "code"
            out.append(" ")
            i += 1
            continue
        out.append("\n" if c == "\n" else " ")
        i += 1

    return "".join(out)


PAIRS = {")": "(", "]": "[", "}": "{"}
OPEN = set("([{")


def check_file(path: pathlib.Path) -> int:
    src = path.read_text(encoding="utf-8")
    clean = strip_strings_and_comments(src)
    stack: list[tuple[str, int, int]] = []  # (char, line, col)
    line = 1
    col = 0
    for ch in clean:
        if ch == "\n":
            line += 1
            col = 0
            continue
        col += 1
        if ch in OPEN:
            stack.append((ch, line, col))
        elif ch in PAIRS:
            if not stack:
                print(f"  ❌ {path}: {line}:{col} 多余的 '{ch}'")
                return 1
            op, ol, oc = stack.pop()
            if op != PAIRS[ch]:
                print(
                    f"  ❌ {path}: {line}:{col} '{ch}' 与 "
                    f"{ol}:{oc} 的 '{op}' 不匹配"
                )
                return 1

    if stack:
        op, ol, oc = stack[-1]
        # 打印该行原文，便于人工确认
        raw_lines = src.splitlines()
        snippet = raw_lines[ol - 1].strip() if ol - 1 < len(raw_lines) else ""
        print(f"  ❌ {path}: 未闭合的 '{op}'（{ol}:{oc}）")
        print(f"     该行内容: {snippet}")
        print(f"     还有 {len(stack)} 个未闭合括号")
        return 1

    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: check_parens.py <file-or-dir>")
        return 2

    target = pathlib.Path(sys.argv[1])
    files = [target] if target.is_file() else sorted(target.rglob("*.dart"))

    bad = 0
    for f in files:
        rc = check_file(f)
        if rc:
            bad += 1

    if bad == 0:
        print(f"✅ {len(files)} 个文件括号全部配平")
    else:
        print(f"\n⚠ {bad}/{len(files)} 个文件有问题")
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())