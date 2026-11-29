#!/usr/bin/env python3
"""CI 里对 Flutter 生成的 Android 工程做「身份 + 签名」改造。

用法：python3 tools/prepare_android.py

前置：已经跑过 tools/scaffold.sh android

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
【上一版为什么炸】——真机日志实测
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
报错：
  build file 'android/app/build.gradle': 16:
  only buildscript {}, pluginManagement {} and other plugins {}
  script blocks are allowed before plugins {} blocks,
  no other statements are allowed

根因：
  Groovy 版 build.gradle 要求 `plugins { }` 必须是 **第一个语句块**。
  上一版把 `import ...` 和 `val workspace2KeyProps = ...` 插到了
  文件最开头，正好顶在 plugins 前面 → 直接编译失败。

本版做法：
  · 不往文件头插任何东西
  · 变量声明与 signingConfigs 全部插进 `android {` 块内部
    （Groovy 里 android 块内允许声明局部变量）
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
"""
import pathlib
import re
import sys

APP_ID = "com.agentpad.workspace2"
LABEL = "Workspace2"
SIGNING_NAME = "workspace2Release"

# ---- Groovy 版：变量 + signingConfigs，全部塞进 android { } 里 ----
GROOVY_INSIDE = '''    // ========================================================
    // CI 注入（tools/prepare_android.py）
    // 用第一代「工作区」官方签名身份：
    //   WorkspaceNB666.jks / alias=workspacenb666
    //   证书 SHA-256 986e7b18f3e9eccb9e2e9ebbd1aa0f92647c3cb77400efbc08b89d9e0a1e59b3
    // 二代 applicationId = com.agentpad.workspace2，与一代共存。
    // ========================================================
    def ws2Props = new Properties()
    def ws2PropsFile = rootProject.file("key.properties")
    if (ws2PropsFile.exists()) {
        ws2PropsFile.withInputStream { ws2Props.load(it) }
    }

    signingConfigs {
        if (ws2Props.getProperty("storeFile") != null) {
            %s {
                storeFile file(ws2Props.getProperty("storeFile"))
                storePassword ws2Props.getProperty("storePassword")
                keyAlias ws2Props.getProperty("keyAlias")
                keyPassword ws2Props.getProperty("keyPassword")
            }
        }
    }

''' % SIGNING_NAME

# ---- Kotlin DSL 版：同样塞进 android { } 里 ----
KTS_INSIDE = '''    // ========================================================
    // CI 注入（tools/prepare_android.py）
    // ========================================================
    val ws2Props = java.util.Properties().apply {
        val f = rootProject.file("key.properties")
        if (f.exists()) java.io.FileInputStream(f).use { load(it) }
    }

    signingConfigs {
        if (ws2Props.getProperty("storeFile") != null) {
            create("%s") {
                storeFile = file(ws2Props.getProperty("storeFile"))
                storePassword = ws2Props.getProperty("storePassword")
                keyAlias = ws2Props.getProperty("keyAlias")
                keyPassword = ws2Props.getProperty("keyPassword")
            }
        }
    }

''' % SIGNING_NAME


def find_gradle(root: pathlib.Path):
    for name, is_kts in (
        ("android/app/build.gradle.kts", True),
        ("android/app/build.gradle", False),
    ):
        p = root / name
        if p.is_file():
            return p, is_kts
    return None, False


