#!/system/bin/sh
# PRoot sandbox launcher —— 从一代（新项目Agent 更换后端版）原样移植。
#
# 【一代真源】app/src/main/assets/sandbox/init-sandbox.sh（267 行，肝了三个月）
#   这份脚本里每一行注释都是真机踩出来的坑，不要凭感觉"优化"。
#
# Usage:
#   init-sandbox.sh <PREFIX> <ROOTFS_DIR> <NATIVE_LIB_DIR> [<PROJECT_DIR>] [cmd...]
#   PREFIX         writable scratch dir (must live under files/: tmp + public)
#   ROOTFS_DIR     extracted Debian rootfs
#   NATIVE_LIB_DIR app nativeLibraryDir: executable location that already holds
#                  libproot.so, libproot-xed.so, libtalloc.so, libtalloc.so.2
#                  shipped via jniLibs. We exec proot out of there because files/
#                  is frequently mounted non-executable on Android.
set -u
PREFIX="$1"
ROOTFS_DIR="$2"
NATIVE_LIB_DIR="$3"
PROJECT_DIR="${4:-/nonexistent}"
TOOLCHAIN_DIR="${5:-}"
shift 5 || shift $(( $# )) 2>/dev/null || true

# Libraries (incl. talloc under its soname) all live in the native dir; no copy
# into the possibly non-exec PREFIX is needed.
export LD_LIBRARY_PATH="$NATIVE_LIB_DIR"
export PROOT_TMP_DIR="$PREFIX/tmp"
mkdir -p "$PREFIX/tmp" "$ROOTFS_DIR/tmp" "$PREFIX/public" "$PREFIX/tmp/proot"

# ⚠⚠ 2026-11-13 修复 "can't create temporary file /data/local/shmXXXX.tmp:
# Permission denied"：
#   proot 的 --link2symlink / 内部 shm 会在 TMPDIR 下 mktemp。Android 上
#   /data/local 属于 shell 用户，App 无写权限；而 proot 默认兜底就爱往那扔。
#   必须显式把所有 tmp 类环境变量指到 App 私有目录（$PREFIX/tmp）。
export TMPDIR="$PREFIX/tmp"
export TMP="$PREFIX/tmp"
export TEMP="$PREFIX/tmp"
export PROOT_TMP_DIR="$PREFIX/tmp"

# If nativeLibraryDir lacks the talloc symlink name, alias it inside PREFIX as a
# last-resort (kept for unusual devices; native dir normally already has it).
if [ ! -f "$NATIVE_LIB_DIR/libtalloc.so.2" ] && [ -f "$NATIVE_LIB_DIR/libtalloc.so" ]; then
  cp "$NATIVE_LIB_DIR/libtalloc.so" "$NATIVE_LIB_DIR/libtalloc.so.2" 2>/dev/null || cp "$NATIVE_LIB_DIR/libtalloc.so" "$PREFIX/libtalloc.so.2"
  export LD_LIBRARY_PATH="$PREFIX:$NATIVE_LIB_DIR"
fi

# Pick a shell that actually exists AND is executable inside the rootfs.
#
# ⚠⚠ 2026-11-13 Alpine 专项修复（报错 "-c: applet not found"）：
#
# Alpine 的 /bin/sh 是**指向 /bin/busybox 的软链**。proot 为了加载真正的
# ELF 会解析软链，于是 argv[0] 变成 /bin/busybox。busybox 靠 argv[0] 的
# basename 决定跑哪个 applet —— basename 是 "busybox" 而不是 "sh"，它就把
# 第一个参数 "-c" 当成 applet 名去查，报 "-c: applet not found"。
#
# Debian 从来不炸：它的 /bin/sh → dash，dash 不做 applet 分发，argv[0] 是
# 什么都无所谓。所以同一个写法在 Debian 下一直正常，只有 Alpine 中招。
#
# 修法：busybox 必须**显式带 applet 名**调用 —— `busybox sh -c '...'`。
# 因此 busybox 要排在候选列表最前面，让 Alpine 优先命中它。
ROOTFS_SHELL=
SHELL_APP=
SHELL_ZERO=
for candidate in /bin/busybox /usr/bin/busybox /usr/bin/sh /bin/sh /usr/bin/dash /bin/dash /bin/bash /usr/bin/bash; do
  if [ -x "$ROOTFS_DIR$candidate" ]; then
    ROOTFS_SHELL=$candidate
    case "$candidate" in
      *busybox)
        # busybox 要传 applet 名；交互分支的 $0 也用 "sh"，
        # 这样脚本里的 `exec "$0"` 才能重新拉起一个 shell
        # （若传 /bin/busybox，exec 后无参数会直接打印 usage）
        SHELL_APP="sh"
        SHELL_ZERO="sh"
        ;;
      *)
        SHELL_APP=""
        SHELL_ZERO="$ROOTFS_SHELL"
        ;;
    esac
    break
  fi
