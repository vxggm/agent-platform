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

# AGP 9.3.2 修了 JDK17 下 lint 的 JavaDocParser 崩溃
AGP_VERSION = "9.3.2"
# AGP 9.x 要求 Gradle 8.13+
GRADLE_VERSION = "8.13"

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

# ---- Kotlin DSL 版 ----
#
# 【为什么不能用 java.util.Properties（这是踩穿的坑）】
#   Flutter 3.50.1 的 android/app/build.gradle.kts 是 **Kotlin 脚本**。
#   Kotlin 脚本里 `java` 会被解析成一个隐式接收者（类似的还有 `plugins`、
#   `project` 等脚本作用域成员），所以 `java.util.Properties` 直接报
#       Unresolved reference 'util'
#       Unresolved reference 'io'
#   连锁导致 .use{load(it)} / getProperty 全部无法解析（实测 12 个错）。
#   在 .gradle（Groovy）里没这个问题，但 Flutter 3.50 生成的是 .kts。
#
# 【现在的做法：不碰 java.*，全部走 Gradle 自己的 API】
#   rootProject.file(...)   → Gradle 的 Project.file，读路径
#   file.text               → java.io.File.text 扩展（Gradle 已注入）
#   .trim().lines()         → 纯 Kotlin 解析 key=value，不用 Properties
#   这样既没有 java.* 引用，也不需要任何 import。
KTS_BEFORE = '''// ============================================================
// CI 注入（tools/prepare_android.py）
//
// 签名配置读取：不用 java.util.Properties（Kotlin 脚本里 `java` 会被
// 解析成脚本作用域的隐式接收者，导致 Unresolved reference 'util'）。
// 这里用 Gradle 的 Project.file + File.text 读原文，手工 split 成 Map。
// ============================================================
val ws2Signing: Map<String, String> = run {
    val f = rootProject.file("key.properties")
    if (!f.exists()) return@run emptyMap()
    f.readText()
        .lines()
        .map { it.trim() }
        .filter { it.contains('=') && !it.startsWith('#') }
        .associate {
            val i = it.indexOf('=')
            it.substring(0, i).trim() to it.substring(i + 1).trim()
        }
}

'''

