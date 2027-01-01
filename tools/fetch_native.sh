#!/usr/bin/env bash
# 把 proot-native artifact 的产物放进 Android jniLibs（改名 lib*.so）。
#
# 【在 CI 里怎么用】
#   build-android job 先 download-artifact（name: proot-native，path: /tmp/pn）
#   再跑本脚本。本地跑：先手动解 artifact zip 到 /tmp/pn。
#
# 【产物 → jniLibs 映射（改名满足 jniLibs 的 lib*.so 命名）】
#   proot-arm64            -> android/app/src/main/jniLibs/arm64-v8a/libproot.so
#   proot-arm32            -> android/app/src/main/jniLibs/armeabi-v7a/libproot.so
#   proot-x64              -> android/app/src/main/jniLibs/x86_64/libproot.so
#   libshxpty-arm64.so     -> android/app/src/main/jniLibs/arm64-v8a/libshxpty.so
#   libshxpty-arm32.so     -> android/app/src/main/jniLibs/armeabi-v7a/libshxpty.so
#   libshxpty-x64.so       -> android/app/src/main/jniLibs/x86_64/libshxpty.so
#
# 【为什么进 jniLibs 而不是 assets】（照一代方案，主人 2026-12-03 定案）
#   · --split-per-abi 自动按架构切分：每 APK 只带自己 ABI 的 so
#     （assets 方案每包带全部 6 文件，+2.9MB 垃圾）
#   · nativeLibraryDir 系统保证可 exec（assets 要部署+chmod 碰 noexec 运气）
#   · proot 全静态（NEEDED=0），不需要 libtalloc
set -euo pipefail

PN_DIR="${1:-/tmp/pn}"
JL="android/app/src/main/jniLibs"
mkdir -p "$JL/arm64-v8a" "$JL/armeabi-v7a" "$JL/x86_64"

copy() { # src dst
  if [ -f "$PN_DIR/$1" ]; then
    cp "$PN_DIR/$1" "$2"
    echo "ok: $2 ($(stat -c%s "$2") B)"
  else
    echo "WARN: $PN_DIR/$1 不存在，跳过（保留仓库入仓版）"
  fi
}

copy proot-arm64        "$JL/arm64-v8a/libproot.so"
copy libshxpty-arm64.so "$JL/arm64-v8a/libshxpty.so"
copy proot-arm32        "$JL/armeabi-v7a/libproot.so"
copy libshxpty-arm32.so "$JL/armeabi-v7a/libshxpty.so"
copy proot-x64          "$JL/x86_64/libproot.so"
copy libshxpty-x64.so   "$JL/x86_64/libshxpty.so"

# 【PROOT_UNBUNDLE_LOADER：独立 loader 必须一起打进去】
#   2026-12-05 改成不内嵌 loader —— 内嵌要过 OBJIFY（objcopy 把裸二进制
#   转成 .o），而 GNU/LLVM 两套 objcopy 的格式名不通用，三种组合全失败：
#     llvm-objcopy + llvm-objdump → architecture UNKNOWN
#     llvm-objcopy + GNU  objdump → invalid output format 'elf64-little'
#     GNU  objcopy + GNU  objdump → 宿主版不认 arm64
#   （真机后果：Could not find a PHDR → vpid 1 SIGSEGV）
#   所以改走 PROOT_UNBUNDLE_LOADER，loader 变成独立文件，
#   运行时由 init-sandbox.sh 的 PROOT_LOADER 环境变量指向它。
#   ⚠ 命名必须 lib*.so 才能进 jniLibs：
#     loader   → libprootloader.so
#     loader32 → libprootloader32.so
copy_loader() { # srcFile dst
  if [ -f "$PN_DIR/$1" ]; then
    cp "$PN_DIR/$1" "$2"
    echo "ok: $2 ($(stat -c%s "$2") B)"
  else
    echo "WARN: $PN_DIR/$1 不存在（loader 未产出，终端可能无法启动）"
  fi
}
copy_loader "loader-arm64/loader"   "$JL/arm64-v8a/libprootloader.so"
copy_loader "loader-arm64/loader32" "$JL/arm64-v8a/libprootloader32.so"
copy_loader "loader-arm32/loader"   "$JL/armeabi-v7a/libprootloader.so"
copy_loader "loader-x64/loader"     "$JL/x86_64/libprootloader.so"