done
if [ -z "$ROOTFS_SHELL" ]; then
  # 2026-11-13：以前只报这一句，看不到 rootfs 到底什么样，只能靠猜。
  # 现在把现场列出来（目录是否存在、bin/ 下有什么、是不是软链指错地方）。
  echo "init-sandbox: no executable shell found in rootfs" >&2
  echo "init-sandbox: ROOTFS_DIR=$ROOTFS_DIR" >&2
  echo "init-sandbox: exists=$([ -e "$ROOTFS_DIR" ] && echo yes || echo no) dir=$([ -d "$ROOTFS_DIR" ] && echo yes || echo no) link=$([ -L "$ROOTFS_DIR" ] && echo yes || echo no)" >&2
  echo "init-sandbox: realpath=$(realpath "$ROOTFS_DIR" 2>/dev/null || echo FAILED)" >&2
  echo "init-sandbox: listing=$(ls -A "$ROOTFS_DIR" 2>&1 | head -20 | tr '\n' ' ')" >&2
  echo "init-sandbox: bin=$([ -e "$ROOTFS_DIR/bin" ] && ls -A "$ROOTFS_DIR/bin" 2>&1 | head -20 | tr '\n' ' ' || echo NO_BIN_DIR)" >&2
  exit 127
fi

ARGS="--kill-on-exit"
for system_mnt in /apex /odm /product /system /system_ext /vendor /linkerconfig/ld.config.txt /linkerconfig/com.android.art/ld.config.txt /plat_property_contexts /property_contexts; do
  if [ -e "$system_mnt" ]; then
    system_mnt=$(realpath "$system_mnt")
    ARGS="$ARGS -b ${system_mnt}"
  fi
done
ARGS="$ARGS -b /dev"
ARGS="$ARGS -b /data"
ARGS="$ARGS -b /dev/urandom:/dev/random"
ARGS="$ARGS -b /sys"
# 【2026-12-11】补 /proc 映射：容器内程序要读 /proc/self/*、
# /proc/cpuinfo、/proc/meminfo，rootfs 里的空 proc 目录毫无意义。
# 不 bind 的话 ps/top/很多语言运行时拿不到进程信息。
ARGS="$ARGS -b /proc"
# User storage: resolve the real mount path (e.g. /storage/emulated/0) so the
# bind is not defeated by the /sdcard symlink on some ROMs.
for user_mnt in /sdcard /storage; do
  if [ -e "$user_mnt" ]; then
    user_mnt=$(realpath "$user_mnt")
    ARGS="$ARGS -b ${user_mnt}"
  fi
done
ARGS="$ARGS -b $PREFIX"
# ⚠ 2026-11-17：不再把工作区绑到 /workspace（照抄 Operit 的做法）。
# 虚拟挂载点会造成两套世界：终端里是 /workspace/x.apk，而 App 进程里的原生工具
# （apk_info / dexkit_* / apk_*）只认识真实路径 .../workspaces/<id>/x.apk，
# 模型于是只能 find/ls 满盘找文件。工作区本来就在 /storage 下（已 bind），
# 这里原样 bind 真路径，终端与工具看到的就是同一个绝对路径。
if [ -d "$PROJECT_DIR" ]; then
  ARGS="$ARGS -b $PROJECT_DIR"
