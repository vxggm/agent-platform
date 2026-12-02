# Cocoon AI OS 1.0

基于 **Debian 13.8 trixie** 的二创系统，专供 proot 容器使用。
按 Android ABI 分四个架构独立构建。

---

## 一、文件清单

| 文件 | 作用 | 跑在哪 |
|---|---|---|
| `openup.sh` | 把 Debian 出厂安全/沙箱默认值全部拧松 | chroot 内 |
| `rebrand.sh` | 改名为 Cocoon AI OS 1.0，不动 dpkg 数据库 | chroot 内 |
| `build-rootfs.sh` | 单架构构建主脚本（7 阶段） | CI / 本机 |
| `build-all.sh` | 四架构批量构建 + 生成 manifest | CI / 本机 |
| `../../.github/workflows/cocoon-rootfs.yml` | GitHub Actions 云端构建 | 云端 |

---

## 二、四个架构分包对照

| Android ABI | Debian 架构 | Debian 版本 | 说明 |
|---|---|---|---|
| `arm64-v8a` | arm64 | **13.8 trixie** | 主力，绝大多数手机 |
| `armeabi-v7a` | armhf | **13.8 trixie** | 32 位老机 |
| `x86_64` | amd64 | **13.8 trixie** | 模拟器 / x86 平板 |
| `x86` | i386 | **12 bookworm** | ⚠️ Debian 13 已无完整 i386，只能降 12 |

### 为什么必须分架构
proot 是纯用户态 ELF 加载，rootfs 里的 `/bin/sh` 必须是宿主 CPU 的机器码。
arm64 手机装 armhf 的 rootfs → `Exec format error`。
x86 模拟器装 arm64 的 rootfs → 同样炸。

一代踩过这个坑：`NativeDeployer._abi` 曾写死 `'arm64'`，导致三个分包里只有一个真能跑。
二代沿用 `Abi.current()` 判断，**下载 rootfs 也必须按同一个 ABI 取值**。

---

## 三、构建

### 云端（推荐）
```bash
git add tools/cocoon-os .github/workflows/cocoon-rootfs.yml
git commit -m "feat: Cocoon AI OS 1.0 rootfs build"
git push
```
或手动触发：Actions → `Cocoon AI OS rootfs` → Run workflow。

产物 4 个 artifact + 1 个 `manifest.json`。

### 本机（需 root + 至少 8GB 空闲磁盘）
```bash
cd tools/cocoon-os
chmod +x *.sh
sudo ./build-all.sh                 # 四架构
# 或单个：
sudo SUITE=trixie ./build-rootfs.sh arm64-v8a
```

依赖：
```bash
sudo apt-get install -y debootstrap qemu-user-static binfmt-support xz-utils
```

---

## 四、产物

```
tools/cocoon-os/out/
├── cocoon-1.0-arm64-v8a.tar.xz
├── cocoon-1.0-arm64-v8a.json
├── cocoon-1.0-armeabi-v7a.tar.xz
├── cocoon-1.0-armeabi-v7a.json
├── cocoon-1.0-x86_64.tar.xz
├── cocoon-1.0-x86_64.json
├── cocoon-1.0-x86.tar.xz
├── cocoon-1.0-x86.json
└── manifest.json
```

`manifest.json` 结构：
```json
{
  "os": "Cocoon AI OS",
  "version": "1.0",
  "arch_index": {
    "arm64-v8a": { "file": "cocoon-1.0-arm64-v8a.tar.xz", "size": 123, "sha256": "..." }
  }
}
```

---

## 五、App 侧接入（二代 `lib/` 里要做的事）

### 1. 按 ABI 取下载项
```dart
// lib/ai/cocoon_os.dart 建议路径
import 'dart:io' show Abi;

String? get cocoonAbiKey {
  final a = Abi.current();
  if (a == Abi.androidArm64) return 'arm64-v8a';
  if (a == Abi.androidArm)   return 'armeabi-v7a';
  if (a == Abi.androidX64)   return 'x86_64';
  if (a == Abi.androidX86)   return 'x86';
  return null; // 桌面/Web 不装 rootfs
}
```

### 2. manifest 拉取 → 匹配 → 下载 → 校验 → 解包
```dart
final manifest = await http.get(manifestUrl);        // 云端 manifest.json
final entry = manifest.archIndex[cocoonAbiKey!];     // 只取本机那一个
// 下载 entry.file，校验 entry.sha256，解到 workspace/rootfs/
```

### 3. 关键约束
- **不要**在 APK 里内置任何 rootfs（4 个包 × 100MB+ 会把 APK 撑爆）
- **不要**让 arm64 包去下 x86 的 rootfs（一代写死 arm64 的教训）
- 桌面端（Linux/Windows/macOS）走系统自带 shell，`cocoonAbiKey == null` → 不装
- Web 端 Agent 全关，不涉及 rootfs

