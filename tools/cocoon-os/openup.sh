#!/bin/bash
# ============================================================
# Cocoon AI OS 1.0 —— 开放化脚本（在 chroot 内执行）
# 目的：把 Debian 13 出厂的安全/沙箱默认值拧到最松，
#       让 proot -0 下 apt / sudo / 编译 / 网络全部可用。
# 执行时机：debootstrap --second-stage 完成之后、打包之前。
# ============================================================
set -euo pipefail

echo "==> [openup] 1/6 apt 沙箱与签名策略放开"
mkdir -p /etc/apt/apt.conf.d
cat > /etc/apt/apt.conf.d/99-cocoon-open <<'EOF'
// Cocoon AI OS 1.0 —— proot 环境专用
// _apt 沙箱用户在没有真 uid 隔离的 proot 里必然失败，必须跑 root
APT::Sandbox::User "root";
Acquire::AllowInsecureRepositories "true";
Acquire::AllowDowngradeToInsecureRepositories "true";
Acquire::AllowWeakRepositories "true";
APT::Get::allow-downgrades "true";
APT::Get::allow-remove-essential "true";
APT::Get::allow-change-held-packages "true";
// 关闭推荐包，rootfs 体积优先
APT::Install-Recommends "false";
APT::Install-Suggests "false";
EOF

echo "==> [openup] 2/6 sudo 去掉 use_pty（proot 无真 tty）"
mkdir -p /etc/sudoers.d
cat > /etc/sudoers.d/99-cocoon-open <<'EOF'
Defaults !use_pty
Defaults !requiretty
Defaults env_keep += "HOME PATH LANG LC_ALL TERM"
EOF
chmod 440 /etc/sudoers.d/99-cocoon-open

echo "==> [openup] 3/6 权限模型放开"
if [ -f /etc/login.defs ]; then
  sed -i 's/^[[:space:]]*UMASK.*/UMASK\t\t022/' /etc/login.defs || true
  sed -i 's/^[[:space:]]*USERGROUPS_ENAB.*/USERGROUPS_ENAB no/' /etc/login.defs || true
fi
for f in /etc/pam.d/common-session /etc/pam.d/common-session-noninteractive \
         /etc/pam.d/login /etc/pam.d/su; do
  [ -f "$f" ] && sed -i '/pam_umask/d' "$f" || true
done
chmod 755 / /home /root /opt /srv /usr /var 2>/dev/null || true
mkdir -p /dev/shm /run/lock /var/tmp
chmod 1777 /tmp /var/tmp /dev/shm /run/lock 2>/dev/null || true

echo "==> [openup] 4/6 移除安全层（防御性，minbase 一般不装）"
export DEBIAN_FRONTEND=noninteractive
for pkg in apparmor apparmor-utils snapd systemd-resolved ufw nftables \
           selinux-basics auditd; do
  if dpkg -s "$pkg" >/dev/null 2>&1; then
    apt-get purge -y "$pkg" >/dev/null 2>&1 || true
  fi
done
rm -rf /etc/apparmor.d /etc/selinux 2>/dev/null || true

echo "==> [openup] 5/6 不跑 init（proot 里没有 PID 1 语义）"
cat > /usr/local/bin/systemctl <<'EOF'
#!/bin/sh
# Cocoon AI OS: proot 内无 systemd，所有 systemctl 调用空转
case "$1" in
  is-active|is-enabled) echo "inactive"; exit 3 ;;
  status) echo "systemd not available in Cocoon AI OS (proot)"; exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod 755 /usr/local/bin/systemctl

echo "==> [openup] 6/6 挂载点占位 + 环境变量"
mkdir -p /proc /sys /dev /dev/pts /run /tmp /root /home/cocoon
cat > /etc/profile.d/00-cocoon-env.sh <<'EOF'
# Cocoon AI OS 1.0 默认环境
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
export TERM="${TERM:-xterm-256color}"
export PS1='\[\e[38;5;214m\]cocoon\[\e[0m\]:\[\e[38;5;81m\]\w\[\e[0m\]\$ '
EOF
chmod 644 /etc/profile.d/00-cocoon-env.sh

echo "==> [openup] 完成"