fi
# 【2026-12-09】工具链全局目录 bind 到容器内 /toolchain。
#   之前只在 Dart 层做了 /toolchain → 真路径的虚拟映射（AI 工具读写文件用），
#   但终端内的 shell 根本看不到 /toolchain —— AI 在终端里 find/ls 满盘找。
#   现在脚本层真正 bind，终端与工具看到同一路径。
if [ -n "$TOOLCHAIN_DIR" ] && [ -d "$TOOLCHAIN_DIR" ]; then
  ARGS="$ARGS -b $TOOLCHAIN_DIR:/toolchain"
fi
ARGS="$ARGS -b $PREFIX/public:/public"
ARGS="$ARGS -b $PREFIX/public:/home"
ARGS="$ARGS -b $PREFIX/public:/root"
ARGS="$ARGS -b $ROOTFS_DIR/tmp:/dev/shm"
ARGS="$ARGS -r $ROOTFS_DIR"
ARGS="$ARGS -0"
ARGS="$ARGS --link2symlink"
ARGS="$ARGS --sysvipc"
ARGS="$ARGS -L"
# 起始目录 = 工作区真实路径（不再有 /workspace）
START_CWD="/"
if [ -d "$PROJECT_DIR" ]; then
  START_CWD="$PROJECT_DIR"
fi
ARGS="$ARGS --cwd=$START_CWD"

# ---- proot 二进制（二代是单一静态 proot，与一代双 so 架构不同）----
#
# 【一代 vs 二代（2026-12-04 核对 jniLibs）】
#   一代 jniLibs/arm64-v8a/ 有 5 个 so：
#     libproot.so       = LOADER（proot 用来加载 rootfs 里的 ELF）
#     libproot-xed.so   = proot 主程序（动态链接版）
#     libtalloc.so(.2)  = proot 的依赖
#     libpty.so         = pty
#   一代脚本因此写：
#     PROOT_LOADER=$NATIVE_LIB_DIR/libproot.so
#     PROOT=$NATIVE_LIB_DIR/libproot-xed.so
#
#   二代 jniLibs/arm64-v8a/ 现在 3 个（2026-12-05 改成 UNBUNDLE）：
#     libproot.so          = proot 主程序（动态链 bionic，ET_DYN + linker64）
#     libprootloader.so    = 独立 loader（PROOT_UNBUNDLE_LOADER 产出）
#     libprootloader32.so  = 32 位 loader（arm64 跑 arm32 程序时需要）
#     libshxpty.so         = pty
#
#   【为什么必须两个文件，不能内嵌】
#     内嵌 loader 要走 GNUmakefile 的 OBJIFY（objcopy 把裸二进制转 .o），
#     而 GNU/LLVM 两套 objcopy 的格式名不通用，三种组合全失败：
#       llvm-objcopy + llvm-objdump → architecture UNKNOWN
#       llvm-objcopy + GNU  objdump → invalid output format 'elf64-little'
#       GNU  objcopy + GNU  objdump → 宿主版不认 arm64
#       （真机后果：Could not find a PHDR → vpid 1 SIGSEGV）
#     所以改用 PROOT_UNBUNDLE_LOADER，loader 独立成文件。
export PROOT="$NATIVE_LIB_DIR/libproot.so"
export PROOT_LOADER="$NATIVE_LIB_DIR/libprootloader.so"
# 32 位 guest 用的 loader（arm64 设备跑 arm32 rootfs / arm32 程序）
if [ -f "$NATIVE_LIB_DIR/libprootloader32.so" ]; then
  export PROOT_LOADER_32="$NATIVE_LIB_DIR/libprootloader32.so"
fi
export PROOT_LIB_PATH="$PREFIX:$NATIVE_LIB_DIR"
export LD_LIBRARY_PATH="$PROOT_LIB_PATH:${LD_LIBRARY_PATH:-}"