---

## 六、Cocoon AI OS 1.0 相对 Debian 13.8 的改动

### 开放化（`openup.sh`）
| 项 | Debian 13.8 默认 | Cocoon AI OS |
|---|---|---|
| apt 沙箱用户 | `_apt` | `root` |
| 弱签名仓库 | 拒绝 | 允许 |
| 降级安装 | 拒绝 | 允许 |
| 移除 essential | 拒绝 | 允许 |
| sudo use_pty | 开启 | 关闭 |
| sudo requiretty | 开启 | 关闭 |
| umask | 022 | 022（显式锁死） |
| USERGROUPS_ENAB | yes | no |
| pam_umask | 加载 | 已摘除 |
| apparmor / snapd / ufw / auditd | 部分存在 | 全部 purge |
| systemctl | 真 systemd | 空转 stub |
| /tmp /var/tmp /dev/shm | 1777 | 1777（显式） |

### 改名（`rebrand.sh`）
| 文件 | 内容 |
|---|---|
| `/etc/os-release` | `PRETTY_NAME="Cocoon AI OS 1.0"`, `ID=cocoon`, `ID_LIKE=debian` |
| `/usr/lib/os-release` | 同上（规范正本） |
| `/etc/issue` / `issue.net` | Cocoon AI OS 1.0 |
| `/etc/motd` | ASCII banner + 提示 |
| `/etc/hostname` | `cocoon` |
| `/etc/lsb-release` | DISTRIB_ID=CocoonAIOS |
| `/etc/cocoon-release` | 版本 + 基线 + 构建时间 |
| `/etc/dpkg/origins/cocoon` | vendor 品牌，`Parent: Debian` |
| `/etc/profile.d/00-cocoon-env.sh` | PS1 + 环境变量 |

**故意不改的**：
- `/etc/debian_version` → 保持 `13.8`，apt/dpkg 靠它判断基线
- `dpkg` 数据库里的包 vendor → 不改，否则 apt 认为所有包都来自未知源

---

## 七、systemctl 假 stub 说明

proot 里没有 PID 1 的 systemd，真 `systemctl` 必然报：
```
System has not been booted with systemd as init system (PID 1). Can't operate.
```

但**大量包的 postinst 会调它**，`command not found` 会让 `dpkg` 直接失败。所以放一个假货：

```sh
case "$1" in
  is-active|is-enabled) echo "inactive"; exit 3 ;;   # 关键：exit 3
  status) echo "..."; exit 0 ;;
  *) exit 0 ;;                                        # start/stop 全假成功
esac
```

| 调用 | 返回 | 为什么 |
|---|---|---|
| `is-active` / `is-enabled` | `inactive` + **exit 3** | 让脚本走「服务没跑，直接启动二进制」分支。**不能返回 0**，否则脚本认为服务已在跑，永远不启动 |
| `status` | 一行文本 + exit 0 | 只给人看，返回 0 避免脚本中断 |
| `start` / `stop` / `enable` / `daemon-reload` | exit 0，什么都不做 | 假成功，postinst 拿到 0 继续，包能装完 |

**用户想跑服务只能手动拉起**（所有容器都这样，包括 Docker 官方镜像）：
```bash
nohup nginx > /var/log/nginx.log 2>&1 &
# 或装 supervisor / 写自己的 init 脚本
```

---

## 八、踩坑记录

1. **i386 必须降 bookworm**：Debian 13 trixie 把 i386 降为部分架构（只留 wine/steam 用的库），`debootstrap i386 trixie` 直接失败。
2. **`--second-stage` 前必须先放 qemu**：跨架构时 `qemu-*-static` 必须在 `chroot /debootstrap/debootstrap --second-stage` 之前拷进去，顺序反了报 `Exec format error`。
3. **binfmt_misc 必须注册**：runner 上装完 `qemu-user-static` 后要确认 `/proc/sys/fs/binfmt_misc/` 里有对应条目。
4. **mount 必须 trap 清理**：`/proc` `/sys` `/dev` bind 到 rootfs 后，脚本中途失败不 umount 会让后续 CI step 卡住。
5. **`APT::Sandbox::User "root"` 是 proot 下的硬需求**：`_apt` 用户在没有真 uid 隔离的环境里 `setgroups` 失败，apt 报 `Could not switch to _apt`。
6. **不要改 `debian_version`**：改了之后 apt 会认为系统版本与源不匹配，`apt update` 直接报错。
7. **`compression-level: 0`**：产物已是 xz，upload-artifact 再压一遍纯浪费时间。
8. **`rm -f "$ROOTFS"/usr/bin/qemu-*-static`**：`*` 不能放在引号里，否则 glob 不展开。
9. **`is-active` 必须返回 exit 3**：返回 0 会让 postinst 以为服务已在运行，跳过启动逻辑。