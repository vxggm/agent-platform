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
  local rt="$1" ndk="$2" out="$3"
  # 【两套名字不能混】cargo target triple 与 NDK clang 前缀不同：
  #   rust: armv7-linux-androideabi（armv7 后无 a）
  #   ndk:  armv7a-linux-androideabi（clang 前缀带 a）
  #   【64 位下限安卓 7 = API 24】clang 必须带 24 后缀，裸名不存在
  #   （run 52963744039 linker not found / 52966541463 target spec 找不到）。
  echo "== $rt → libppt_engine-$out.so (API 24)"
  (cd "$SRC" && \
    CC="$BIN/${ndk}24-clang" \
    AR="$BIN/llvm-ar" \
    cargo build --release --target "$rt" \
      --config "target.$rt.linker=\"$BIN/${ndk}24-clang\"")
  cp "$SRC/target/$rt/release/libppt_engine.so" "$OUT/libppt_engine-$out.so"
}

build aarch64-linux-android aarch64-linux-android arm64-v8a
build armv7-linux-androideabi armv7a-linux-androideabi armeabi-v7a
build x86_64-linux-android x86_64-linux-android x86_64

( cd "$OUT" && sha256sum libppt_engine-*.so > SHA256SUMS )
echo "✅ libppt_engine 三 ABI 完成："
ls -la "$OUT"/libppt_engine-*.so