# ---- seccomp 关闭（2026-12-04 主人实测 Bad system call）----
#
# 【现象】
#   AI 执行 pwd / echo / id 全部返回 `Bad system call`。
#
# 【根因】
#   proot 默认启用 seccomp 加速（用它自己的 BPF 过滤器加速 syscall 转发）。
#   Android 10+ 的某些 ROM（OPPO / realme 尤其常见）在 App 沙箱里对
#   prctl(PR_SET_SECCOMP) 和 seccomp() 直接返回 EPERM 或 kill，
#   结果就是子进程一启动就 SIGSYS -> shell 报 "Bad system call"。
#
#   这不是我们的代码问题，是机型 / ROM 的沙箱策略。
#
# 【修法】
#   设 PROOT_NO_SECCOMP=1 让 proot 走纯 ptrace 路径（慢一点但通吃）。
#   RikkaHub 的 ProotShellRunner.kt:72 就是同一个开关，注释写着
#   shellCompatibilityMode —— 说明这是通用兼容选项，不是 hack。
#
# 【为什么不无条件开】
#   纯 ptrace 下 proot 每次 syscall 要中断两次，编译这类高 syscall
#   密度任务会慢 20~40%。但目前优先保证「能用」，先默认开。
#   等确认哪些机型不需要，再做按机型开关。
export PROOT_NO_SECCOMP=1

# DNS: 系统镜像可能不带 /etc/resolv.conf（Alpine minirootfs 就是），或者带一个
# 空文件。用 -s 而不是 -f：空文件同样算「没配」，必须补。
# 只列 3 条，因为 glibc / musl 的 MAXNS 都是 3，第 4 条起直接被忽略
# （连警告都没有，写了也是死重）。顺序即优先级，前一条超时才轮后一条。
# 选这三家的理由：国内 Anycast 节点、不劫持、支持 EDNS Client Subnet。
# 默认 DNS 统一为腾讯云：119.29.29.29（DNSPod Public DNS，首选）、
# 1.12.12.12（腾讯云公共 DNS）；223.5.5.5（阿里）只作第三备，防腾讯节点故障断网。
# 以前只写死 1.1.1.1，国内网络下 apk add 第一步就卡在解析上。
# 无条件写入（镜像自带 resolv.conf 时也覆盖成腾讯云），除非已经是腾讯云地址。
if ! grep -q '119\.29\.29\.29' "$ROOTFS_DIR/etc/resolv.conf" 2>/dev/null; then
  mkdir -p "$ROOTFS_DIR/etc"
  printf 'nameserver 119.29.29.29\nnameserver 1.12.12.12\nnameserver 223.5.5.5\n' \
    > "$ROOTFS_DIR/etc/resolv.conf"
fi

# ---- Alpine 专项补全（Debian 不需要这些，所以做得很轻）----
# Alpine minirootfs 是「裸」的，缺三样会让日常使用很难受：
#   ① /etc/apk/repositories  → 不补 `apk add` 直接 "unable to select packages"
#   ② /etc/os-release        → 很多脚本靠它判断发行版，缺了就当成未知系统
#   ③ /etc/profile.d 环境变量 → PATH 里缺 /usr/local/bin 之类
if [ -d "$ROOTFS_DIR/etc/apk" ]; then
  if [ ! -s "$ROOTFS_DIR/etc/apk/repositories" ]; then
    printf 'https://mirrors.aliyun.com/alpine/v3.19/main\nhttps://mirrors.aliyun.com/alpine/v3.19/community\n' \
      > "$ROOTFS_DIR/etc/apk/repositories"
  fi
  if [ ! -s "$ROOTFS_DIR/etc/os-release" ]; then
    cat > "$ROOTFS_DIR/etc/os-release" <<'OSREL'
NAME="Alpine Linux"
ID=alpine
VERSION_ID=3.19.0
PRETTY_NAME="Alpine Linux v3.19"
HOME_URL="https://alpinelinux.org/"
BUG_REPORT_URL="https://gitlab.alpinelinux.org/alpine/aports/-/issues"
OSREL
  fi
  # busybox 的默认 PATH 不含 /usr/local/bin，补上（和 Debian 分支保持一致）
  if [ ! -f "$ROOTFS_DIR/etc/profile.d/agentpad-path.sh" ]; then
    mkdir -p "$ROOTFS_DIR/etc/profile.d"
    printf 'export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n' \
      > "$ROOTFS_DIR/etc/profile.d/agentpad-path.sh"
  fi
