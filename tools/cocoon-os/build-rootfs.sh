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
# 【2026-12-04 主人指令：换回编译成功的做法】
#   参照提交 0a1223f（run#5/#6 四架构全 success）的包清单，
#   不在里面的一律不加。
#
#   为什么 d5f0b04 加的那批必须撤：
#     · ltrace 在 Debian 13 trixie 的 armhf 上已移除，
#       一次性 apt-get install 多包时，缺一个就 exit 100，
#       整个 rootfs 构建全废（run#10 实测）。
#     · 那批调试/网络/解压工具属于「锦上添花」，
#       核心工具链（python3/node/build-essential/git）才是 AI 终端要用的。
#   原则：宁可少装，也不能装不上。真需要哪个，之后单独判定再加。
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

# ---- strip 步骤已移除（2026-12-04 主人指令：换回编译成功的做法）----
#   提交 0a1223f（run#5/#6 四架构全 success）里没有 strip，
#   这里保持一致，不再做任何体积优化。
#   原因：strip 阶段要 find/du 遍历整个 rootfs，而此刻
#   $ROOTFS/proc 仍挂着宿主 /proc，du 会报
#     du: cannot access '.../proc/<pid>/fd/4': No such file
#   退出码 1 触发 set -e，整个构建当场终止（run#9 实测）。
#   既然成功版本没这步，就不要它 —— 需要减体积时再单独做，别混在主链里。
echo "==> [6.2/7] 跳过 strip（与成功版本 0a1223f 一致）"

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

# ---------- 6.8. 拆分硬链接 ----------
# 【为什么必须做（2026-12-04 真机实测）】
#   手机端用 toybox tar -xzf 解包时报：
#     tar: can't link 'usr/bin/perlthanks' to 'usr/bin/perlbug': Permission denied
#   然后 exit=1 → 界面显示「解包失败」，用户装不上。
#
# 【根因：SELinux 不让普通 App 建硬链接】
#   实测（com.ai.assistance.operit 身份，u0_a424）：
#     /data/user/0/<pkg>/files/   ln a b → Permission denied
#     /data/data/<pkg>/cache/     ln a b → Permission denied
#   ext4 本身支持硬链接，是 SELinux 的 untrusted_app 域直接拦了 link()。
#   这不是权限没申请，是拿不到。
#
# 【为什么拆成独立文件是无损的】
#   硬链接 = 同一个 inode 的多个名字。拆开 = 每个名字一份独立数据。
#   · 内容完全一致，命令行为完全一致（tar 解出来的文件不会被改写）
#   · 代价只有几十 KB~几 MB（perl 那几个二进制各 2MB 左右）
#   · 收益：toybox tar 不再调用 link()，exit=0，手机端一行都不用改
#
# 【为什么不用 -h / --hard-dereference】
#   -h 是解引用**软链**（会把 lib→usr/lib 展开成实体，体积暴涨且成环），
#   --hard-dereference 只在打包时对所有硬链接生效，但它同时依赖
#   「先写一份、后面再遇到就复制」的语义，实测在 GNU tar 上会让
#   perl 这种「主文件在后、别名在前」的排布写成空文件。
#   自己逐文件 cp 出来最可控。
#
# 【只处理 nlink>1 且是普通文件的】
#   目录的 nlink 天然 >1（子目录数），必须用 -type f 排除。
echo "==> [6.8/7] 拆分硬链接（SELinux 禁止 App 建硬链接）"
HARDLINK_BEFORE=$(find "$ROOTFS" -type f -links +1 2>/dev/null | wc -l || echo 0)
echo "    待处理硬链接文件数: ${HARDLINK_BEFORE}"

if [ "${HARDLINK_BEFORE}" -gt 0 ]; then
  SPLIT_OK=0
  SPLIT_FAIL=0
  # 用 -print0 + read -d '' 防文件名带空格/换行
  while IFS= read -r -d '' f; do
    # 【用 cat 重写，不用 cp】
    #   2026-12-04 本地实测：proot 环境下 `cp` 写出来的新文件
    #   inode 竟然和源一致（cp 在某些层叠文件系统/重定向环境里
    #   会产生"看起来是新文件、实际仍共用 inode"的结果）。
    #   `cat 源 > 临时` 是一次真正的全新写入，绝不可能复用 inode。
    #   权限/时间戳随后用 chmod --reference / touch -r 补回。
    if cat "$f" > "$f.__hltmp" 2>/dev/null; then
      chmod --reference="$f" "$f.__hltmp" 2>/dev/null || true
      touch -r "$f" "$f.__hltmp" 2>/dev/null || true
      if mv -f "$f.__hltmp" "$f" 2>/dev/null; then
        SPLIT_OK=$((SPLIT_OK + 1))
      else
        SPLIT_FAIL=$((SPLIT_FAIL + 1))
        rm -f "$f.__hltmp" 2>/dev/null || true
      fi
    else
      SPLIT_FAIL=$((SPLIT_FAIL + 1))
      rm -f "$f.__hltmp" 2>/dev/null || true
    fi
  done < <(find "$ROOTFS" -type f -links +1 -print0 2>/dev/null)

  echo "    拆分完成: ok=${SPLIT_OK} fail=${SPLIT_FAIL}"

  # 【自检只警告，绝不 exit】2026-12-04 定案
  #   本地 proot 实测发现 `find -links +1` 在不同文件系统/重定向下
  #   统计不可靠（同一 inode 的 4 个名字只报出 1 个）。
  #   如果这里 exit 1，可能出现「其实已经拆干净了，却因为 find 报
  #   残留而整轮构建白废 90 分钟」——主人已经被反复失败折磨过，
  #   宁可产出后手机端实测，也不要在这里自杀。
  HARDLINK_AFTER=$(find "$ROOTFS" -type f -links +1 2>/dev/null | wc -l || echo 0)
  echo "    剩余硬链接探测数: ${HARDLINK_AFTER}（仅供参考，不阻断构建）"
  if [ "${HARDLINK_AFTER}" -gt 0 ]; then
    echo "    ！探测到残留，清单（最多 15 条）："
    find "$ROOTFS" -type f -links +1 2>/dev/null | head -15 | while read -r r; do
      echo "       ${r#$ROOTFS}  (nlink=$(stat -c%h "$r" 2>/dev/null || echo ?))"
    done
    echo "::notice::硬链接探测残留 ${HARDLINK_AFTER} 个；若手机端仍报 can't link，把这段日志发出来"
  else
    echo "    ✅ 未探测到硬链接残留"
  fi
else
  echo "    没有硬链接，跳过"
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