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

# ---------- 5. 预装工具链 ----------
echo "==> [5/7] 预装常用工具链"
chroot "$ROOTFS" /bin/bash -c '
  set -e
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends \
    curl wget git vim-tiny less unzip zip \
    python3 python3-pip python3-venv \
    nodejs npm \
    build-essential pkg-config \
    file tree procps psmisc net-tools \
    openssh-client rsync nano sudo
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
echo "==> [7/7] 打包 tar.xz"
PKG="$OUT/cocoon-${OS_VERSION}-${ABI}.tar.xz"
# --exclude 是双保险：万一 umount 失败，也不会把内核虚拟文件打进包
tar -C "$ROOTFS" --numeric-owner \
    --exclude='./proc/*' \
    --exclude='./sys/*' \
    -cJf "$PKG" .

SIZE=$(stat -c%s "$PKG")
SHA=$(sha256sum "$PKG" | cut -d' ' -f1)
cat > "$OUT/cocoon-${OS_VERSION}-${ABI}.json" <<EOF
{
  "name": "${OS_NAME}",
  "version": "${OS_VERSION}",
  "abi": "${ABI}",
  "deb_arch": "${DEB_ARCH}",
  "base": "Debian ${SUITE}",
  "file": "cocoon-${OS_VERSION}-${ABI}.tar.xz",
  "size": ${SIZE},
  "sha256": "${SHA}",
  "built_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF

echo "=========================================="
echo " 完成: $PKG"
echo " 体积: ${SIZE} 字节"
echo " SHA256: ${SHA}"
echo "=========================================="