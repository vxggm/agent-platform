#!/bin/bash
# ============================================================
# Cocoon AI OS 1.0 —— rootfs 构建脚本
# 用法：sudo ./build-rootfs.sh <android_abi>
#   android_abi ∈ arm64-v8a | armeabi-v7a | x86_64 | x86
#
# 产物：out/cocoon-1.0-<abi>.tar.xz + .json
#
# 【为什么要按 ABI 分别构建】
#   proot 是纯用户态 ELF 解释执行，rootfs 里的 /bin/sh 必须是
#   与宿主 CPU 同架构的机器码。arm64 手机上跑 armhf rootfs 会
#   Exec format error；x86 模拟器跑 arm64 rootfs 同理。
#   所以每个 APK 分包各自要下载对应架构的 rootfs。
# ============================================================
set -euo pipefail

ABI="${1:-}"
if [ -z "$ABI" ]; then
  echo "用法: sudo $0 <arm64-v8a|armeabi-v7a|x86_64|x86>" >&2
  exit 1
fi

# Android ABI → Debian 架构名 映射
case "$ABI" in
  arm64-v8a)   DEB_ARCH=arm64 ;  QEMU=qemu-aarch64-static ;  SUFFIX=arm64 ;;
  armeabi-v7a) DEB_ARCH=armhf ;  QEMU=qemu-arm-static     ;  SUFFIX=armhf ;;
  x86_64)      DEB_ARCH=amd64 ;  QEMU=""                  ;  SUFFIX=x86_64 ;;
  x86)         DEB_ARCH=i386  ;  QEMU=qemu-i386-static    ;  SUFFIX=x86 ;;
  *) echo "不支持的 ABI: $ABI" >&2 ; exit 1 ;;
esac

OS_NAME="Cocoon AI OS"
OS_VERSION="1.0"
MIRROR="${MIRROR:-https://deb.debian.org/debian}"
SUITE="${SUITE:-trixie}"
ROOTFS=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# ⚠ OUT / ROOTFS 必须锚定到脚本所在目录，不能用相对路径
#   （2026-12-02 CI 实测：CI 在 repo 根跑脚本，产物落 ./out/，
#    而校验步骤去 tools/cocoon-os/out/ 找 → "产物不存在"）
OUT="$SCRIPT_DIR/out"
ROOTFS="$SCRIPT_DIR/rootfs-$ABI"

echo "=========================================="
echo " Cocoon AI OS ${OS_VERSION}"
echo " ABI      : $ABI"
echo " Deb arch : $DEB_ARCH"
echo " Suite    : $SUITE"
echo "=========================================="

rm -rf "$ROOTFS"
mkdir -p "$OUT"

# ---------- 1. 第一阶段：拉取最小系统 ----------
echo "==> [1/7] debootstrap 第一阶段 ($DEB_ARCH)"
# --variant=minbase：只要 essential，不带 docs/man，体积最小
debootstrap \
  --arch="$DEB_ARCH" \
  --variant=minbase \
  --include=apt,ca-certificates,locales,bash,coreutils,dpkg,tar,gzip,xz-utils \
  "$SUITE" "$ROOTFS" "$MIRROR"

# ---------- 2. 第二阶段（跨架构必须先放 qemu） ----------
if [ -n "$QEMU" ]; then
  echo "==> [2/7] 跨架构：挂 $QEMU"
  if ! command -v "$QEMU" >/dev/null 2>&1; then
    echo "缺少 $QEMU，请先 apt-get install qemu-user-static binfmt-support" >&2
    exit 1
  fi
  cp "/usr/bin/$QEMU" "$ROOTFS/usr/bin/"
fi
if [ -f "$ROOTFS/debootstrap/debootstrap" ]; then
  echo "==> [2/7] debootstrap 第二阶段"
  chroot "$ROOTFS" "/debootstrap/debootstrap" --second-stage
fi

# ---------- 3. chroot 必备挂载 ----------
echo "==> [3/7] 准备 chroot 挂载点"
for d in proc sys dev dev/pts; do
  mkdir -p "$ROOTFS/$d"
done
mount --bind /proc     "$ROOTFS/proc"     2>/dev/null || true
mount --bind /sys      "$ROOTFS/sys"      2>/dev/null || true
mount --bind /dev      "$ROOTFS/dev"      2>/dev/null || true
mount --bind /dev/pts  "$ROOTFS/dev/pts"  2>/dev/null || true

cleanup() {
  for d in dev/pts dev sys proc; do
    umount -l "$ROOTFS/$d" 2>/dev/null || true
  done
}
trap cleanup EXIT

