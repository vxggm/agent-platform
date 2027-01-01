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

APP_ID = "com.agentpad.workspace2"  # 不变：与已装版本同包名，覆盖安装
LABEL = "Cocoon AI"  # 【2026-12-12】应用显示名改为 Cocoon AI
SIGNING_NAME = "workspace2Release"  # 不变：同一签名链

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

    # ---- 2.5) targetSdk 锁 Android 11 (API 30)；minSdk 放宽到 24（安卓 7）----
    #   【主人 2026-12-05 指令：放宽兼容下限，兼容安卓 7】
    #     原 minSdk=26（安卓 8），现在降到 24（安卓 7.0）——
    #     多覆盖 Nexus 5X / 小米 5 / 华为 P9 这批仍在服役的老机。
    #
    #   【为什么不能降到 23 或更低】
    #     Flutter 3.27+ 官方要求 minSdk >= 21，但实际约束是：
    #       · 24 是 `java.nio.file` / `StandardCharsets` 全面可用的起点
    #       · 21~23 的 ART 对某些字节码验证过严，部分 Flutter 插件会崩
    #     24 是「官方推荐 + 实测稳定」的取值，再低就不可靠了。
    #
    #   【降 minSdk 会不会影响已有逻辑】
    #     不会。项目里所有高版本 API 调用都已有 SDK_INT 版本闸：
    #       · android/native_floating/MainActivity.kt:34   SDK_INT < 30 分支
    #       · android/native_floating/ScreenControlService.kt:210  >= R 判断
    #     所以 24~29 的设备会走降级分支，不会崩。
    #
    #   targetSdk=30 不变：仍按安卓 11 规则运行（作用域存储、包可见性生效），
    #   这不影响「能装的最低版本」。
    #   flutter create 生成的模板里写的是
    #     minSdk = flutter.minSdkVersion / targetSdk = flutter.targetSdkVersion
    #   （由 Flutter 全局配置决定，会漂移）。直接替换成字面量：
    #     · minSdkVersion 26  → 支持 Android 8.0+
    #     · targetSdkVersion 30 → 按 Android 11 规则运行（作用域存储、
    #       包可见性等 11 特性生效）
    #   注意 compileSdk 保持模板值不动：它只影响编译期可用 API，
    #   与「目标系统」无关。
    if is_kts:
        pat_tgt = r'targetSdk\s*=\s*[^\n]+'
        rep_tgt = 'targetSdk = 30'
        # minSdk 只在它还是 flutter 变量/漂移值时固定为 24；
        # 若已是 26/30（上轮值）也纠正回 24
        pat_min = r'minSdk\s*=\s*[^\n]+'
        rep_min = 'minSdk = 24'
    else:
        pat_tgt = r'targetSdkVersion\s+[^\n]+'
        rep_tgt = 'targetSdkVersion 30'
        pat_min = r'minSdkVersion\s+[^\n]+'
        rep_min = 'minSdkVersion 24'
    src, n1 = re.subn(pat_min, rep_min, src)
    src, n2 = re.subn(pat_tgt, rep_tgt, src)
    if n1 or n2:
        changed.append(f"minSdk->24/targetSdk->30 x{n1}/{n2}")
    else:
        print("  WARN: 没找到 minSdk/targetSdk（模板可能用了其它写法）")

    # ---- 3.05) jniLibs 必须解压落地（extractNativeLibs）----
    #   【这是终端全废的真根因，2026-12-04 主人实测】
    #     诊断输出：
    #       prootPath: /data/app/com.agentpad.workspace2-.../lib/arm64/libproot.so
    #         → 存在=false
    #       rootfs 目录存在: true（17 个顶层目录齐全，bin/sh、apt-get 都在）
    #
    #   【为什么】
    #     AGP 7+ 默认 packaging.jniLibs.useLegacyPackaging = false，
    #     等价于清单里 extractNativeLibs="false"。这个模式下 so 只留在
    #     APK 内由 linker 直接 mmap，**不会解压到 nativeLibraryDir**。
    #     于是 applicationInfo.nativeLibraryDir 指向的目录是空的：
    #       · System.loadLibrary("proot") → 能用（不算 so 的用法）
    #       · File(.../libproot.so).existsSync() → false
    #       · Process.start(prootPath) → 路径不存在，直接失败
    #     proot 是**可执行二进制**（改名 lib*.so 骗过 jniLibs 过滤），
    #     必须当文件 exec，所以必须让它真的落地。
    #     关掉会让所有 so（含 Flutter 引擎的 10MB+）都解压，浪费用户空间，
    #     冷启动也更慢。这里只对 jniLibs 打开 legacy packaging，
    #     代价是 so 占一份磁盘，换来 proot 能被 exec —— 值得。
    #
    #   【一代对照（2026-12-04 核对，别再猜）】
    #     「新项目Agent 更换后端版/app/build.gradle.kts:159-166」就是这一段：
    #         packaging { jniLibs { useLegacyPackaging = true } }
    #     一代清单里**没有** android:extractNativeLibs 属性，一样跑得好。
    #     所以这里只写这一条，不往清单里加属性：AGP 会自动把它翻成
    #     清单的 extractNativeLibs=true，手写反而可能与 DSL 冲突。
    if is_kts:
        jni_block = (
            "\n    packaging {\n"
            "        jniLibs {\n"
            "            // proot/libshxpty 必须落地到 nativeLibraryDir 才能 exec\n"
            "            useLegacyPackaging = true\n"
            "        }\n"
            "    }\n"
        )
    else:
        jni_block = (
            "\n    packaging {\n"
            "        jniLibs {\n"
            "            useLegacyPackaging true\n"
            "        }\n"
            "    }\n"
        )
    if "useLegacyPackaging" not in src:
        m = re.search(r'\nandroid\s*\{', src)
        if m:
            insert_at = m.end()
            src = src[:insert_at] + jni_block + src[insert_at:]
            changed.append("jniLibs.useLegacyPackaging=true")

    # ---- 2.6) lint 豁免 ExpiredTargetSdkVersion ----
    #   【为什么】主人指令 targetSdk=30（安卓 11），但 AGP 9.3.2 的
    #   lintVital 有硬规则 ExpiredTargetSdkVersion：targetSdk < 33
    #   直接 fatal（那是对 Google Play 商店发版的检查）。
    #   我们走官网直发 APK，不上 Play，该规则不适用。
    #   【为什么不整体禁 lint】只豁免这一条，其它检查照跑
    #   （12-01 决议：lint 保留，只精准摘除不适用的规则）。
    lint_block = (
        "\n    lint {\n"
        "        disable += \"ExpiredTargetSdkVersion\"\n"
        "    }\n"
    ) if is_kts else (
        "\n    lint {\n"
        "        disable 'ExpiredTargetSdkVersion'\n"
        "    }\n"
    )
    if "ExpiredTargetSdkVersion" not in src:
        m = re.search(r'\nandroid\s*\{', src)
        if m:
            insert_at = m.end()
            src = src[:insert_at] + lint_block + src[insert_at:]
            changed.append("lint豁免ExpiredTargetSdkVersion")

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

        # ---- 不在这里写 extractNativeLibs ----
        #   【2026-12-04 核对一代后定案】
        #   一代 app/build.gradle.kts:159-166 只有一句：
        #       packaging { jniLibs { useLegacyPackaging = true } }
        #   清单里**没有** android:extractNativeLibs 属性，一样跑得好。
        #   所以这里不重复写：AGP 会根据 useLegacyPackaging 自动生成
        #   清单里的 extractNativeLibs，手写反而可能与 DSL 冲突报错。
        #   → 真正的修复点在 patch_gradle() 里那段 packaging { },别删。

        # ---- Agent 权限（仅 src/main；debug/profile 不需要） ----
        if "src/main" in str(p):
            # FOREGROUND_SERVICE + POST_NOTIFICATIONS：屏幕控制无障碍的
            # 前台服务仍需要（对话小窗已移除，SYSTEM_ALERT_WINDOW 一并删）。
            agent_perms = [
                "android.permission.FOREGROUND_SERVICE",
                "android.permission.POST_NOTIFICATIONS",
                # 【2026-12-12 修「安装 APK 拉不起 / 卸载闪黑 / 查不到应用」】
                #   照二代真源 AndroidManifest 声明——Android 11+(targetSdk30) 下：
                #   · QUERY_ALL_PACKAGES     查/启动/卸载其它应用必需，没有的话
                #     getLaunchIntentForPackage 恒 null、getPackageInfo 可能 NameNotFound
                #   · REQUEST_INSTALL_PACKAGES  ACTION_VIEW 安装 APK 必需，没有系统直接拒
                #   · REQUEST_DELETE_PACKAGES   ACTION_DELETE 卸载必需，没有卸载页秒退
                "android.permission.QUERY_ALL_PACKAGES",
                "android.permission.REQUEST_INSTALL_PACKAGES",
                "android.permission.REQUEST_DELETE_PACKAGES",
                # 安卓设备管理与操控工具权限（照二代真源 AndroidManifest）。
                "android.permission.PACKAGE_USAGE_STATS",       # get_app_usage_time
                "android.permission.ACCESS_FINE_LOCATION",      # get_device_location
                "android.permission.ACCESS_COARSE_LOCATION",
                "android.permission.WRITE_SETTINGS",            # modify_system_setting
                "android.permission.FOREGROUND_SERVICE_SPECIAL_USE",
                "android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION", # capture_screenshot
                "android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS", # 电池优化豁免弹窗
                # 【2026-12-08 修「拍照没用」】
                #   加号里的「拍照」走 image_picker 的 ImageSource.camera。
                #   image_picker 内部会发起 MediaStore.ACTION_IMAGE_CAPTURE，
                #   而 Android 规定：**只要清单里声明了 CAMERA，**
                #   系统就会在相机 Activity 返回时校验调用方持有权限；
                #   没声明 + 没授权 → SecurityException / 静默返回 null
                #   → 用户看到「点了没反应」。
                #
                #   只声明 CAMERA 就够：
                #     · 运行时权限：image_picker 首次调用时自己申请
                #     · 相册读取：走 SAF/Picker，不需要 READ_MEDIA_IMAGES
                #       （我们 targetSdk=30，那条权限在 33+ 才存在，
                #        写进来反而可能引发清单校验问题）
                "android.permission.CAMERA",
            ]
            for perm in agent_perms:
                if perm not in s and "</manifest>" in s:
                    # PACKAGE_USAGE_STATS 是受保护权限，lint 需要 ignore（照 rc.2 AndroidManifest）
                    ignore = ' tools:ignore="ProtectedPermissions"' if perm.endswith("PACKAGE_USAGE_STATS") else ''
                    s = s.replace(
                        "</manifest>",
                        f'    <uses-permission android:name="{perm}"{ignore}/>\n'
                        "</manifest>",
                    )
                    print(f"  {p.name}: +{perm.split('.')[-1]}")

            # ---- 完整储存权限（主人 2026-12-03 指令，照一代方案）----
            #   Android 10 及以下：WRITE_EXTERNAL_STORAGE（maxSdkVersion=29，
            #     11+ 系统自动忽略）+ application 上 requestLegacyExternalStorage
            #     （targetSdk=30 时对 legacy 视图仍生效的兜底）。
            #   Android 11+：MANAGE_EXTERNAL_STORAGE（所有文件访问），
            #     需用户在设置页手动授予（MainActivity 通道 requestManageStorage）。
            if "src/main" in str(p):
                perms_2add = [
                    # 【2026-12-07】unified_file_picker 库自己声明了
                    # WRITE_EXTERNAL_STORAGE maxSdkVersion=28，跟我们的 29 冲突
                    # → manifest merger 失败。加 tools:replace 覆盖它。
                    '<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE"'
                    ' android:maxSdkVersion="29"'
                    ' tools:replace="android:maxSdkVersion"/>',
                    '<uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"'
                    ' tools:ignore="ScopedStorage"/>',
                ]
                for pd in perms_2add:
                    head = pd.split('name="')[1].split('"')[0]
                    if head not in s and "</manifest>" in s:
                        s = s.replace(
                            "</manifest>",
                            f"    {pd}\n</manifest>",
                        )
                        print(f"  {p.name}: +{head.split('.')[-1]}")
                # tools 命名空间（tools:ignore 需要）
                if "xmlns:tools" not in s and "<manifest" in s:
                    s = re.sub(
                        r"<manifest(\s|\n)",
                        '<manifest xmlns:tools="http://schemas.android.com/tools"\\1',
                        s,
                        count=1,
                    )
                # legacy 储存视图（Android 10 兼容）
                if "requestLegacyExternalStorage" not in s and "<application" in s:
                    s = re.sub(
                        r"<application(\s|\n)",
                        '<application android:requestLegacyExternalStorage="true"\\1',
                        s,
                        count=1,
                    )
                    print(f"  {p.name}: +requestLegacyExternalStorage")

        p.write_text(s, encoding="utf-8")


