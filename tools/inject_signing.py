#!/usr/bin/env python3
"""给 Flutter 生成的 android/app/build.gradle.kts 注入 release 签名配置。

用法：python3 tools/inject_signing.py android/app/build.gradle.kts

为什么用脚本而不是在 workflow 里内联 heredoc：
  GitHub Actions 的 run: | 会保留缩进，但 heredoc 里的 Python 代码
  如果本身有缩进（if/for 里），YAML 解析后可能被当成多行字符串
  的一部分而丢缩进，导致 IndentationError。写成独立文件最稳。

做的事（幂等，重复跑不会重复插入）：
  1) 文件头插入 key.properties 读取逻辑
  2) android { } 块里插入 signingConfigs.workspace2Release
  3) buildTypes.release 挂上 signingConfig
"""
import re
import sys
import pathlib

HEADER = '''import java.util.Properties
import java.io.FileInputStream

// ============================================================
// CI 签名配置（由 tools/inject_signing.py 注入）
//
// 从 android/key.properties 读取。该文件由 workflow 的
// "Restore signing keystore" 步骤生成，内容来自 GitHub Secrets：
//   ANDROID_KEYSTORE_BASE64 / ANDROID_STORE_PASSWORD
//   ANDROID_KEY_ALIAS      / ANDROID_KEY_PASSWORD
//
// 使用的是第一代「工作区」官方签名身份
// （WorkspaceNB666.jks, alias=workspacenb666,
//   证书 SHA-256 986e7b18f3e9...59b3）。
// 二代包名 com.agentpad.workspace2 与一代 com.agentpad.workspace
// 不同，因此可共存，且信任链一致。
// ============================================================
val workspace2KeyProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) FileInputStream(f).use { load(it) }
}

'''

SIGNING_BLOCK = '''    // ---- CI 注入的 release 签名 ----
    signingConfigs {
        if (workspace2KeyProps.getProperty("storeFile") != null) {
            create("workspace2Release") {
                storeFile = file(workspace2KeyProps.getProperty("storeFile"))
                storePassword = workspace2KeyProps.getProperty("storePassword")
                keyAlias = workspace2KeyProps.getProperty("keyAlias")
                keyPassword = workspace2KeyProps.getProperty("keyPassword")
            }
        }
    }

'''


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: inject_signing.py <build.gradle.kts>")
        return 2

    path = pathlib.Path(sys.argv[1])
    if not path.is_file():
        print(f"ERROR: {path} 不存在")
        return 1

    src = path.read_text(encoding="utf-8")

    # 1) 头部
    if "workspace2KeyProps" not in src:
        src = HEADER + src
        print("step1: 已注入 key.properties 读取")

    # 2) signingConfigs（插在 android { 之后的第一行）
    if 'create("workspace2Release")' not in src:
        if "android {" not in src:
            print("ERROR: 找不到 android { 块")
            return 1
        src = src.replace("android {", "android {\n" + SIGNING_BLOCK, 1)
        print("step2: 已注入 signingConfigs")

    # 3) release 挂 signingConfig
    if 'signingConfig = signingConfigs.findByName("workspace2Release")' not in src:
        # 匹配 buildTypes { ... release { ... } }
        # 在 release 块内第一行插入 signingConfig
        pattern = re.compile(
            r'(buildTypes\s*\{[^{}]*?release\s*\{)',
            re.S,
        )
        m = pattern.search(src)
        if m:
            insert_at = m.end()
            src = (
                src[:insert_at]
                + '\n            signingConfig = signingConfigs.findByName("workspace2Release")'
                + src[insert_at:]
            )
            print("step3: 已给 buildTypes.release 挂上 signingConfig")
        else:
            print("WARN: 没找到 buildTypes.release 块，跳过 step3")

    path.write_text(src, encoding="utf-8")
    print(f"OK: {path} 已更新")
    return 0


if __name__ == "__main__":
    sys.exit(main())