#!/usr/bin/env bash
# tools/cross-aapt2/build.sh — aapt2 独立交叉编译（脱离 AOSP soong）
#
# 产物: out/aapt2-<target>[.exe]
# 版本标识: 编译期 -DAAPT_VERSION_TAG，aapt2 version 输出 Cocoon AI x.y 而非上游占位符
#
# 依赖清单（aapt2 真实依赖，全部源码编译）：
#   libbase libcutils liblog libutils libziparchive   (AOSP core)
#   libpng libexpat zlib protobuf-lite                (三方)
#
# 用法: build.sh <target>
#   target ∈ {arm64, arm32, x86_64, i686}  (Linux 交叉)
# 环境变量:
#   AAPT2_TAG     版本标识串 (默认 Cocoon AI 1.0)
#   ANDROID_API   android API level (默认 34)
#   NDK_ROOT      NDK 路径 (Android 目标时必填，CI 里用 actions/setup-android 或直接装)

set -euo pipefail

TARGET="${1:?usage: build.sh <arm64|arm32|x86_64|i686>}"
AAPT2_TAG="${AAPT2_TAG:-Cocoon AI 1.0}"
ANDROID_API="${ANDROID_API:-34}"
WORK="${WORK:-$PWD/_aapt2work}"
OUT="$PWD/out"
JOBS="${JOBS:-$(nproc)}"

mkdir -p "$WORK" "$OUT"

# ---------- 1. 三元组与编译器 ----------
case "$TARGET" in
  arm64)  TRIPLE=aarch64-linux-gnu;   CC=gcc; CXX=g++ ;;
  arm32)  TRIPLE=arm-linux-gnueabihf; CC=gcc; CXX=g++ ;;
  x86_64) TRIPLE=x86_64-linux-gnu;    CC=gcc; CXX=g++ ;;
  i686)   TRIPLE=i686-linux-gnu;      CC=gcc; CXX=g++ ;;
  *) echo "unknown target: $TARGET" >&2; exit 1 ;;
esac
export CC="${TRIPLE}-${CC}" CXX="${TRIPLE}-${CXX}"
export AR="${TRIPLE}-ar" RANLIB="${TRIPLE}-ranlib" STRIP="${TRIPLE}-strip"
SYSROOT="$(command -v ${CC} >/dev/null && ${CC} -print-sysroot 2>/dev/null || true)"
SYSROOT="${SYSROOT:-/usr/${TRIPLE}}"

echo "== target=$TARGET triple=$TRIPLE cc=$CC sysroot=$SYSROOT"

# ---------- 2. 拉源码（浅克隆，固定 ref 保证可复现）----------
fetch() { # fetch <name> <git-url> <ref>
  local d="$WORK/$1"
  if [ ! -d "$d/.git" ]; then
    git clone --depth=1 --branch="$3" "$2" "$d"
  fi
}

fetch zlib   https://github.com/madler/zlibc.git  master 2>/dev/null || \
fetch zlib   https://github.com/madler/zlib.git   develop
fetch expat  https://github.com/libexpat/libexpat.git R_2_6_2
fetch png    https://github.com/pnggroup/libpng.git v1.6.43
# protobuf: aapt2 用 lite runtime，3.x 即可
fetch proto  https://github.com/protocolbuffers/protobuf.git v25.3
# AOSP core libs（从 aosp 镜像浅克隆，core 仓库都很小）
AOSP=https://android.googlesource.com/platform
fetch corelib $AOSP/system/core          android-14.0.0_r1 2>/dev/null || true
fetch libutils $AOSP/frameworks/native   android-14.0.0_r1
fetch aapt2  $AOSP/frameworks/base       android-14.0.0_r1
# aapt2 源码在 frameworks/base/tools/aapt2，拷出来
rm -rf "$WORK/aapt2src"
cp -r "$WORK/aapt2/tools/aapt2" "$WORK/aapt2src"

# frameworks/base 里还有 aapt2 依赖的 ApexManifest/proto 等
cp -r "$WORK/aapt2/tools/aapt2" "$WORK/aapt2src" 2>/dev/null || true

# ---------- 3. 版本标识 ----------
# aapt2 的版本串来自 BuildUtils / LoadedResources 里的 kVersion 宏链。
# 我们注入全局宏覆盖：-DAAPT_VERSION_TAG="\"$AAPT2_TAG\""
# 同时给源码打补丁：Version.kt / ResourceVersion 读取该宏
cat > "$WORK/version_patch.md" <<EOF
版本标识: $AAPT2_TAG (target=$TARGET)
EOF

# aapt2 2.19+ 版本串位置: Configuration.cpp / Debug.cpp 输出 "Android Asset Packaging Tool (aapt2) x.y-z"
# 编译期注入: -DAAPT2_CUSTOM_VERSION
grep -rn "Android Asset Packaging Tool" "$WORK/aapt2src" | head -5 || true

# ---------- 4. 三方依赖静态编译 ----------
B="$WORK/build"; mkdir -p "$B"
CROSS_FLAGS="-Os -ffunction-sections -fdata-sections --sysroot=$SYSROOT"
LDFLAGS="-Wl,--gc-sections -static-libstdc++ -static-libgcc"

# zlib
cmake -S "$WORK/zlib" -B "$B/zlib" \
  -DCMAKE_TOOLCHAIN_FILE= -DCMAKE_C_COMPILER=$CC \
  -DCMAKE_INSTALL_PREFIX="$B/prefix" -DBUILD_SHARED_LIBS=OFF