# ============================================================
# 应用图标
# ============================================================
# 【为什么在这里做】
#   android/ 目录是 CI 里 flutter create 现生成的，工作区里没有，
#   所以图标只能在生成之后覆盖。
#   源图放 assets/branding/ic_launcher.png（工作区里 应用图标_512_1.png 的副本）。
ICON_SRC = "assets/branding/ic_launcher.png"

# 预生成启动图标；CI 直接拷贝，保留 Flutter 的 512px 品牌图。
ICON_DIRS = (
    "mipmap-mdpi",
    "mipmap-hdpi",
    "mipmap-xhdpi",
    "mipmap-xxhdpi",
    "mipmap-xxxhdpi",
)
ICON_VARIANTS = "tools/android_launcher_icons"

def patch_icon(root: pathlib.Path) -> None:
    src = root / ICON_SRC
    if not src.is_file():
        print(f"  WARN: 找不到 {ICON_SRC}，跳过图标替换")
        return
    res = root / "android/app/src/main/res"
    if not res.is_dir():
        print("  WARN: android/app/src/main/res 不存在，跳过图标替换")
        return
    variants = [(d, root / ICON_VARIANTS / f"{d}.png") for d in ICON_DIRS]
    missing = [str(path) for _, path in variants if not path.is_file()]
    if missing:
        raise FileNotFoundError("缺少 Android 启动图标: " + ", ".join(missing))
    total = 0
    for d, path in variants:
        folder = res / d
        folder.mkdir(parents=True, exist_ok=True)
        data = path.read_bytes()
        (folder / "ic_launcher.png").write_bytes(data)
        total += len(data)
    # 自适应图标（Android 8+）：删掉模板生成的 XML 指向，
    # 否则 anydpi-v26 会优先生效、盖住我们刚铺的 PNG。
    anydpi = res / "mipmap-anydpi-v26"
    if anydpi.is_dir():
        for f in anydpi.glob("ic_launcher*.xml"):
            f.unlink()
            print(f"  删除 {f.name}（避免盖住位图图标）")
    print(f"  图标已铺到 {len(variants)} 个 mipmap 目录（共 {total} B）")