# ---------- 4. 开放化 + 改名 ----------
echo "==> [4/7] 注入脚本并执行"
cp "$SCRIPT_DIR/openup.sh"   "$ROOTFS/root/openup.sh"
cp "$SCRIPT_DIR/rebrand.sh"  "$ROOTFS/root/rebrand.sh"
chmod +x "$ROOTFS/root/openup.sh" "$ROOTFS/root/rebrand.sh"

# os-release 里写进真实架构
sed -i "s|COCOON_ARCH_PLACEHOLDER|COCOON_ARCH=${ABI}|" "$ROOTFS/root/rebrand.sh"

chroot "$ROOTFS" /bin/bash -c '
  set -e
  export DEBIAN_FRONTEND=noninteractive
  bash /root/openup.sh
  bash /root/rebrand.sh
'

# ---------- 5. 补装工具链 ----------
# 【设计原则（主人 2026-12-02）】
#   不删任何东西，压缩后才 100 多 MB，用户只下一次换来开箱即用。
#   但**只装真正缺的** —— debootstrap minbase + 上一轮已装的东西不重复列。
#
# 【上一轮已经装好的（不要再列，否则是噪音）】
#   python3 / python3.13 / python3-pip / pip3   ← usr/lib/python3.13 35MB 就是它
#   nodejs / npm                                ← usr/share/nodejs 71MB 就是它
#   build-essential / gcc / g++ / cc1 / cc1plus ← usr/libexec/gcc 90MB 就是它
#   curl wget git vim-tiny less unzip zip
#   file tree procps psmisc net-tools
#   openssh-client rsync nano sudo
#   tar xz-utils ca-certificates bash（debootstrap 自带）
#
# 【真正缺的（本节新增）】
echo "==> [5/7] 补装缺失工具链"
chroot "$ROOTFS" /bin/bash -c '
  set -e
  export DEBIAN_FRONTEND=noninteractive
  apt-get update

  # ---- Python 只补两个真正缺的 ----
  #   python3-dev   : 没有它 pip install 编 C 扩展报 Python.h not found
  #   python3-venv  : 没有它 python3 -m venv 报 ensurepip is not available
  #   （python3 解释器本体和 pip 上一轮已经有了，不重复）
  apt-get install -y --no-install-recommends \
    python3-dev python3-venv

  # ---- C/C++ 补齐构建系统（gcc/g++/make 已有）----
  apt-get install -y --no-install-recommends \
    cmake autoconf automake libtool gdb

  # ---- 开发库头文件（编 Python C 扩展 / 常见项目必备）----
  apt-get install -y --no-install-recommends \
    libssl-dev libffi-dev zlib1g-dev libbz2-dev \
    libreadline-dev libsqlite3-dev liblzma-dev \
    libncurses-dev libgdbm-dev libnss3-dev \
    libjpeg-dev libpng-dev libfreetype6-dev \
    libxml2-dev libxslt1-dev libyaml-dev

  # ---- 调试与监控 ----
  # 【必须容忍个别包不存在】2026-12-04 run#10 实测：
  #   Debian 13 trixie 已移除 ltrace，apt-get install 直接
  #     E: Unable to locate package ltrace
  #   退出码 100 → 整个 armhf 架构构建失败。
  #   这类「可选工具」缺一个不该让 141MB 的 rootfs 构建全废，
  #   所以逐个装 + 忽略失败；真装上了就有，装不上就算了。
  for pkg in strace ltrace lsof htop tmux screen; do
    apt-get install -y --no-install-recommends "$pkg" 2>/dev/null || \
      echo "    ⚠ 跳过 $pkg（当前 suite 无此包）"
  done

  # ---- 网络诊断 ----
  for pkg in netcat-openbsd dnsutils iputils-ping traceroute jq bc; do
    apt-get install -y --no-install-recommends "$pkg" 2>/dev/null || \
      echo "    ⚠ 跳过 $pkg"
  done

  # ---- 更多解压格式（zip/unzip 已有）----
  for pkg in p7zip-full unrar-free; do
    apt-get install -y --no-install-recommends "$pkg" 2>/dev/null || \
      echo "    ⚠ 跳过 $pkg"
  done

  # ---- 清理：只清 apt 缓存和纯文本文档 ----
  apt-get clean
  rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb
  rm -rf /usr/share/doc/* /usr/share/man/* /usr/share/info/* 2>/dev/null || true
  rm -rf /usr/share/locale/* 2>/dev/null || true
  mkdir -p /usr/share/locale
  rm -f /root/openup.sh /root/rebrand.sh
'

# ---------- 6. 收尾清理 ----------
echo "==> [6/7] 收尾清理"
rm -rf "$ROOTFS/debootstrap"
rm -f "$ROOTFS"/usr/bin/qemu-*-static 2>/dev/null || true
sed -i '/^deb-src/d' "$ROOTFS/etc/apt/sources.list" 2>/dev/null || true
chmod 4755 "$ROOTFS/usr/bin/sudo"   2>/dev/null || true
chmod 4755 "$ROOTFS/usr/bin/passwd" 2>/dev/null || true
chmod 1777 "$ROOTFS/tmp" "$ROOTFS/var/tmp" "$ROOTFS/dev/shm" 2>/dev/null || true

# ---- strip 瘦身（主人 2026-12-02：全部保留，只做无损 strip）----
# 【为什么 strip 是无损的】
#   ELF 里有两类东西：
#     ① 程序真正执行需要的：.text(代码) .data .rodata .dynamic
#     ② 只给调试器/链接器看的：.symtab(符号表) .debug_* 节
#   strip --strip-unneeded 只删 ②，程序运行完全不受影响。
#   但 .a 静态库的符号表是链接必需的 —— 所以 strip 要跳过 .a。
#
# 【为什么必须用交叉版】
#   aarch64-linux-gnu-strip 而不是宿主 strip：
#   宿主 strip 是 x86_64 版，对 aarch64 ELF 会「不认识 → 跳过」或误伤。
echo "==> [6.2/7] strip 瘦身（跳过 .a 静态库）"
STRIP_BIN=""
case "$DEB_ARCH" in
  arm64) STRIP_BIN=aarch64-linux-gnu-strip ;;
  armhf) STRIP_BIN=arm-linux-gnueabihf-strip ;;
  amd64) STRIP_BIN=strip ;;
  i386)  STRIP_BIN=i686-linux-gnu-strip ;;
esac
if command -v "$STRIP_BIN" >/dev/null 2>&1; then
  # 【du 必须容错，否则 set -e 直接杀脚本】
  #   2026-12-04 run#9 实测：此刻 $ROOTFS/proc 还挂着宿主 /proc，
  #   du 遍历到 proc/<pid>/fd/N 这类瞬时软链会报
  #     du: cannot access '.../proc/24092/task/24092/fd/4': No such file or directory
  #   退出码 1 → set -euo pipefail 当场终止，第 7 步打包根本没跑到。
  #   体积统计只是「看看瘦了多少」，失败不该影响构建。
  #   || echo 0 兜底：拿不到数字就当 0，绝不中断。
  BEFORE=$(du -sm "$ROOTFS" 2>/dev/null | cut -f1 || echo 0)
  BEFORE=${BEFORE:-0}
  # 只 strip ELF 可执行文件和共享库；.a 静态库必须跳过（链接需要符号表）
  # -maxdepth 跳过 proc/sys/dev 这些虚拟目录，从根上少踩瞬时文件
  find "$ROOTFS" -type f \
       \( -name '*.so' -o -name '*.so.*' -o -perm -u+x \) \
       ! -name '*.a' \
       ! -path "$ROOTFS/proc/*" \
       ! -path "$ROOTFS/sys/*" \
       ! -path "$ROOTFS/dev/*" \
       -print0 2>/dev/null \
    | xargs -0 -P 4 -n 30 "$STRIP_BIN" --strip-unneeded 2>/dev/null || true
  AFTER=$(du -sm "$ROOTFS" 2>/dev/null | cut -f1 || echo 0)
  AFTER=${AFTER:-0}
  echo "    strip: ${BEFORE}MB -> ${AFTER}MB"
else
  echo "    ⚠ 跳过 strip：找不到 $STRIP_BIN"
fi

# ⚠⚠⚠ 必须在打包前 umount（2026-12-02 CI 实测血泪坑）
#
# 第 3 步把宿主 /proc /sys /dev bind 进了 rootfs，目的是让 chroot 里
# 的 apt 能正常工作。但 trap cleanup EXIT 要等**整个脚本结束**才执行，
# 而打包就在那之前 —— 结果 tar 把宿主的 /proc /sys 全打进了 rootfs：
#
#   tar: ./sys/devices/platform/serial8250/.../close_delay:
#        File shrank by 4093 bytes; padding with zeros
#
# 后果：体积从 ~100MB 膨胀到 GB 级、内核信息泄漏、手机解包炸一片。
# 修复：打包前显式 umount 四个挂载点，清空目录内容，再打。
echo "==> [6.5/7] 卸载 chroot 挂载点（打包前必须做）"
for d in dev/pts dev sys proc; do
  if mountpoint -q "$ROOTFS/$d" 2>/dev/null; then
    umount -l "$ROOTFS/$d" 2>/dev/null || umount -f "$ROOTFS/$d" 2>/dev/null || true
    echo "    umounted $d"
  fi
done
# 清空残留（挂载点在 tar 里必须存在，但要空目录）
rm -rf "$ROOTFS"/proc/* "$ROOTFS"/sys/* 2>/dev/null || true
mkdir -p "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev/pts" "$ROOTFS/dev/shm"
# /dev 保留 minimal 设备节点（rootfs 需要 /dev/null /dev/zero 等）
# proot 运行时会 bind 宿主 /dev，但静态 rootfs 里最好有几个基础节点
if [ ! -e "$ROOTFS/dev/null" ]; then
  mknod -m 666 "$ROOTFS/dev/null"    c 1 3 2>/dev/null || true
  mknod -m 666 "$ROOTFS/dev/zero"    c 1 5 2>/dev/null || true
  mknod -m 666 "$ROOTFS/dev/random"  c 1 8 2>/dev/null || true
  mknod -m 666 "$ROOTFS/dev/urandom" c 1 9 2>/dev/null || true
  mknod -m 666 "$ROOTFS/dev/tty"     c 5 0 2>/dev/null || true
fi

# ---------- 7. 打包 ----------
# 【2026-12-04 主人定案：改 tar.gz，不再用 tar.xz】
#   原因（真机实测，不是推测）：
#     Android 自带的 toybox tar 只编了 c x t j z h m v O ——
#     z(gzip) 有，J(xz) 没有；系统里也没有 xz / busybox 命令，
#     /system/lib*/liblzma.so 符号被 strip 掉用不了。
#     → 手机端拿到 .tar.xz 根本解不开，只能干等。
#   gzip 是 toybox 内置的，解压端一行 `toybox tar -xzf` 搞定，零依赖。
#
# 【软链接必须保留】
#   tar 默认就把 symlink 存成 symlink（这是默认行为，不需要任何参数）。
#   ⚠ 绝不允许加 -h / --dereference：那会把 lib→usr/lib 这类软链
#     全部展开成实体文件副本，体积暴涨 3 倍且可能形成路径环。
#   ⚠ 也绝不能在第一层用 --hard-dereference。
echo "==> [7/7] 打包 tar.gz"
PKG="$OUT/cocoon-${OS_VERSION}-${ABI}.tar.gz"
# --numeric-owner：保证包内 uid/gid 以数字形式存储，不写用户名
#   ⚠ 不能同时用 --owner/--group（tar 会报 "cannot both use" 冲突），
#     所以 root:root 统一靠 --numeric-owner + 构建时本来就是以 root 跑的，
#     debootstrap 出来的文件属主本身就是 0:0。
# --exclude 是双保险：万一 umount 失败，也不会把内核虚拟文件打进包
tar -C "$ROOTFS" \
    --numeric-owner \
    --exclude='./proc/*' \
    --exclude='./sys/*' \
    -czf "$PKG" .

