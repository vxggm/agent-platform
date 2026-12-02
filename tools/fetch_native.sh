#!/usr/bin/env bash
# 把 proot-native artifact 的产物放进 Android assets。
#
# 【在 CI 里怎么用】
#   build-android job 先 download-artifact（name: proot-native，path: /tmp/pn）
#   再跑本脚本。本地跑：先手动解 artifact zip 到 /tmp/pn。
#
# 【产物 → assets 映射】
#   proot-arm64            -> android/app/src/main/assets/native/proot-arm64
#   proot-arm32            -> android/app/src/main/assets/native/proot-arm32
#   proot-x64              -> android/app/src/main/assets/native/proot-x64
#   libshxpty-arm64.so     -> android/app/src/main/assets/native/libshxpty-arm64.so
#   libshxpty-arm32.so     -> android/app/src/main/assets/native/libshxpty-arm32.so
#   libshxpty-x64.so       -> android/app/src/main/assets/native/libshxpty-x64.so
#
# 【为什么 proot-x64 现在也要进 Android assets】
#   以前不放进来的理由是「Android 真机没有 x86_64 用户态，塞进去白占体积」。
#   但主人要求 Android 出 x86_64 分包（模拟器 / x86 平板 / 骁龙本上的
#   Android 子系统都要能跑终端）。x86_64 分包里如果只有 arm 的 proot，
#   一执行就是 Exec format error —— 有终端按钮但点了必崩，比不给更糟。
#
#   【体积说明】--split-per-abi 之后每个 APK 只带自己 ABI 的 lib*.so，
#   但 assets/ 是三个分包共享的同一份目录，所以三个 proot 二进制
#   （各约 1.6MB）会同时出现在三个 APK 里。这是已知代价，
#   换来的是「任何一个分包都能在自己架构上真的跑起来」。
set -euo pipefail

PN_DIR="${1:-/tmp/pn}"
ASSETS="android/app/src/main/assets/native"
mkdir -p "$ASSETS"

for f in proot-arm64 proot-arm32 proot-x64 \
         libshxpty-arm64.so libshxpty-arm32.so libshxpty-x64.so; do
  if [ -f "$PN_DIR/$f" ]; then
    cp "$PN_DIR/$f" "$ASSETS/$f"
    echo "ok: $f ($(stat -c%s "$ASSETS/$f") B)"
  else
    echo "WARN: $PN_DIR/$f 不存在，跳过（该 ABI 无产物）"
  fi
done

if [ ! -f "$ASSETS/proot-arm64" ]; then
  echo "::error::proot-arm64 缺失，Android 主架构没有可用的 proot"
  exit 1
fi

# 【硬断言：x86_64 必须存在】
#   x86_64 分包是主人点名要的产物。缺 proot-x64 时那个包能装上、
#   但一开终端就 Exec format error，属于「静默降级」，必须在 CI 里拦死。
if [ ! -f "$ASSETS/proot-x64" ]; then
  echo "::error::proot-x64 缺失，x86_64 分包的终端将无法运行"
  exit 1
fi

echo "✅ native assets 就绪（arm64 / arm32 / x64 三架构，供 3 个分包共用）"