fi
# ---- 主机名 + 欢迎横幅（Debian / Alpine 通用）----
# 主机名统一成 cocoon：以前 rootfs 里是什么就用什么（Debian 是随机的
# 十六进制、Alpine 干脆没有），终端提示符和 hostname 命令输出很难看。
# 【2026-12-04】从一代的 agent-workspace 改成 cocoon，与应用名统一。
# 横幅写到 /etc/agentpad-banner.txt，交互 shell 启动时 cat 出来。
# 【2026-12-04】横幅文字从一代的 AgentPad 改成 COCOON。
#   只写 COCOON 不写 AI OS：后者太宽，手机窄屏上会折行，很难看。
#   完整系统名仍在下面那行「Cocoon AI OS - PRoot Linux sandbox」。
# 用带引号的 heredoc（<<'BANNER'）→ 内容完全字面，反斜杠和 $ 都不被展开。
cat > "$ROOTFS_DIR/etc/agentpad-banner.txt" <<'BANNER'
  ____ ___  ____ ___  ___  _   _
 / ___/ _ \/ ___/ _ \/ _ \| \ | |
| |  | | | | |  | | | | | |  \| |
| |__| |_| | |__| |_| |_| | |\  |
 \____\___/ \___\___/\___/|_| \_|
BANNER

echo "cocoon" > "$ROOTFS_DIR/etc/hostname"

# /etc/hosts 里也映射一份，否则有些工具解析不了自己的主机名
touch "$ROOTFS_DIR/etc/hosts"
if ! grep -q "cocoon" "$ROOTFS_DIR/etc/hosts" 2>/dev/null; then
  printf '127.0.0.1\tcocoon\n::1\t\tcocoon\n' >> "$ROOTFS_DIR/etc/hosts"
fi

if [ ! -f "$ROOTFS_DIR/linkerconfig/ld.config.txt" ]; then
  mkdir -p "$ROOTFS_DIR/linkerconfig"
  touch "$ROOTFS_DIR/linkerconfig/ld.config.txt"
fi

# Persist the bundled JRE's lib path into every shell session (libjli.so lives
# in /usr/local/jre17/lib; without this `java` fails with
# "libjli.so: cannot open shared object file"). Empty if JRE not installed.
JRE_LIB=""
if [ -d "$ROOTFS_DIR/usr/local/jre17/lib" ]; then
  JRE_LIB="/usr/local/jre17/lib"
else
  # 【2026-12-09】Temurin JRE 真实结构：jre17/jdk-17.0.21.1+2-jre/lib
  #   旧逻辑只看 jre17/lib → libjli.so 找不到 → java -version 炸。
  #   这里找任意 jdk-*/lib（或递归一层），拼出容器内的 LD_LIBRARY_PATH。
  for d in "$ROOTFS_DIR"/usr/local/jre17/*/lib "$ROOTFS_DIR"/usr/local/jre17/*/jre/lib; do
    if [ -d "$d" ]; then
      JRE_LIB="${d#$ROOTFS_DIR}"
      break
    fi
  done
fi

# busybox 的登录/交互 shell 只在设置了 ENV 时才 source /etc/profile
# （dash/bash 靠 argv[0] 带 '-' 或 -l 参数，busybox 不看这些）。
# 不设 ENV 的话上面补的 profile.d/agentpad-path.sh 永远不会被执行。
if [ -n "$SHELL_APP" ]; then
  export ENV=/etc/profile
fi

