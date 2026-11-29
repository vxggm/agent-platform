#!/usr/bin/env python3
"""校验并修复 lib/ 下所有相对 import 路径。

【为什么需要这个脚本】
  手工搭 40 个文件时，相对路径（../、./）极易写错，
  而 Dart 的报错是**连带式**的：一个 import 错了，
  引用它的类型全变成 "not found"，一次刷出几十条错误，
  真因被淹没。

  实测踩过（2026-11-29）：
    lib/ui/app_shell.dart      import '../chat/responsive_shell.dart'
        实际在 lib/ui/chat/ → 应为 'chat/responsive_shell.dart'
    lib/ui/pages/home_page.dart import 'top_bar.dart'
        实际在 lib/ui/chat/ → 应为 '../chat/top_bar.dart'
    lib/ai/stream_decoder.dart  import '../models.dart'
        实际在 lib/ai/     → 应为 'models.dart'
    lib/ui/design/q_design.dart import '../theme/theme_store.dart'
        实际在 lib/theme/  → 应为 '../../theme/theme_store.dart'

【用法】
  python3 tools/fix_imports.py          # 只检查，列出问题
  python3 tools/fix_imports.py --write  # 检查并修复

【原理】
  对每个 `import '相对路径';`：
    1. 按当前文件位置解析出目标绝对路径
    2. 若目标文件不存在：
       a. 取 basename（如 responsive_shell.dart）
       b. 在 lib/ 下搜索同名文件
       c. 若唯一命中，算出正确的相对路径并替换
       d. 若多个命中或零命中，报错人工处理
"""
import os
import pathlib
import re
import sys

LIB = pathlib.Path("lib")

IMPORT_RE = re.compile(
    r"""^\s*import\s+['"](?P<path>[^'"]+)['"]\s*(?:as\s+\w+\s*)?(?:show\s+[^;]+)?;""",
    re.M,
)


def is_relative(p: str) -> bool:
    """判断是否是需要解析的「本地相对 import」。

    ⚠ 关键：Dart 里 `import 'foo.dart';`（纯文件名、不带 ./ 或 ../）
      也是**相对当前文件所在目录**的路径！
      我第一版只认 './' 和 '../' 开头，导致
         lib/ui/app_shell.dart  import 'files_page.dart';
      这种写法被整体跳过 → 构建时 6 个文件 "No such file"，
      后面所有类型连带变成 not found。

    因此这里除了 ./ ../ 之外，只要不是 package:/dart: 开头
    且以 .dart 结尾，都按相对路径处理。
    """
    if p.startswith("package:") or p.startswith("dart:"):
        return False
    if p.startswith("./") or p.startswith("../"):
        return True
    # 纯文件名（含子路径，如 'chat/top_bar.dart'）
    return p.endswith(".dart") and ":" not in p


def build_index() -> dict:
    """basename -> [绝对路径列表]"""
    idx: dict[str, list[pathlib.Path]] = {}
    for f in LIB.rglob("*.dart"):
        idx.setdefault(f.name, []).append(f)
    return idx


def relpath(target: pathlib.Path, src: pathlib.Path) -> str:
    """从 src 所在目录到 target 的相对路径，统一用 / 分隔。"""
    src_dir = src.parent
    try:
        rel = os.path.relpath(target, src_dir)
    except ValueError:
        return ""
    return rel.replace(os.sep, "/")


def main() -> int:
    write = "--write" in sys.argv
    if not LIB.is_dir():
        print("ERROR: lib/ 不存在")
        return 1

    index = build_index()
    problems: list[tuple[pathlib.Path, str, str | None]] = []

    for src in sorted(LIB.rglob("*.dart")):
        text = src.read_text(encoding="utf-8")
        for m in IMPORT_RE.finditer(text):
            p = m.group("path")
            if not is_relative(p):
                continue  # package: 或 dart: 跳过
            target = (src.parent / p).resolve()
            if target.is_file():
                continue

            # 目标不存在 → 按 basename 找
            base = pathlib.Path(p).name
            cands = index.get(base, [])
            if len(cands) == 1:
                fixed = relpath(cands[0].resolve(), src.resolve())
                problems.append((src, p, fixed))
            elif len(cands) == 0:
                problems.append((src, p, None))
            else:
                problems.append((src, p, "AMBIGUOUS:" + ",".join(
                    str(c.relative_to(LIB)) for c in cands)))

    if not problems:
        print("✅ 所有相对 import 均可解析")
        return 0

    print(f"发现 {len(problems)} 处问题：\n")
    fixable = 0
    for src, old, new in problems:
        rel_src = src.relative_to(LIB)
        if new is None:
            print(f"  ❌ {rel_src}\n     '{old}' → 找不到同名文件")
        elif new.startswith("AMBIGUOUS:"):
            print(f"  ⚠ {rel_src}\n     '{old}' → 多个候选 {new[10:]}")
        else:
            fixable += 1
            print(f"  ✔ {rel_src}\n     '{old}'  →  '{new}'")

    if not write:
        print(f"\n可自动修复 {fixable} 处。加 --write 执行。")
        return 0 if fixable == len(problems) else 1

    # ---- 执行替换 ----
    fixed = 0
    for src, old, new in problems:
        if new is None or new.startswith("AMBIGUOUS:"):
            continue
        text = src.read_text(encoding="utf-8")
        # 只替换这一条 import 的引号内内容
        text2 = re.sub(
            re.compile(
                r"""(import\s+['"])""" + re.escape(old) + r"""(['"])"""
            ),
            lambda m: m.group(1) + new + m.group(2),
            text,
            count=1,
        )
        if text2 != text:
            src.write_text(text2, encoding="utf-8")
            fixed += 1

    print(f"\n✅ 已修复 {fixed} 处")
    return 0 if fixed == fixable else 1


if __name__ == "__main__":
    sys.exit(main())