# 【2026-12-08 Rust Markdown 解析器】
#   rust_markdown job 编出的 libmarkdown_parser-<abi>.so 改名进 jniLibs。
#   artifact 缺失时跳过（Dart 侧自动 fallback 到 md_parser.dart，不阻塞构建）。
copy_md() { # srcFile dst
  if [ -f "$PN_DIR/$1" ]; then
    cp "$PN_DIR/$1" "$2"
    echo "ok: $2 ($(stat -c%s "$2") B)"
  else
    echo "WARN: $PN_DIR/$1 不存在（Markdown Rust 解析器缺失，Dart 走 fallback）"
  fi
}
copy_md libmarkdown_parser-arm64-v8a.so   "$JL/arm64-v8a/libmarkdown_parser.so"
copy_md libmarkdown_parser-armeabi-v7a.so "$JL/armeabi-v7a/libmarkdown_parser.so"
copy_md libmarkdown_parser-x86_64.so      "$JL/x86_64/libmarkdown_parser.so"

# 【2026-12-14 Rust 设备互联核心】
#   rust_device_link job 编出的 libdevice_link-<abi>.so 改名进 jniLibs。
#   artifact 缺失时跳过（Dart 侧 device_link_ffi 返回 null，UI 显示不可用）。
copy_dl() { # srcFile dst
  if [ -f "$PN_DIR/$1" ]; then
    cp "$PN_DIR/$1" "$2"
    echo "ok: $2 ($(stat -c%s "$2") B)"
  else
    echo "WARN: $PN_DIR/$1 不存在（设备互联 Rust 核心缺失）"
  fi
}
copy_dl libdevice_link-arm64-v8a.so   "$JL/arm64-v8a/libdevice_link.so"
copy_dl libdevice_link-armeabi-v7a.so "$JL/armeabi-v7a/libdevice_link.so"
copy_dl libdevice_link-x86_64.so      "$JL/x86_64/libdevice_link.so"

# 【2026-12-27 Rust 我的应用隔离目录核心】Android 专属 .so，桌面包不打进。
copy_myapp() {
  if [ -f "$PN_DIR/$1" ]; then
    cp "$PN_DIR/$1" "$2"
    echo "ok: $2 ($(stat -c%s "$2") B)"
  else
    echo "WARN: $PN_DIR/$1 不存在（我的应用隔离目录 Rust 核心缺失，Dart 走兜底）"
  fi
}
copy_myapp libmy_app_sandbox-arm64-v8a.so   "$JL/arm64-v8a/libmy_app_sandbox.so"
copy_myapp libmy_app_sandbox-armeabi-v7a.so "$JL/armeabi-v7a/libmy_app_sandbox.so"
copy_myapp libmy_app_sandbox-x86_64.so      "$JL/x86_64/libmy_app_sandbox.so"

# 【2026-12-31 Rust PPT 全动画引擎】
#   rust_ppt_engine job 编出的 libppt_engine-<abi>.so 改名进 jniLibs。
#   artifact 缺失时跳过（AnimBridge FFI 打不开自动降级纯 Dart 采样，动画照演）。
copy_ppt() { # srcFile dst
  if [ -f "$PN_DIR/$1" ]; then
    cp "$PN_DIR/$1" "$2"
    echo "ok: $2 ($(stat -c%s "$2") B)"
  else
    echo "WARN: $PN_DIR/$1 不存在（PPT 动画引擎缺失，Dart 走兜底采样器）"
  fi
}
copy_ppt libppt_engine-arm64-v8a.so   "$JL/arm64-v8a/libppt_engine.so"
copy_ppt libppt_engine-armeabi-v7a.so "$JL/armeabi-v7a/libppt_engine.so"
copy_ppt libppt_engine-x86_64.so      "$JL/x86_64/libppt_engine.so"

# 【硬断言】三架构 libproot.so 必须齐（入仓版兜底，artifact 缺失会保留仓库版本）
for d in arm64-v8a armeabi-v7a x86_64; do
  if [ ! -f "$JL/$d/libproot.so" ]; then
    echo "::error::jniLibs/$d/libproot.so 缺失，$d 分包终端将无法运行"
    exit 1
  fi
done

echo "✅ jniLibs 就绪（arm64-v8a / armeabi-v7a / x86_64 三架构，libproot + libshxpty）"