# ============================================================
# 对话小窗 —— 已移除（2026-12-03 主人定案）
# ============================================================
# 二代悬浮窗体验远差于一代（焦点抢夺/无缩放/无圆角/滚动跳底）。
# 一代方案是 ComposeView 塞主界面组件，二代 Flutter 壳做不到同构。
# AgentFloatingService.kt / floating_channel.dart / MainActivity 的
# openFloating 通道均已删除。保留的只有：
#   · ScreenControlService（屏幕控制无障碍，照一代）
#   · FOREGROUND_SERVICE / POST_NOTIFICATIONS 权限（screen_control 前台服务仍需）
# SYSTEM_ALERT_WINDOW 权限声明随小窗一起移除。
FLOATING_KT_SRC = "android/native_floating/AgentFloatingService.kt"
FLOATING_KT_PKG_DIR = "android/app/src/main/kotlin/com/agentpad/workspace2/floating"

FLOATING_MANIFEST_SERVICE = (
    # 只声明屏幕控制无障碍服务（小窗 service 已删）
    '        <!-- 屏幕控制无障碍服务（照一代 ScreenControlService） -->\n'
    '        <service\n'
    '            android:name="com.agentpad.workspace2.screencontrol.ScreenControlService"\n'
    '            android:exported="false"\n'
    '            android:label="Cocoon AI 屏幕控制"\n'
    '            android:permission="android.permission.BIND_ACCESSIBILITY_SERVICE">\n'
    '            <intent-filter>\n'
    '                <action android:name="android.accessibilityservice.AccessibilityService"/>\n'
    '            </intent-filter>\n'
    '            <meta-data\n'
    '                android:name="android.accessibilityservice"\n'
    '                android:resource="@xml/screen_control_config"/>\n'
    '        </service>\n'
)