SIZE=$(stat -c%s "$PKG")
SHA=$(sha256sum "$PKG" | cut -d' ' -f1)

# 【软链接自检】打包后回读包内 symlink 数量，为 0 就说明打包方式错了
LINKCOUNT=$(tar -tvzf "$PKG" | grep -c '^l' || true)
echo "    包内软链接数量: ${LINKCOUNT}"
if [ "${LINKCOUNT}" -lt 10 ]; then
  echo "::error::包内软链接只有 ${LINKCOUNT} 个（Debian rootfs 应上千个），打包方式有误" >&2
  exit 1
fi

cat > "$OUT/cocoon-${OS_VERSION}-${ABI}.json" <<EOF
{
  "name": "${OS_NAME}",
  "version": "${OS_VERSION}",
  "abi": "${ABI}",
  "deb_arch": "${DEB_ARCH}",
  "base": "Debian ${SUITE}",
  "file": "cocoon-${OS_VERSION}-${ABI}.tar.gz",
  "compression": "gzip",
  "size": ${SIZE},
  "sha256": "${SHA}",
  "symlinks": ${LINKCOUNT},
  "built_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF

echo "=========================================="
echo " 完成: $PKG"
echo " 体积: ${SIZE} 字节"
echo " SHA256: ${SHA}"
echo "=========================================="