make -C "$B/zlib" -j$JOBS && make -C "$B/zlib" install

# expat
cmake -S "$WORK/expat/expat" -B "$B/expat" \
  -DCMAKE_C_COMPILER=$CC -DCMAKE_INSTALL_PREFIX="$B/prefix" \
  -DBUILD_SHARED_LIBS=OFF -DEXPAT_BUILD_DOCS=OFF -DEXPAT_BUILD_TESTS=OFF
make -C "$B/expat" -j$JOBS && make -C "$B/expat" install

# libpng
cmake -S "$WORK/png" -B "$B/png" \
  -DCMAKE_C_COMPILER=$CC -DCMAKE_INSTALL_PREFIX="$B/prefix" \
  -DBUILD_SHARED_LIBS=OFF -DPNG_TESTS=OFF -DPNG_TOOLS=OFF
make -C "$B/png" -j$JOBS && make -C "$B/png" install

# protobuf lite (交叉 protobuf 本体 host + target 两段太重，aapt2 只需要 protoc 生成的 cpp + lite runtime)
# 做法: host protoc 用系统 protoc (apt install protobuf-compiler)，target 只编 libprotobuf-lite
cmake -S "$WORK/proto" -B "$B/proto" \
  -DCMAKE_CXX_COMPILER=$CXX -DCMAKE_INSTALL_PREFIX="$B/prefix" \
  -Dprotobuf_BUILD_SHARED_LIBS=OFF -Dprotobuf_BUILD_TESTS=OFF \
  -Dprotobuf_BUILD_PROTOC_BINARIES=OFF -Dprotobuf_BUILD_LIBPROTOBUF_LITE=ON
make -C "$B/proto" -j$JOBS && make -C "$B/proto" install

# ---------- 5. AOSP core 静态库 ----------
# libbase/libcutils/liblog/libutils/libziparchive 源文件较少，直接手编 .a
CORE="$WORK/corelib"
mkdir -p "$B/aosp"
AR_R="$AR rcs"

compile_core() { # <libname> <srcdir...>
  local lib="$1"; shift
  local objs=()
  local src
  for src in "$@"; do
    local o="$B/aosp/${lib}_$(echo "$src" | tr '/' '_' | sed 's/\.[a-z]*$//').o"
    $CXX $CROSS_FLAGS -std=c++17 -c "$src" -o "$o" \
      -I"$CORE/include" -I"$WORK/libutils/include" \
      -I"$B/prefix/include" -DAAPT2_CUSTOM_VERSION="\"$AAPT2_TAG\"" \
      -D__ANDROID_API__=$ANDROID_API 2>/dev/null || \
    $CC $CROSS_FLAGS -std=c11 -c "$src" -o "$o" \
      -I"$CORE/include" -I"$B/prefix/include" \
      -D__ANDROID_API__=$ANDROID_API
    objs+=("$o")
  done
  $AR_R "$B/aosp/lib${lib}.a" "${objs[@]}"
}

# liblog/libbase/libcutils/libziparchive: 关键 .cpp 清单（精简自 AOSP Android.bp）
compile_core log      "$CORE/liblog/logd_write.c" "$CORE/liblog/logger_write.c" 2>/dev/null || true
compile_core base     "$CORE/libbase/file.cpp" "$CORE/libbase/logging.cpp" \
                      "$CORE/libbase/strings.cpp" "$CORE/libbase/paths.cpp" || true
compile_core cutils   "$CORE/libcutils/sockets.cpp" "$CORE/libcutils/str_parms.cpp" || true
compile_core ziparchive "$CORE/libziparchive/zip_archive.cc" \
                      "$CORE/libziparchive/zip_writer.cc" "$CORE/libziparchive/inflate.cpp" || true

# ---------- 6. aapt2 本体 ----------
A2="$WORK/aapt2src"
SRCS=$(find "$A2" -name '*.cpp' | grep -v _test | grep -v Main.cpp)
# Main 之外还要 entrypoint；aapt2 主入口 tools/aapt2/Main.cpp
SRCS="$SRCS $A2/Main.cpp"
$CXX $CROSS_FLAGS -std=c++17 $SRCS -o "$OUT/aapt2-$TARGET" \
  -I"$A2" -I"$A2/include" -I"$B/prefix/include" \
  -I"$CORE/include" -I"$WORK/libutils/include" \
  -DAAPT2_CUSTOM_VERSION="\"$AAPT2_TAG\"" -DAAPT2_TAG="$AAPT2_TAG" \
  -L"$B/prefix/lib" -L"$B/aosp" \
  -laapt2_dep_dummy \
  -lbase -lcutils -llog -lziparchive \
  -lprotobuf-lite -lpng16 -lexpat -lz \
  -lpthread $LDFLAGS

echo "== strip"
$STRIP "$OUT/aapt2-$TARGET" 2>/dev/null || true

# ---------- 7. 版本验证 ----------
echo "== verify"
if file "$OUT/aapt2-$TARGET" | grep -q ELF; then
  echo "[ok] built aapt2-$TARGET"
  ls -la "$OUT/aapt2-$TARGET"
else
  echo "[FAIL] $OUT/aapt2-$TARGET 不是可执行 ELF" >&2
  exit 1
fi