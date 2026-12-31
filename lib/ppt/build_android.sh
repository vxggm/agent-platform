#!/usr/bin/env bash
# ppt_engine 三 ABI 构建（照 rust-markdown/build_android.sh 惯例：NDK bionic）。
# 产物 → lib/ppt/out/libppt_engine-{arm64-v8a,armeabi-v7a,x86_64}.so + SHA256SUMS
# 依赖环境变量 ANDROID_NDK_HOME（CI 已设；本地跑先 export）。
set -euo pipefail

NDK="${ANDROID_NDK_HOME:-${NDK:-$HOME/Android/ndk-r27c}}"
if [ ! -d "$NDK/toolchains/llvm/prebuilt" ]; then
  echo "⚠ 未找到 NDK（$NDK），先 export ANDROID_NDK_HOME=..." >&2
  exit 1
fi
BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/rust/ppt_engine"
OUT="$HERE/out"
mkdir -p "$OUT"

build() {
  local target="$1" out="$2"
  # 【64 位下限安卓 7 = API 24】NDK r27c 的 clang 必须
  #   带 API 级后缀：aarch64-linux-android24-clang（24 由这里拼上）。
  #   裸 ${target}-clang 不存在（run 52963744039 实测 linker not found）。
  echo "== $target → libppt_engine-$out.so (API 24)"
  (cd "$SRC" && \
    CC="$BIN/${target}24-clang" \
    AR="$BIN/llvm-ar" \
    cargo build --release --target "$target" \
      --config "target.$target.linker=\"$BIN/${target}24-clang\"")
  cp "$SRC/target/$target/release/libppt_engine.so" "$OUT/libppt_engine-$out.so"
}

# 【NDK r27c 目标名规则】aarch64-linux-android30-clang / armv7a-linux-androideabi30-clang /
#   x86_64-linux-android30-clang —— target 串自带 API 级别后缀。
build aarch64-linux-android arm64-v8a
build armv7a-linux-androideabi armeabi-v7a
build x86_64-linux-android x86_64

( cd "$OUT" && sha256sum libppt_engine-*.so > SHA256SUMS )
echo "✅ libppt_engine 三 ABI 完成："
ls -la "$OUT"/libppt_engine-*.so