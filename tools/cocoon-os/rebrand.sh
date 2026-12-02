#!/bin/bash
# ============================================================
# Cocoon AI OS 1.0 —— 改名/品牌脚本（在 chroot 内执行）
# 基线：Debian 13.8 trixie
# 只改「用户看得见」的品牌层，不动 dpkg 数据库，
# 保证 apt 依然认为自己是 Debian 13，升级路径不断。
# ============================================================
set -euo pipefail

OS_NAME="Cocoon AI OS"
OS_VERSION="1.0"
OS_CODENAME="cocoon"
OS_PRETTY="${OS_NAME} ${OS_VERSION}"
OS_ID="cocoon"
OS_ID_LIKE="debian"
BASE_VERSION="13.8"

echo "==> [rebrand] 1/6 /etc/os-release"
# ⚠⚠ 血泪坑（2026-12-02 CI 实测）：
#   Debian 13 里 /etc/os-release 是**软链** → /usr/lib/os-release。
#   所以 `cat > /etc/os-release` 会写穿软链，实际改的就是 /usr/lib/os-release；
#   后面再 `cp -f /etc/os-release /usr/lib/os-release` 就是自己拷自己，
#   cp 报 "are the same file" 返回 1，set -e 直接把整个脚本干掉。
#   正确做法：只写一份（规范正本 /usr/lib/os-release），
#   再确保 /etc/os-release 是指向它的软链。
cat > /usr/lib/os-release <<EOF
PRETTY_NAME="${OS_PRETTY}"
NAME="${OS_NAME}"
VERSION_ID="${OS_VERSION}"
VERSION="${OS_VERSION} (${OS_CODENAME})"
VERSION_CODENAME=${OS_CODENAME}
ID=${OS_ID}
ID_LIKE=${OS_ID_LIKE}
HOME_URL="https://app.agentpad.ddns.ge"
SUPPORT_URL="https://app.agentpad.ddns.ge"
BUG_REPORT_URL="https://app.agentpad.ddns.ge"
DEBIAN_CODENAME=trixie
DEBIAN_VERSION=${BASE_VERSION}
COCOON_ARCH_PLACEHOLDER
EOF

# /etc/os-release 必须是软链（规范要求），不是软链就重建
if [ ! -L /etc/os-release ]; then
  rm -f /etc/os-release
  ln -sf /usr/lib/os-release /etc/os-release
fi

echo "==> [rebrand] 2/6 /etc/issue + issue.net + motd"
cat > /etc/issue <<EOF
${OS_PRETTY} \\n \\l

EOF
cat > /etc/issue.net <<EOF
${OS_PRETTY}
EOF

cat > /etc/motd <<EOF

   ____ ___   ____ ___   ___  _   _
  / ___/ _ \\ / ___/ _ \\ / _ \\| \\ | |
 | |  | | | | |  | | | | | | |  \\| |
 | |__| |_| | |__| |_| | |_| | |\\  |
  \\____\\___/ \\____\\___/ \\___/|_| \\_|

        ${OS_PRETTY}   ·   base Debian ${BASE_VERSION} trixie

  apt 已放开沙箱限制，可直接安装任意软件包。
  容器内无 systemd，服务请用脚本直接拉起。

EOF

echo "==> [rebrand] 3/6 主机名 / hosts"
echo "cocoon" > /etc/hostname
cat > /etc/hosts <<'EOF'
127.0.0.1	localhost
127.0.1.1	cocoon
::1		localhost ip6-localhost ip6-loopback
EOF

echo "==> [rebrand] 4/6 lsb-release / debian_version"
cat > /etc/lsb-release <<EOF
DISTRIB_ID=CocoonAIOS
DISTRIB_RELEASE=${OS_VERSION}
DISTRIB_CODENAME=${OS_CODENAME}
DISTRIB_DESCRIPTION="${OS_PRETTY}"
EOF
# 保留 debian_version 供 apt/dpkg 判断基线，不改数值
if [ ! -f /etc/debian_version ]; then
  echo "${BASE_VERSION}" > /etc/debian_version
fi

echo "==> [rebrand] 5/6 dpkg 品牌（vendor 信息，apt 报错时会显示）"
mkdir -p /etc/dpkg/origins
cat > /etc/dpkg/origins/cocoon <<EOF
Vendor: ${OS_NAME}
Vendor-URL: https://app.agentpad.ddns.ge
Bugs: https://app.agentpad.ddns.ge
Parent: Debian
EOF
rm -f /etc/dpkg/origins/default
ln -sf /etc/dpkg/origins/cocoon /etc/dpkg/origins/default

echo "==> [rebrand] 6/6 版本标记文件 + shell 提示符"
cat > /etc/cocoon-release <<EOF
Cocoon AI OS ${OS_VERSION}
Base: Debian ${BASE_VERSION} trixie
Build: $(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

cat > /etc/profile.d/00-cocoon-env.sh <<'EOF'
# Cocoon AI OS 1.0 默认环境
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
export TERM="${TERM:-xterm-256color}"
export COCOON_OS_VERSION="1.0"
if [ -n "${BASH_VERSION:-}" ]; then
  PS1='\[\e[38;5;214m\][Cocoon\[\e[0m\]\[\e[38;5;81m\] \w\[\e[0m\]\[\e[38;5;214m\]]\$\[\e[0m\] '
fi
EOF
chmod 644 /etc/profile.d/00-cocoon-env.sh

if [ -f /root/.bashrc ]; then
  grep -q 'COCOON_OS_VERSION' /root/.bashrc || \
    echo '[ -f /etc/profile.d/00-cocoon-env.sh ] && . /etc/profile.d/00-cocoon-env.sh' >> /root/.bashrc
fi

echo "==> [rebrand] 完成：$(head -1 /etc/os-release)"