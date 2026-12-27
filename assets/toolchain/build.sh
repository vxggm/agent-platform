#!/system/bin/sh
# ============================================================
# Cocoon AI 共享工具链默认编译驱动（只读模板，AI 请复制到工作区改写）
# ============================================================
# 【用法】
#   1. 复制到工作区：cp /toolchain/build.sh <workspace>/.ide-build.sh
#   2. 用 ide_edit_file 改写本文件，指定任意工具绝对路径与调用方式
#   3. IDE 点「完整预览」/「打包 APK」时优先执行工作区 .ide-build.sh
#
# 【输出约定】
#   dex 预览成功必须打印：IDE_DEX_OK: <classes.dex 绝对路径>
#   APK 打包成功必须打印：IDE_APK_OK: <app-debug.apk 绝对路径>
#   失败打印：IDE_ERROR: <原因>（或编译器 file:line 行）
#   所有 stdout/stderr 实时流式进入 IDE 日志面板。
#
# 【参数】
#   $1 = mode，dex 或 apk
#   $2 = 工作区根目录绝对路径
#   $3 = 工具链根目录绝对路径（容器内 /toolchain）
#   $4 = java 可执行路径（默认 java）
# ============================================================
set -u
MODE="${1:-dex}"
ROOT="${2:-$PWD}"
TC="${3:-/toolchain}"
JAVA="${4:-java}"

cd "$ROOT" || { echo "IDE_ERROR: 无法进入工作区 $ROOT" >&2; exit 1; }
BUILD="$ROOT/.ide-build"
mkdir -p "$BUILD/classes" "$BUILD/dex-preview" "$BUILD/apk"
[ -f "$BUILD/debug.keystore" ] || cp "$TC/debug.keystore" "$BUILD/debug.keystore" 2>/dev/null || true

# 收集所有 .java 源文件
find "$ROOT/src" "$ROOT/gen" "$BUILD/gen" -name '*.java' 2>/dev/null > "$BUILD/sources.txt"
if [ ! -s "$BUILD/sources.txt" ]; then
  find "$ROOT" -name '*.java' -not -path "$BUILD/*" 2>/dev/null > "$BUILD/sources.txt"
fi
if [ ! -s "$BUILD/sources.txt" ]; then
  echo "IDE_ERROR: 工作区没有 .java 源文件" >&2
  exit 11
fi

echo "[build] 1) Java 编译（ecj）..."
rm -rf "$BUILD/classes"; mkdir -p "$BUILD/classes"
"$JAVA" -jar "$TC/ecj.jar" -source 1.8 -target 1.8 -encoding UTF-8 \
  -cp "$TC/android.jar" -d "$BUILD/classes" @"$BUILD/sources.txt" \
  || { echo "IDE_ERROR: Java 编译失败" >&2; exit 12; }

echo "[build] 2) 转 DEX（d8）..."
find "$BUILD/classes" -name '*.class' > "$BUILD/classes.txt"
rm -rf "$BUILD/dex-preview"; mkdir -p "$BUILD/dex-preview"
"$JAVA" -cp "$TC/d8.jar" com.android.tools.r8.D8 --release --lib "$TC/android.jar" \
  --output "$BUILD/dex-preview" @"$BUILD/classes.txt" \
  || { echo "IDE_ERROR: d8 转换失败" >&2; exit 13; }

if [ "$MODE" = "dex" ]; then
  echo "IDE_DEX_OK: $BUILD/dex-preview/classes.dex"
  exit 0
fi

# MODE = apk：aapt2 资源编译 + link + zip + apksigner
echo "[build] 3) 资源编译（aapt2）..."
MANIFEST="$ROOT/AndroidManifest.xml"
[ -f "$MANIFEST" ] || MANIFEST="$ROOT/app/src/main/AndroidManifest.xml"
[ -f "$MANIFEST" ] || MANIFEST="$ROOT/src/main/AndroidManifest.xml"
RES="$ROOT/res"
[ -d "$RES" ] || RES="$ROOT/app/src/main/res"
[ -d "$RES" ] || RES="$ROOT/src/main/res"
rm -rf "$BUILD/res-compiled"; mkdir -p "$BUILD/res-compiled"
if [ -d "$RES" ]; then
  "$TC/aapt2" compile --dir "$RES" -o "$BUILD/res-compiled/res.zip" \
    || { echo "IDE_ERROR: aapt2 compile 失败" >&2; exit 14; }
fi
echo "[build] 4) 资源链接（aapt2 link）..."
if [ -d "$RES" ]; then
  "$TC/aapt2" link -o "$BUILD/apk/resources.ap_" -I "$TC/android.jar" \
    --manifest "$MANIFEST" --java "$BUILD/gen" --auto-add-overlay "$BUILD/res-compiled/res.zip" \
    || { echo "IDE_ERROR: aapt2 link 失败" >&2; exit 15; }
else
  "$TC/aapt2" link -o "$BUILD/apk/resources.ap_" -I "$TC/android.jar" \
    --manifest "$MANIFEST" --java "$BUILD/gen" \
    || { echo "IDE_ERROR: aapt2 link 失败" >&2; exit 15; }
fi
echo "[build] 5) 打包 + 签名..."
cp "$BUILD/apk/resources.ap_" "$BUILD/apk/unsigned.apk"
"$JAVA" -jar "$TC/apksigner.jar" sign \
  --ks "$BUILD/debug.keystore" --ks-pass pass:android "$BUILD/apk/unsigned.apk" \
  || "$JAVA" -cp "$TC/apksigner.jar" com.android.apksigner.ApkSignerTool sign \
  --ks "$BUILD/debug.keystore" --ks-pass pass:android "$BUILD/apk/unsigned.apk" \
  || { echo "IDE_ERROR: APK 签名失败" >&2; exit 16; }
cp "$BUILD/apk/unsigned.apk" "$ROOT/app-debug.apk"
echo "IDE_APK_OK: $ROOT/app-debug.apk"
