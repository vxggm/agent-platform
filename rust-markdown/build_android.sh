#!/bin/bash
# 交叉编译 markdown_parser 成 Android 3 ABI 的 .so。
# 本地需 NDK r27c（/opt/ndk/android-ndk-r27c）+ rustup target。
# CI 里由 workflow 的 rust_markdown job 调本脚本。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
export PATH="/root/.cargo/bin:$PATH"

NDK="${ANDROID_NDK_HOME:-/opt/ndk/android-ndk-r27c}"
if [ ! -d "$NDK" ]; then
  echo "NDK 不存在: $NDK"; exit 1
fi
NKBIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"

# 安装 rust 交叉 target（幂等）
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android 2>/dev/null || true

# 生成 NDK 独立 sysroot 链接器配置：用 .cargo/config.toml 指向 clang wrapper
mkdir -p "$ROOT/.cargo"
cat > "$ROOT/.cargo/config.toml" <<EOF
[target.aarch64-linux-android]
linker = "$NKBIN/aarch64-linux-android24-clang"
[target.armv7-linux-androideabi]
linker = "$NKBIN/armv7a-linux-androideabi24-clang"
[target.x86_64-linux-android]
linker = "$NKBIN/x86_64-linux-android24-clang"
EOF

# CI (ubuntu-latest) 用 crate 内默认 target 目录即可（普通 FS，可写可执行）。
# ⚠ 本地 arm64 宿主跑不了 NDK 的 x86_64 clang，本地本来就不编，
#   只在 CI 用；若真要在 /sdcard(noexec) 上编须显式 CARGO_TARGET_DIR=/root/xxx。
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"

OUT="$ROOT/out"
mkdir -p "$OUT"

for spec in "aarch64-linux-android:arm64-v8a" "armv7-linux-androideabi:armeabi-v7a" "x86_64-linux-android:x86_64"; do
  target="${spec%%:*}"
  abi="${spec##*:}"
  echo "=== build $target ($abi) ==="
  ( cd "$ROOT" && cargo build --release --target "$target" )
  src="$CARGO_TARGET_DIR/$target/release/libmarkdown_parser.so"
  cp "$src" "$OUT/libmarkdown_parser-$abi.so"
  ls -la "$OUT/libmarkdown_parser-$abi.so"
done

echo "=== SHA256SUMS ==="
( cd "$OUT" && sha256sum libmarkdown_parser-*.so > SHA256SUMS && cat SHA256SUMS )
echo "DONE: $OUT"