NOTIFICATION_LISTENER_MANIFEST = (
    '        <service\n'
    '            android:name="com.agentpad.workspace2.CocoonNotificationListener"\n'
    '            android:label="Cocoon AI 通知读取"\n'
    '            android:exported="true"\n'
    '            android:permission="android.permission.BIND_NOTIFICATION_LISTENER_SERVICE">\n'
    '            <intent-filter>\n'
    '                <action android:name="android.service.notification.NotificationListenerService"/>\n'
    '            </intent-filter>\n'
    '        </service>\n'
)

# OperitOpenFileProvider —— 修 FileUriExposedException（照 Operit2 preview.49）。
# authority = ${applicationId}.openfiles，exported=false，grantUriPermissions=true。
FLOATING_MANIFEST_PROVIDER = (
    '        <!-- 外部文件打开/APK安装：content:// URI + 精确读取授权 -->\n'
    '        <provider\n'
    '            android:name="com.agentpad.workspace2.OperitOpenFileProvider"\n'
    '            android:authorities="${applicationId}.openfiles"\n'
    '            android:exported="false"\n'
    '            android:grantUriPermissions="true" />\n'
)

FLOATING_STRINGS = (
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<resources>\n'
    '    <string name="screen_control_summary">允许 AI 读取屏幕元素并代你点击、滑动、输入</string>\n'
    '    <string name="screen_control_desc">开启后 AI 可以观察屏幕内容并执行点击、滑动、输入等操作（支付与银行类应用已排除）。可随时在通知栏停止。</string>\n'
    '    <string name="shortcut_dsh">部署服务</string>\n'
    '    <string name="shortcut_camera">拍照问 AI</string>\n'
    '    <string name="shortcut_browser">浏览器</string>\n'
    '</resources>\n'
)