def patch_gradle(path: pathlib.Path, is_kts: bool) -> int:
    src = path.read_text(encoding="utf-8")
    changed = []

    # ---- 1) applicationId ----
    if APP_ID not in src:
        new, n = re.subn(
            r'applicationId\s*=?\s*["\'][^"\']*["\']',
            ('applicationId = "%s"' if is_kts else 'applicationId "%s"') % APP_ID,
            src,
        )
        if n:
            src = new
            changed.append(f"applicationId->{APP_ID}")
        else:
            print("  WARN: 没找到 applicationId")

    # ---- 2) signingConfigs：插进 android { 内部 ----
    inside = KTS_INSIDE if is_kts else GROOVY_INSIDE
    if SIGNING_NAME not in src:
        m = re.search(r'\nandroid\s*\{', src)
        if not m:
            print("  ERROR: 找不到 android {")
            path.write_text(src, encoding="utf-8")
            return 1
        if is_kts:
            # 检查是否已经 import 过
            head = src[:m.start()]
            need_imports = []
            if "java.util.Properties" not in head and "import java.util.Properties" not in head:
                need_imports.append("import java.util.Properties")
            if "java.io.FileInputStream" not in head and "import java.io.FileInputStream" not in head:
                need_imports.append("import java.io.FileInputStream")
            if need_imports:
                # kts 允许 import 在 plugins 之前（Kotlin 脚本合法）
                src = "\n".join(need_imports) + "\n" + src
                m = re.search(r'\nandroid\s*\{', src)
        insert_at = m.end()
        src = src[:insert_at] + "\n" + inside + src[insert_at:]
        changed.append("signingConfigs")
    else:
        print("  (signingConfigs 已存在，跳过)")

    # ---- 3) buildTypes.release 挂签名 ----
    # ⚠ 关键坑（2026-11-29 真机实测）：
    #   Flutter 3.27 模板的 release 块里本来就有一行
    #       signingConfig = signingConfigs.getByName("debug")
    #   如果只是「在它前面插入」，后面的 debug 行会把我们的签名覆盖回去，
    #   最终 APK 还是 CN=Android Debug（实测见过）。
    #   所以必须先删掉模板那行 debug 签名，再插入我们自己的。
    bt = re.search(r'buildTypes\s*\{', src)
    if bt:
        # 3.1 先摘掉模板自带的 debug 签名
        pat_debug = (
            r'[ \t]*signingConfig\s*=\s*signingConfigs\.(?:getByName|findByName|getAt)\(\s*["\']debug["\']\s*\)[ \t]*\r?\n'
            r'|[ \t]*signingConfig\s*=\s*signingConfigs\.debug[ \t]*\r?\n'
            r'|[ \t]*signingConfig\s+signingConfigs\.debug[ \t]*\r?\n'
        )
        src, n_del = re.subn(pat_debug, '', src)
        if n_del:
            changed.append(f"删模板debug签名x{n_del}")

        bt = re.search(r'buildTypes\s*\{', src)
        seg = src[bt.end():]
        rel = re.search(r'release\s*\{', seg)
        if rel:
            abs_pos = bt.end() + rel.end()
            before = src[:abs_pos]
            after = src[abs_pos:]
            if SIGNING_NAME not in after[:400]:
                line = (
                    f'\n            signingConfig = signingConfigs.getByName("{SIGNING_NAME}")'
                    if is_kts
                    else f'\n            signingConfig signingConfigs.{SIGNING_NAME}'
                )
                src = before + line + after
                changed.append("release挂签名")
        else:
            print("  WARN: buildTypes 内没找到 release")
    else:
        print("  WARN: 没找到 buildTypes")

    path.write_text(src, encoding="utf-8")
    print(f"  {path.name} 改动: {', '.join(changed) if changed else '无'}")
    return 0


def patch_manifests(root: pathlib.Path) -> None:
    for rel in (
        "android/app/src/main/AndroidManifest.xml",
        "android/app/src/debug/AndroidManifest.xml",
        "android/app/src/profile/AndroidManifest.xml",
    ):
        p = root / rel
        if not p.is_file():
            continue
        s = p.read_text(encoding="utf-8")
        new, n = re.subn(r'android:label="[^"]*"', f'android:label="{LABEL}"', s)
        if n:
            p.write_text(new, encoding="utf-8")
            print(f"  {p.name}: label -> {LABEL}")


def main() -> int:
    root = pathlib.Path(".")
    if not (root / "android").is_dir():
        print("ERROR: android/ 不存在")
        return 1

    gradle, is_kts = find_gradle(root)
    if gradle is None:
        print("ERROR: 找不到 build.gradle(.kts)")
        return 1

    print(f"gradle 文件: {gradle} (kts={is_kts})")
    patch_manifests(root)
    rc = patch_gradle(gradle, is_kts)

    final = gradle.read_text(encoding="utf-8")
    checks = {
        "applicationId": APP_ID in final,
        "signingConfigs": SIGNING_NAME in final,
        "plugins_still_first": final.lstrip().startswith("plugins")
        or final.lstrip().startswith("import")
        or final.lstrip().startswith("//"),
    }
    print("自检:", checks)

    # 关键校验：确保 plugins { 之前没有非法语句
    idx = final.find("plugins {")
    if idx > 0:
        head = final[:idx]
        # 允许注释、import（kts）
        bad = [
            ln for ln in head.splitlines()
            if ln.strip()
            and not ln.strip().startswith("//")
            and not ln.strip().startswith("import ")
            and not ln.strip().startswith("/*")
            and not ln.strip().startswith("*")
        ]
        if bad:
            print("  ⚠ plugins 之前有非注释/非import 语句（Groovy 会报错）:")
            for b in bad[:5]:
                print("    ", b)
            if not is_kts:
                return 1

    return rc


if __name__ == "__main__":
    sys.exit(main())