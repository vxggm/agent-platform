#!/usr/bin/env python3
"""CI 里对 Flutter 生成的 Android 工程做「身份 + 签名」改造。

用法：python3 tools/prepare_android.py

前置：已经跑过 flutter create --platforms=android

做四件事（全部幂等，重复跑安全）：
  1) 把 applicationId 改成 com.agentpad.workspace2
  2) 把 AndroidManifest 的 android:label 改成 Workspace2
  3) 注入 key.properties 读取 + signingConfigs.workspace2Release
  4) 给 buildTypes.release 挂上该 signingConfig

⚠ 为什么不再用一排 sed：
   Flutter 3.27 生成的可能是 build.gradle（Groovy），
   也可能是 build.gradle.kts（Kotlin DSL），版本不同产物不同。
   硬写 sed 一定会踩「文件不存在」。
   这里先探测真实文件，再按 DSL 类型分别处理。
"""
import pathlib
import re
import sys

APP_ID = "com.agentpad.workspace2"
LABEL = "Workspace2"
SIGNING_NAME = "workspace2Release"

HEADER = '''import java.util.Properties
import java.io.FileInputStream

// ============================================================
// CI 注入（tools/prepare_android.py）
// 使用第一代「工作区」官方签名身份：
//   WorkspaceNB666.jks / alias=workspacenb666
//   证书 SHA-256 986e7b18f3e9eccb9e2e9ebbd1aa0f92647c3cb77400efbc08b89d9e0a1e59b3
// 二代 applicationId = com.agentpad.workspace2，与一代共存。
// ============================================================
val workspace2KeyProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) FileInputStream(f).use { load(it) }
}

'''

SIGNING_KTS = '''    // ---- CI 注入的 release 签名 ----
    signingConfigs {
        if (workspace2KeyProps.getProperty("storeFile") != null) {
            create("%s") {
                storeFile = file(workspace2KeyProps.getProperty("storeFile"))
                storePassword = workspace2KeyProps.getProperty("storePassword")
                keyAlias = workspace2KeyProps.getProperty("keyAlias")
                keyPassword = workspace2KeyProps.getProperty("keyPassword")
            }
        }
    }

''' % SIGNING_NAME

SIGNING_GROOVY = '''    // ---- CI 注入的 release 签名 ----
    signingConfigs {
        if (workspace2KeyProps.getProperty("storeFile") != null) {
            %s {
                storeFile file(workspace2KeyProps.getProperty("storeFile"))
                storePassword workspace2KeyProps.getProperty("storePassword")
                keyAlias workspace2KeyProps.getProperty("keyAlias")
                keyPassword workspace2KeyProps.getProperty("keyPassword")
            }
        }
    }

''' % SIGNING_NAME


def find_gradle(root: pathlib.Path):
    """返回 (路径, 是否kts)"""
    for name, is_kts in (
        ("android/app/build.gradle.kts", True),
        ("android/app/build.gradle", False),
    ):
        p = root / name
        if p.is_file():
            return p, is_kts
    return None, False


def patch_gradle(path: pathlib.Path, is_kts: bool) -> None:
    src = path.read_text(encoding="utf-8")
    changed = []

    # --- 1) applicationId ---
    if APP_ID not in src:
        new, n = re.subn(
            r'applicationId\s*=?\s*["\'][^"\']*["\']',
            ('applicationId = "%s"' if is_kts else 'applicationId "%s"') % APP_ID,
            src,
        )
        if n:
            src = new
            changed.append(f"applicationId -> {APP_ID}")
        else:
            print("  WARN: 没找到 applicationId 行")

    # --- 2) header ---
    if "workspace2KeyProps" not in src:
        src = HEADER + src
        changed.append("header(key.properties)")

    # --- 3) signingConfigs ---
    if 'create("%s")' % SIGNING_NAME not in src and (
        '"%s"' % SIGNING_NAME not in src
    ):
        if "android {" not in src:
            print("  ERROR: 找不到 android { 块")
            path.write_text(src, encoding="utf-8")
            return
        block = SIGNING_KTS if is_kts else SIGNING_GROOVY
        src = src.replace("android {", "android {\n" + block, 1)
        changed.append("signingConfigs")

    # --- 4) 给 release 挂 signingConfig ---
    marker = 'signingConfig' + (' = signingConfigs.findByName("' if is_kts
                                else ' signingConfigs.')
    if 'signingConfig' not in src or SIGNING_NAME not in src.split("buildTypes")[-1]:
        pat = re.compile(r'(buildTypes\s*\{[^{}]*?release\s*\{)', re.S)
        m = pat.search(src)
        if m:
            line = (
                f'\n            signingConfig signingConfigs.{SIGNING_NAME}'
                if not is_kts
                else f'\n            signingConfig = signingConfigs.findByName("{SIGNING_NAME}")'
            )
            src = src[: m.end()] + line + src[m.end():]
            changed.append("buildTypes.release 挂签名")
        else:
            print("  WARN: 没找到 buildTypes.release")

    path.write_text(src, encoding="utf-8")
    print(f"  {path} 改动: {', '.join(changed) if changed else '无需改动'}")


def patch_manifests(root: pathlib.Path) -> None:
    targets = [
        root / "android/app/src/main/AndroidManifest.xml",
        root / "android/app/src/debug/AndroidManifest.xml",
        root / "android/app/src/profile/AndroidManifest.xml",
    ]
    for p in targets:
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
        print("ERROR: android/ 不存在，先跑 flutter create --platforms=android")
        return 1

    gradle, is_kts = find_gradle(root)
    if gradle is None:
        print("ERROR: 找不到 android/app/build.gradle(.kts)")
        for p in (root / "android/app").glob("*"):
            print("   ", p.name)
        return 1

    print(f"检测到 gradle 文件: {gradle} (kts={is_kts})")
    patch_manifests(root)
    patch_gradle(gradle, is_kts)

    # 结果自检
    final = gradle.read_text(encoding="utf-8")
    checks = {
        "applicationId": APP_ID in final,
        "signingConfigs": SIGNING_NAME in final,
        "header": "workspace2KeyProps" in final,
    }
    print("自检:", checks)
    return 0 if all(checks.values()) else 1


if __name__ == "__main__":
    sys.exit(main())