def patch_floating(root: pathlib.Path) -> None:
    """拷悬浮窗 Kotlin + MainActivity + 清单声明 service。"""
    # 1) 拷 AgentFloatingService
    src = root / FLOATING_KT_SRC
    pkg = root / FLOATING_KT_PKG_DIR
    if src.is_file():
        pkg.mkdir(parents=True, exist_ok=True)
        dst = pkg / "AgentFloatingService.kt"
        dst.write_bytes(src.read_bytes())
        print(f"  AgentFloatingService.kt → {dst}")
    else:
        print("  WARN: 找不到悬浮窗 Kotlin 源文件，跳过拷贝")

    # 1.5) 覆盖 MainActivity（模板默认的没有 engine 缓存与 openFloating）
    main_src = root / "android/native_floating/MainActivity.kt"
    main_pkg = root / "android/app/src/main/kotlin/com/agentpad/workspace2"
    if main_src.is_file() and main_pkg.exists():
        # 包路径与 applicationId 对齐；模板默认包名由 scaffold 决定，
        # 这里以 find 兜底定位（org 可能不是 workspace2 直下的路径）
        candidates = list((root / "android/app/src/main/kotlin").rglob("MainActivity.kt"))
        if candidates:
            dst = candidates[0]
            dst.write_bytes(main_src.read_bytes())
            # 【包名对齐】模板 MainActivity 的 package 行必须与目录一致。
            # 模板生成的是 org.agentpad... 形态的话要改 package 行。
            rel = dst.parent
            # 从目录推导包名（android/app/src/main/kotlin/<path...>）
            kt_root = root / "android/app/src/main/kotlin"
            pkg_name = ".".join(rel.relative_to(kt_root).parts)
            text = main_src.read_text(encoding="utf-8")
            import re as _re
            text = _re.sub(
                r'^package\s+[\w.]+',
                f'package {pkg_name}',
                text,
                count=1,
                flags=_re.M,
            )
            dst.write_text(text, encoding="utf-8")
            print(f"  MainActivity.kt → {dst}（package={pkg_name}）")
        else:
            print("  WARN: 找不到模板 MainActivity.kt，跳过覆盖")
    elif not main_src.is_file():
        print("  WARN: 找不到自定义 MainActivity 源文件，跳过")

    # 1.6) 拷 ScreenControlService（屏幕控制无障碍，照一代）
    sc_src = root / "android/native_floating/ScreenControlService.kt"
    sc_pkg = root / "android/app/src/main/kotlin/com/agentpad/workspace2/screencontrol"
    if sc_src.is_file():
        sc_pkg.mkdir(parents=True, exist_ok=True)
        (sc_pkg / "ScreenControlService.kt").write_bytes(sc_src.read_bytes())
        print("  ScreenControlService.kt → screencontrol/")

    # 1.65) 拷 OperitOpenFileProvider（照 Operit2 preview.49，修 FileUriExposedException）
    #   targetSdk=30 下把 App 私有目录的 file:// 交给系统安装器/外部查看器
    #   会直接 FileUriExposedException 崩溃（主人实测 helloworld.apk）。
    #   正解：ContentProvider 生成 content:// URI + 精确读取授权。
    fp_src = root / "android/native_floating/OperitOpenFileProvider.kt"
    fp_pkg = main_pkg
    if fp_src.is_file() and fp_pkg.is_dir():
        dst = fp_pkg / "OperitOpenFileProvider.kt"
        text = fp_src.read_text(encoding="utf-8")
        # package 行必须与实际目录的包名一致（用 MainActivity 的目录）
        import re as _re2
        pkg_name = ".".join(fp_pkg.relative_to(root / "android/app/src/main/kotlin").parts)
        text = _re2.sub(r'^package\s+[\w.]+', f'package {pkg_name}', text, count=1, flags=_re2.M)
        dst.write_text(text, encoding="utf-8")
        print(f"  OperitOpenFileProvider.kt → {pkg_name}")

    # 1.66) 拷 VideoBackgroundView（视频背景原生 VideoView，照一代真机方案）
    vb_src = root / "android/native_floating/VideoBackgroundView.kt"
    if vb_src.is_file() and fp_pkg.is_dir():
        dst = fp_pkg / "VideoBackgroundView.kt"
        import re as _re3
        pkg_name3 = ".".join(fp_pkg.relative_to(root / "android/app/src/main/kotlin").parts)
        text3 = vb_src.read_text(encoding="utf-8")
        text3 = _re3.sub(r'^package\s+[\w.]+', f'package {pkg_name3}', text3, count=1, flags=_re3.M)
        dst.write_text(text3, encoding="utf-8")
        print(f"  VideoBackgroundView.kt → {pkg_name3}")

    # 1.665) 拷 SharedBrowserView（共享浏览器 PlatformView：AI 离屏 WebView reparent 到可见容器）
    sb_src = root / "android/native_floating/SharedBrowserView.kt"
    if sb_src.is_file() and fp_pkg.is_dir():
        import re as _reSb
        dst = fp_pkg / "SharedBrowserView.kt"
        pkg_name_sb = ".".join(fp_pkg.relative_to(root / "android/app/src/main/kotlin").parts)
        text_sb = sb_src.read_text(encoding="utf-8")
        text_sb = _reSb.sub(r'^package\s+[\w.]+', f'package {pkg_name_sb}', text_sb, count=1, flags=_reSb.M)
        dst.write_text(text_sb, encoding="utf-8")
        print(f"  SharedBrowserView.kt → {pkg_name_sb}")

    # 1.668) 拷 IdePreviewActivity（IDE dex 层无构建完整预览宿主）
    ip_src = root / "android/native_floating/IdePreviewActivity.kt"
    if ip_src.is_file() and fp_pkg.is_dir():
        import re as _reIp
        dst = fp_pkg / "IdePreviewActivity.kt"
        pkg_name_ip = ".".join(fp_pkg.relative_to(root / "android/app/src/main/kotlin").parts)
        text_ip = ip_src.read_text(encoding="utf-8")
        text_ip = _reIp.sub(r'^package\s+[\w.]+', f'package {pkg_name_ip}', text_ip, count=1, flags=_reIp.M)
        dst.write_text(text_ip, encoding="utf-8")
        print(f"  IdePreviewActivity.kt → {pkg_name_ip}")

    # 1.67) 拷 CocoonNotificationListener（通知读取，照 Operit2 preview.49）
    nl_src = root / "android/native_floating/CocoonNotificationListener.kt"
    if nl_src.is_file() and fp_pkg.is_dir():
        import re as _re4
        dst = fp_pkg / "CocoonNotificationListener.kt"
        pkg_name4 = ".".join(fp_pkg.relative_to(root / "android/app/src/main/kotlin").parts)
        text4 = nl_src.read_text(encoding="utf-8")
        text4 = _re4.sub(r'^package\s+[\w.]+', f'package {pkg_name4}', text4, count=1, flags=_re4.M)
        dst.write_text(text4, encoding="utf-8")
        print(f"  CocoonNotificationListener.kt → {pkg_name4}")

    # 1.7) 无障碍服务配置 XML + strings
    cfg_src = root / "android/native_floating/screen_control_config.xml"
    res_xml = root / "android/app/src/main/res/xml"
    res_vals = root / "android/app/src/main/res/values"
    if cfg_src.is_file():
        res_xml.mkdir(parents=True, exist_ok=True)
        (res_xml / "screen_control_config.xml").write_bytes(cfg_src.read_bytes())
        print("  res/xml/screen_control_config.xml 就位")
    # 桌面长按图标快捷方式（App Shortcuts）
    shortcuts_src = root / "android/native_floating/shortcuts.xml"
    if shortcuts_src.is_file():
        res_xml.mkdir(parents=True, exist_ok=True)
        (res_xml / "shortcuts.xml").write_bytes(shortcuts_src.read_bytes())
        print("  res/xml/shortcuts.xml 就位")
    res_vals.mkdir(parents=True, exist_ok=True)
    strings = res_vals / "strings.xml"
    if not strings.exists():
        strings.write_text(FLOATING_STRINGS, encoding="utf-8")
        print("  res/values/strings.xml 就位（含 screen_control 描述）")
    else:
        s = strings.read_text(encoding="utf-8")
        if "screen_control_desc" not in s:
            s = s.replace(
                "</resources>",
                '    <string name="screen_control_summary">允许 AI 读取屏幕元素并代你点击、滑动、输入</string>\n'
                '    <string name="screen_control_desc">开启后 AI 可以观察屏幕内容并执行点击、滑动、输入等操作（支付与银行类应用已排除）。可随时在通知栏停止。</string>\n'
                "</resources>",
            )
            strings.write_text(s, encoding="utf-8")
            print("  strings.xml +screen_control 描述")
        # 桌面快捷方式文案（长按图标弹出）
        if "shortcut_dsh" not in s:
            s = s.replace(
                "</resources>",
                '    <string name="shortcut_dsh">部署服务</string>\n'
                '    <string name="shortcut_camera">拍照问 AI</string>\n'
                '    <string name="shortcut_browser">浏览器</string>\n'
                "</resources>",
            )
            strings.write_text(s, encoding="utf-8")
            print("  strings.xml +shortcut 文案")

    # 2) 清单声明 service（仅 src/main）
    manifest = root / "android/app/src/main/AndroidManifest.xml"
    if not manifest.is_file():
        print("  WARN: 主清单不存在，跳过 service 声明")
        return
    s = manifest.read_text(encoding="utf-8")
    if "AgentFloatingService" in s:
        print("  (悬浮窗 service 已声明，跳过)")
    elif "</application>" in s:
        s = s.replace("</application>", FLOATING_MANIFEST_SERVICE + "    </application>")
        manifest.write_text(s, encoding="utf-8")
        print("  AndroidManifest: +AgentFloatingService")
    else:
        print("  WARN: 清单里没有 </application>，service 没声明")

    # 2.38) 声明 IdePreviewActivity（IDE dex 层无构建完整预览宿主）
    s = manifest.read_text(encoding="utf-8")
    if "IdePreviewActivity" in s:
        print("  (IdePreviewActivity 已声明，跳过)")
    elif "</application>" in s:
        s = s.replace(
            "</application>",
            '        <activity\n'
            '            android:name="com.agentpad.workspace2.IdePreviewActivity"\n'
            '            android:exported="false"\n'
            '            android:theme="@android:style/Theme.Material.Light.NoActionBar" />\n'
            "    </application>",
        )
        manifest.write_text(s, encoding="utf-8")
        print("  AndroidManifest: +IdePreviewActivity")
    else:
        print("  WARN: 清单里没有 </application>，IdePreviewActivity 未声明")

    # 2.4) 声明 CocoonNotificationListener（通知读取服务）
    s = manifest.read_text(encoding="utf-8")
    if "CocoonNotificationListener" in s:
        print("  (CocoonNotificationListener 已声明，跳过)")
    elif "</application>" in s:
        s = s.replace("</application>", NOTIFICATION_LISTENER_MANIFEST + "    </application>")
        manifest.write_text(s, encoding="utf-8")
        print("  AndroidManifest: +CocoonNotificationListener")

    # 2.5) 声明 OperitOpenFileProvider（修 FileUriExposedException）
    s = manifest.read_text(encoding="utf-8")
    if "OperitOpenFileProvider" in s:
        print("  (OperitOpenFileProvider 已声明，跳过)")
    elif "</application>" in s:
        s = s.replace("</application>", FLOATING_MANIFEST_PROVIDER + "    </application>")
        manifest.write_text(s, encoding="utf-8")
        print("  AndroidManifest: +OperitOpenFileProvider")

    # 2.6) 桌面长按快捷方式：在 MainActivity 的 <activity> 里加 shortcuts meta-data
    s = manifest.read_text(encoding="utf-8")
    if "android.app.shortcuts" not in s:
        # Flutter 模板主 activity 通常是 .MainActivity；在它的闭合标签前插入 meta-data
        meta = ('\n            <meta-data android:name="android.app.shortcuts" '
                'android:resource="@xml/shortcuts" />')
        # 找 <activity ... android:name=".MainActivity" ...>...</activity>
        m = re.search(r'(<activity\b[^>]*android:name="\.MainActivity"[^>]*>)(.*?)(</activity>)', s, re.S)
        if m:
            s = s[:m.start(2)] + m.group(2) + meta + s[m.end(2):]
            manifest.write_text(s, encoding="utf-8")
            print("  AndroidManifest: +shortcuts meta-data")
        else:
            print("  WARN: 没找到 .MainActivity 标签，shortcuts 未注入")

    # 2.7) 外部分享文件给 AI：MainActivity 加 ACTION_SEND intent-filter
    s = manifest.read_text(encoding="utf-8")
    if "android.intent.action.SEND" not in s:
        send_filters = (
            '\n            <intent-filter android:label="发送给 AI">\n'
            '                <action android:name="android.intent.action.SEND" />\n'
            '                <category android:name="android.intent.category.DEFAULT" />\n'
            '                <data android:mimeType="image/*" />\n'
            '                <data android:mimeType="text/*" />\n'
            '                <data android:mimeType="application/*" />\n'
            '            </intent-filter>\n'
            '            <intent-filter android:label="发送给 AI">\n'
            '                <action android:name="android.intent.action.SEND_MULTIPLE" />\n'
            '                <category android:name="android.intent.category.DEFAULT" />\n'
            '                <data android:mimeType="image/*" />\n'
            '                <data android:mimeType="application/*" />\n'
            '            </intent-filter>'
        )
        m = re.search(r'(<activity\b[^>]*android:name="\.MainActivity"[^>]*>)(.*?)(</activity>)', s, re.S)
        if m:
            s = s[:m.start(2)] + m.group(2) + send_filters + s[m.end(2):]
            manifest.write_text(s, encoding="utf-8")
            print("  AndroidManifest: +ACTION_SEND intent-filter (发送给 AI)")
        else:
            print("  WARN: 没找到 .MainActivity 标签，ACTION_SEND 未注入")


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
    patch_floating(root)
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