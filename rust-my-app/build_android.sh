#!/bin/bash
# 交叉编译 my_app_sandbox 成 Android 3 ABI 的 .so（Android 专属，桌面不打进）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
export PATH="/root/.cargo/bin:$PATH"

NDK="${ANDROID_NDK_HOME:-/opt/ndk/android-ndk-r27c}"
if [ ! -d "$NDK" ]; then
  echo "NDK 不存在: $NDK"; exit 1
fi
NKBIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"

rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android 2>/dev/null || true

mkdir -p "$ROOT/.cargo"
cat > "$ROOT/.cargo/config.toml" <<EOF
[target.aarch64-linux-android]
linker = "$NKBIN/aarch64-linux-android24-clang"
[target.armv7-linux-androideabi]
linker = "$NKBIN/armv7a-linux-androideabi24-clang"
[target.x86_64-linux-android]
linker = "$NKBIN/x86_64-linux-android24-clang"
EOF

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
OUT="$ROOT/out"
mkdir -p "$OUT"

for spec in "aarch64-linux-android:arm64-v8a" "armv7-linux-androideabi:armeabi-v7a" "x86_64-linux-android:x86_64"; do
  target="${spec%%:*}"
  abi="${spec##*:}"
  echo "=== build $target ($abi) ==="
  ( cd "$ROOT" && cargo build --release --target "$target" )
  src="$CARGO_TARGET_DIR/$target/release/libmy_app_sandbox.so"
  cp "$src" "$OUT/libmy_app_sandbox-$abi.so"
  ls -la "$OUT/libmy_app_sandbox-$abi.so"
done

( cd "$OUT" && sha256sum libmy_app_sandbox-*.so > SHA256SUMS && cat SHA256SUMS )
echo "DONE: $OUT"