KTS_INSIDE = '''    // ========================================================
    // CI 注入（tools/prepare_android.py）
    // ========================================================
    signingConfigs {
        if (ws2Signing["storeFile"] != null) {
            create("%s") {
                storeFile = file(ws2Signing["storeFile"]!!)
                storePassword = ws2Signing["storePassword"]
                keyAlias = ws2Signing["keyAlias"]
                keyPassword = ws2Signing["keyPassword"]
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
            # 【为什么这里不再插 import】
            #   KTS_BEFORE / KTS_INSIDE 全部使用全限定名，不需要 import。
            #   而且 AGP 9 的 newDsl 下，顶层 import 插到 plugins{} 之前
            #   会让脚本编译报 "Unresolved reference 'util'" 之类的错
            #   （因为它被当成了 android{} 内部代码的一部分）。
            #   所以这里只把 KTS_BEFORE 插到 android { 之前。
            if "ws2Props" not in src:
                src = src[:m.start()] + "\n" + KTS_BEFORE + src[m.start():]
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
            s = new
            print(f"  {p.name}: label -> {LABEL}")

        # ---- INTERNET 权限 ----
        # 【为什么必须加】
        #   Flutter 模板的 src/main/AndroidManifest.xml **不带 INTERNET 权限**，
        #   只有 debug/profile 的清单带。release 包因此完全没有网络能力，
        #   所有 http 请求直接 SocketException —— 主人看到的
        #   「每次都是网络连接失败」就是这么来的。
        if "android.permission.INTERNET" not in s:
            if "</manifest>" in s:
                s = s.replace(
                    "</manifest>",
                    '    <uses-permission android:name="android.permission.INTERNET"/>\n'
                    "</manifest>",
                )
            else:
                # 没有 manifest 结束标签：插在 <application 之前
                s = s.replace(
                    "<application",
                    '<uses-permission android:name="android.permission.INTERNET"/>\n'
                    "    <application",
                    1,
                )
            print(f"  {p.name}: +INTERNET")

        # ---- 允许明文 HTTP ----
        # 用户可能把 Base URL 填成本机/局域网 http 地址（如 127.0.0.1:8080 的
        # 中转网关）。Android 9+ 默认禁止明文，需要显式打开。
        if "usesCleartextTraffic" not in s:
            if "<application" in s:
                s = re.sub(
                    r"<application(\s|\n)",
                    '<application android:usesCleartextTraffic="true"\\1',
                    s,
                    count=1,
                )
                print(f"  {p.name}: +usesCleartextTraffic")

        p.write_text(s, encoding="utf-8")


# ============================================================
# 应用图标
# ============================================================
# 【为什么在这里做】
#   android/ 目录是 CI 里 flutter create 现生成的，工作区里没有，
#   所以图标只能在生成之后覆盖。
#   源图放 assets/branding/ic_launcher.png（工作区里 应用图标_512_1.png 的副本）。
ICON_SRC = "assets/branding/ic_launcher.png"

# Flutter 生成的五个密度目录。直接把源图铺到每个目录里，
# Android 运行时会按目标密度缩放，视觉上没问题；
# 不想在这里做 5 套缩图是为了避免依赖 PIL/ImageMagick。
ICON_DIRS = (
    "mipmap-mdpi",
    "mipmap-hdpi",
    "mipmap-xhdpi",
    "mipmap-xxhdpi",
    "mipmap-xxxhdpi",
)


def patch_icon(root: pathlib.Path) -> None:
    src = root / ICON_SRC
    if not src.is_file():
        print(f"  WARN: 找不到 {ICON_SRC}，跳过图标替换")
        return
    res = root / "android/app/src/main/res"
    if not res.is_dir():
        print("  WARN: android/app/src/main/res 不存在，跳过图标替换")
        return
    data = src.read_bytes()
    done = 0
    for d in ICON_DIRS:
        folder = res / d
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "ic_launcher.png").write_bytes(data)
        done += 1
    # 自适应图标（Android 8+）：删掉模板生成的 XML 指向，
    # 否则 anydpi-v26 会优先生效、盖住我们刚铺的 PNG。
    anydpi = res / "mipmap-anydpi-v26"
    if anydpi.is_dir():
        for f in anydpi.glob("ic_launcher*.xml"):
            f.unlink()
            print(f"  删除 {f.name}（避免盖住位图图标）")
    print(f"  图标已铺到 {done} 个 mipmap 目录（{len(data)} B/份）")


# 把 android 工程的 AGP 版本升到 9.3.2。
#
# 【为什么要升级 AGP】
#   image_picker_android 的 release lint 会触发 Android Lint 内部崩溃：
#       NoSuchMethodError: JavaDocParser.parseDataItem(JavaDocParser.kt:117)
#   官方发布说明确认这是 **JDK 17 下的特定 Bug**，
#   已在 AGP 9.3.2 专门修复。
#
#   所以正确做法是升级 AGP，而不是关掉 lint：
#   lint 能查出真实存在的性能/正确性问题（尤其 Flutter 插件层），
#   关掉等于把体检也一起砍了。
def upgrade_agp(root: pathlib.Path) -> bool:
    """把 settings.gradle(.kts) 里的 AGP 版本改成 9.3.2。"""
    settings = None
    for name in ("settings.gradle.kts", "settings.gradle"):
        p = root / "android" / name
        if p.is_file():
            settings = p
            break
    if settings is None:
        print("  ⚠ 找不到 settings.gradle，跳过 AGP 升级")
        return False

    text = settings.read_text(encoding="utf-8")
    # 匹配: id("com.android.application") version "8.7.0"
    #      id 'com.android.application' version '8.7.0'
    patterns = [
        r'(id\s*\(?\s*["\']com\.android\.application["\']\s*\)?\s*version\s*["\'])([^"\']+)(["\'])',
        r'(id\s*\(?\s*["\']com\.android\.library["\']\s*\)?\s*version\s*["\'])([^"\']+)(["\'])',
    ]
    changed = 0
    for pat in patterns:
        def repl(m):
            nonlocal changed
            old = m.group(2)
            if old == AGP_VERSION:
                return m.group(0)
            changed += 1
            print(f"  AGP {old} -> {AGP_VERSION}")
            return f"{m.group(1)}{AGP_VERSION}{m.group(3)}"

        text = re.sub(pat, repl, text)

    if changed:
        settings.write_text(text, encoding="utf-8")
        print(f"  已升级 AGP（{settings.name}，{changed} 处）")
    else:
        print(f"  AGP 已是 {AGP_VERSION} 或未找到声明")
    return True


def bump_gradle_wrapper(root: pathlib.Path) -> None:
    """AGP 9.x 要求 Gradle 8.13+。若 wrapper 版本更低就升上去。"""
    prop = root / "android" / "gradle" / "wrapper" / "gradle-wrapper.properties"
    if not prop.is_file():
        print("  ⚠ 找不到 gradle-wrapper.properties")
        return
    text = prop.read_text(encoding="utf-8")
    m = re.search(r'distributionUrl=.*gradle-([\d.]+)-', text)
    if not m:
        print("  ⚠ 无法解析 distributionUrl")
        return
    old = m.group(1)
    # 逐段比较版本号
    if tuple(int(x) for x in old.split(".")) >= tuple(
        int(x) for x in GRADLE_VERSION.split(".")
    ):
        print(f"  Gradle {old} 已满足（需要 >= {GRADLE_VERSION}）")
        return
    url = (
        "https://services.gradle.org/distributions/"
        f"gradle-{GRADLE_VERSION}-all.zip"
    )
    text = re.sub(r"distributionUrl=.*", f"distributionUrl={url}", text)
    prop.write_text(text, encoding="utf-8")
    print(f"  Gradle {old} -> {GRADLE_VERSION}")


def main() -> int:
    root = pathlib.Path(".")
    if not (root / "android").is_dir():
        print("ERROR: android/ 不存在")
        return 1

    # 先升级 AGP / Gradle：lint 的 JavaDocParser 崩溃是 JDK17+AGP<9.3.2
    # 的已知 bug，升级后 lint 能正常跑，不需要关掉它。
    print("--- 升级 AGP / Gradle ---")
    upgrade_agp(root)
    bump_gradle_wrapper(root)

    gradle, is_kts = find_gradle(root)
    if gradle is None:
        print("ERROR: 找不到 build.gradle(.kts)")
        return 1

    print(f"gradle 文件: {gradle} (kts={is_kts})")
    patch_manifests(root)
    patch_icon(root)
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