if [ $# -eq 0 ]; then
  # 交互 shell：$0 用 SHELL_ZERO。busybox 下必须是 "sh" 而不是 /bin/busybox，
  # 否则脚本里那句 `exec "$0"`（重开一个干净 shell）会变成无参 exec busybox
  # → 直接打印 usage 退出。
  #
  # 欢迎语 = ASCII 横幅 + 当前系统 + 主机名 + 快捷键提示。
  # hostname 从文件读而不调用 hostname 命令：busybox 的 hostname 在 proot 下
  # 有时拿不到（需要 /proc/sys/kernel/hostname 的写入权限），直接读文件最稳。
  BANNER=""
  [ -f "$ROOTFS_DIR/etc/agentpad-banner.txt" ] && BANNER=$(cat "$ROOTFS_DIR/etc/agentpad-banner.txt")
  HOST="cocoon"
  [ -s "$ROOTFS_DIR/etc/hostname" ] && HOST=$(cat "$ROOTFS_DIR/etc/hostname")

  # ⚠ 系统名必须从 **rootfs 里** 读，不能在宿主机读 /etc/os-release ——
  #   那是 Android 的 os-release（PRETTY_NAME 通常是 "Android" 或干脆没有），
  #   之前写成不带前缀的 /etc/os-release，所以永远显示 "system: Linux"。
  OSNAME="Linux"
  if [ -s "$ROOTFS_DIR/etc/os-release" ]; then
    OSNAME=$(
      . "$ROOTFS_DIR/etc/os-release" 2>/dev/null
      if [ -n "${PRETTY_NAME:-}" ]; then echo "$PRETTY_NAME"
      elif [ -n "${NAME:-}" ]; then echo "$NAME ${VERSION_ID:-}"
      fi
    )
  fi
  # os-release 缺失时按特征文件兜底判断
  # 用 `read` 而不是 `cat`：Android 的 /system/bin/sh 是 mksh，cat 有但不保证
  # 所有精简 ROM 都带；read 是内建，零依赖。
  if [ -z "$OSNAME" ] || [ "$OSNAME" = "Linux" ]; then
    if [ -s "$ROOTFS_DIR/etc/alpine-release" ]; then
      _v=""
      read -r _v < "$ROOTFS_DIR/etc/alpine-release" 2>/dev/null || true
      OSNAME="Alpine Linux ${_v}"
    elif [ -s "$ROOTFS_DIR/etc/debian_version" ]; then
      _v=""
      read -r _v < "$ROOTFS_DIR/etc/debian_version" 2>/dev/null || true
      OSNAME="Debian ${_v}"
    fi
  fi
  "$PROOT" $ARGS "$ROOTFS_SHELL" $SHELL_APP -c 'B="$1"; H="$2"; O="$3"; export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export HOME=/root; export TERM=xterm-256color; [ -f /root/.agentpad_rc ] && . /root/.agentpad_rc; [ -n "'"$JRE_LIB"'" ] && export LD_LIBRARY_PATH="'"$JRE_LIB"':${LD_LIBRARY_PATH:-}"; [ -n "$B" ] && printf "%s\n\n" "$B"; printf "\033[1;36m  Cocoon AI OS\033[0m \033[2m- PRoot Linux sandbox\033[0m\n"; printf "\033[2m  host: %s · system: %s\033[0m\n" "$H" "$O"; printf "\033[2m  pinch = zoom · swipe up = history · long-press = copy\033[0m\n\n"; exec "$0"' "$SHELL_ZERO" "$BANNER" "$HOST" "$OSNAME"
else
  # 命令执行：同样带上 applet 名。busybox 下 = `busybox sh -c '<命令>' sh <命令>`，
  # 非 busybox（dash/bash）下 SHELL_APP 为空串，行为与原来完全一致。
  #
  # 【2026-12-05 修复：exec "$@" → eval "$@"】
  #   调用方（Dart prootArgs）把整条命令作为**单个 argv** 传入：
  #     terminal("echo hello") → $@ = "echo hello"（一个带空格的整体）
  #   旧写法 exec "$@" 会去 exec 一个字面名叫 "echo hello" 的程序：
  #     echo hello  → not found ❌      echo      → OK
  #     ls -la      → not found ❌      /bin/ls   → OK
  #   规律就是「带空格全挂、不带的正常」。
  #   eval 把整串当 shell 代码执行，管道/引号/&&/重定向全部保留，
  #   且调用方若传的是已拆分的 argv（如 sh -c cmd）也一样正确。
  "$PROOT" $ARGS "$ROOTFS_SHELL" $SHELL_APP -c 'export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; export HOME=/root; export TERM=xterm-256color; [ -f /root/.agentpad_rc ] && . /root/.agentpad_rc; [ -n "'"$JRE_LIB"'" ] && export LD_LIBRARY_PATH="'"$JRE_LIB"':${LD_LIBRARY_PATH:-}"; eval "$@"' sh "$@"
fi