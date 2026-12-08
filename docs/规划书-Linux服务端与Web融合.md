# 规划书：Linux 服务端 + Web 瘦客户端（Host-Client 融合架构）

> **用途**：规划「Linux 服务 + Web 端」融合架构，作为后续开发的唯一执行蓝图
> **二代源码根**：`/storage/emulated/0/二代AgentPlatform-Flutter`
> **状态**：📋 规划（**主人定案：慢点做，不急**，等 Cocoon/Agent 主线稳了再启动）
> **提出日期**：2026-12-03（主人提出：web 编译有用，Linux 服务跑 GUI/Web，命令由服务接管中转）

---

## 0. 结论先行

| 项 | 决定 |
|---|---|
| 架构 | **Linux 服务端（Host）+ Web 瘦客户端（Client）**，Web 不再是孤立死端 |
| 核心思想 | Web 的工具执行全部**中转到 Linux 服务**执行；Web 只做显示层 |
| Web 产物 | `flutter build web` 产物由 Linux 服务直接托管（不单独部署） |
| 屏幕控制 | 控制状态/记录**保存在 Linux 服务**，Web 端可查（具体角色见 §3 待定项） |
| 节奏 | **慢做**——本轮不做，先落规划书，等主线稳定后按 §5 阶段推进 |
| 前置条件 | Agent 主线（terminal/文件工具）在 APK 端稳定运行；Cocoon rootfs 上机验证通过 |

---

## 1. 为什么做（动机）

### 1.1 Web 之前被砍的死结
- 主人 2026-12-02 铁律：「web 无法调用 agent 的命令，不是我们 apk 的初衷」→ Web 全砍
- 根因：Web 是沙箱环境，`dart:io` 不存在，终端/文件工具物理上跑不了

### 1.2 主人的解法（2026-12-03 提出）
> 「Linux 服务运行 gui 也就是 web，开启本地网页端口，网页端上面的控制也可以保存在 Linux 服务中，执行命令也可以由 Linux 服务进行接管中转」

- Linux 上跑虚拟桌面（Xvfb）操作体验极差 → **不跑桌面 GUI**
- 服务端跑 Web UI（本地端口）→ 任何设备浏览器打开即用
- **执行权在服务端**，Web 只是遥控器 → 死结解除

### 1.3 附带收益
| 收益 | 说明 |
|---|---|
| 任意设备接入 | 手机浏览器 / PC 浏览器 / 平板，零安装 |
| 一套代码 | `lib/` 六端共用，Web 与 Linux 只差执行通道注入 |
| 服务器常驻任务 | AI 在服务端跑长命令，关掉浏览器不中断（会话状态在服务端） |
| 屏幕控制审计 | 控制记录集中存档，Web 可回看 |

---

## 2. 目标架构

```
┌─────────── Linux 服务器（headless，无桌面）───────────┐
│                                                      │
│  Workspace2 Host（flutter build linux 二进制 + --serve）│
│  ├─ Shelf HTTP 服务（纯 Dart，无原生依赖）               │
│  │   ├─ /            → 静态文件 = flutter build web 产物 │
│  │   ├─ /api/agent/* → 工具执行中转                     │
│  │   │   ├─ POST /api/agent/terminal   {cmd} → Process │
│  │   │   ├─ POST /api/agent/read_file  {path}          │
│  │   │   ├─ POST /api/agent/write_file {path,content}  │
│  │   │   ├─ POST /api/agent/list_files {path}          │
│  │   │   ├─ POST /api/agent/screen_log {record}        │
│  │   │   └─ GET  /api/agent/screen_state               │
│  │   └─ /ws         → WebSocket：SSE 流式对话 + 工具输出  │
│  ├─ Agent 执行层                                        │
│  │   ├─ terminal: Process.run（服务本身是真 Linux，       │
│  │   │            无需 proot，天然全权限）                │
│  │   ├─ 文件工具: 服务本地 FS，工作区 = 服务端目录          │
│  │   └─ 状态存档: screen_control 记录落盘                 │
│  └─ 会话存储: 复用现有 ChatController + SessionStore      │
│                                                      │
└────────────── 127.0.0.1:8765（可配置，token 鉴权）──────┘
                        ↑ 浏览器
        手机 / PC / 平板 = Web 瘦客户端（flutter build web）
        AI 工具调用 → fetch('/api/agent/...') → 服务端执行
```

### 2.1 两端职责分界（铁律）

| 层 | Web 瘦客户端 | Linux Host |
|---|---|---|
| UI 渲染 | ✅ 全部 | ❌ 无 |
| AI 流式对话 | 直连后端 API（或经 Host 转发，见 §5 阶段3） | 可代理 |
| **工具执行** | ❌ 零执行权，只发 HTTP 请求 | ✅ 全部（shell/文件/状态） |
| 会话数据 | 轻量本地缓存（可选） | ✅ 权威存储 |
| 屏幕控制记录 | 只读展示 | ✅ 写入存档 |

### 2.2 与现有平台的关系

| 平台 | Agent 执行通道 | 变化 |
|---|---|---|
| Android APK | proot + Cocoon rootfs | 不变 |
| Linux 桌面（双击运行） | 本机 shell（DesktopShellExecutor） | 不变（非 --serve 模式时） |
| Linux **服务**（--serve） | 本机 shell + HTTP 中转 | 🆕 本规划 |
| Web 浏览器 | ~~无~~ → **HTTP 中转到 Host** | 🆕 本规划（复活） |
| Windows/macOS | 本机 shell | 不变 |

---

## 3. 拍板结果（2026-12-06 主人已定）

| # | 问题 | 拍板结果 |
|---|---|---|
| 总纲 | **Linux 端定位** | **启动本地网页服务：服务=终端后端，网页 UI=前台，启动后自动跳转浏览器。方案定死，实施排在后面轮次** |
| 总纲 | **web 构建** | 恢复 `flutter build web`（CI scaffold + build 并入 Linux bundle，见 §4.1） |
| 1 | screen_control 角色 | （按原倾向 A：纯记录存档；实施时再确认） |
| 2 | 监听范围 | （按原倾向 B：0.0.0.0 + token，凭据不进 git；实施时再确认） |
| 3 | AI API 直连 or 中转 | （按原倾向：阶段1 A 直连，阶段3 升 B；实施时再确认） |
| 4 | 端口 | 默认 8765，配置文件可改 |
| 5 | HTTPS | （按原倾向 B：服务只听 127.0.0.1，Apache 反代负责公网 TLS；实施时再确认） |

---

## 4. 技术实现要点

### 4.1 CI 改动（scaffold + build）
```yaml
# scaffold.sh: android,linux → android,linux,web（恢复 web 目标）
# build web 产物并入 Linux bundle：
flutter build web --release --dart-define=BUILD_CHANNEL=ci
# 产物 build/web/ 拷进 build/linux/<arch>/release/bundle/web/
# 服务启动时 webDir = 可执行文件同目录 web/
```

### 4.2 服务端入口（main_linux.dart 或 main.dart 参数化）
```dart
// Shelf 路由骨架（纯 Dart，linux/web 通吃）
final router = Router()
  ..get('/', _serveIndex)                    // web/index.html
  ..static('/web', 'web')                    // 静态资源
  ..post('/api/agent/terminal', _hTerminal)  // Process.run + 超时
  ..post('/api/agent/read_file', _hRead)     // 工作区沙箱内路径校验
  ..post('/api/agent/write_file', _hWrite)
  ..post('/api/agent/list_files', _hList)
  ..post('/api/agent/screen_log', _hScreenLog)
  ..get('/api/agent/screen_state', _hScreenState);
// 鉴权中间件：token 不匹配 → 401（token 来自服务端 config.json）
```

### 4.3 Web 端远程执行器
```dart
// lib/agent/remote_shell_executor.dart
class RemoteShellExecutor implements TerminalExecutor {
  // isAvailable: fetch('/api/agent/ping') 200 即可用
  // run(cmd): POST /api/agent/terminal {command, timeout_ms}
  //           → {exit_code, stdout, stderr}
}
// 文件工具同理：RemoteFileBridge 实现 ToolRegistry 的文件读写分支
// main.dart: kIsWeb 时注入 Remote 系执行器（替换原「Web 零工具」铁律）
```

### 4.4 安全红线
| 红线 | 措施 |
|---|---|
| token 泄漏 | token 只存服务端 config.json（**绝不进 git/APK**），下发用一次性握手或 header |
| 路径逃逸 | 服务端文件 API 强制 resolve 后前缀校验 = 工作区根（与 APK 端 resolve 同语义） |
| 命令注入 | terminal 不走 shell 字符串拼接，`Process.run(shell, ['-c', cmd])` 与 APK 端一致（本来就是设计给 AI 的，不做白名单） |
| 无鉴权启动 | 缺 token 时只绑 127.0.0.1 并日志警告 |

### 4.5 铁律修订
`tool_registry.dart` 头部「Web 端永远返回空」的铁律将改为：
```
Web 端执行通道由 Host 提供（RemoteShellExecutor）；
无 Host（fetch 失败）时仍降级为纯对话——不硬凑。
```
原文注释保留，加修订记录。

---

## 5. 实施阶段（慢做，每阶段独立可发布）

| 阶段 | 内容 | 产出 | 依赖 |
|---|---|---|---|
| **P0（本轮）** | 本规划书落盘 + 导航登记 | 文档 | 无 ✅ |
| **P1** | CI 恢复 web 构建，产物并入 Linux bundle（仅产物，功能未接） | workflow 改 ~30 行 | 无 |
| **P2** | Host：Shelf 服务骨架（静态托管 + token 鉴权 + /api/agent/ping） | 服务能起、网页能开 | P1 |
| **P3** | Host：terminal / 文件三工具中转实装 | Web 端 AI 能操作服务端 shell/文件 | P2 |
| **P4** | Web 端：RemoteShellExecutor + RemoteFileBridge 注入，铁律修订 | Web 端 Agent 完整可用 | P3 |
| **P5** | screen_control 记录存档 + Web 回看（按 §3-1 拍板结果） | 屏幕控制闭环 | P4 |
| **P6** | WebSocket 流式转发 + 会话权威存储迁服务端 | 多端同步同一会话 | P4 |
| **P7** | Apache 反代 + HTTPS + 官网入口挂链接 | 公网可用 | P4/P6 |

**节奏约定（主人 2026-12-03）：慢点做**。主线（Cocoon 上机验证 / Agent 工具补齐 P0 批次 / APK 发版）优先，本规划每完成一阶段更新本文档状态列。

---

## 6. 风险与预案

| 风险 | 预案 |
|---|---|
| 服务器 3.6GB 内存跑 Flutter Host | Host 是单个 AOT 二进制，内存占用 ~80-150MB，实测后再定；不行就换从机 159.138.35.30 |
| Web 端 API Key 暴露（浏览器可见） | 阶段3 升 B 方案：Key 只存 Host，浏览器拿短期 session token |
| 流式 SSE 经双跳延迟 | P3 先直连后端（现状链路），P6 才改 WebSocket 转发，性能无回退 |
| flutter web 体积 | 主线程关闭 web 后再开，产物 ~5-8MB gzip，可接受；不放 APK，只进 Linux bundle |

---

## 7. 恢复后 30 秒自检（未来动工时用）

```bash
# 1. 本规划书在不在
cat docs/规划书-Linux服务端与Web融合.md | head -20
# 2. 上次进行到哪个阶段（看本文档 §5 表格状态列）
grep -n 'P[0-9]' docs/规划书-Linux服务端与Web融合.md
# 3. scaffold.sh 当前支持的目标
grep 'scaffold.sh' .github/workflows/flutter-build.yml
# 4. web 产物是否已在 CI 产物里
ls build/web/ 2>/dev/null || echo 'P1 未完成'
```

---

## 8. 变更记录

| 日期 | 变更 | 备注 |
|---|---|---|
| 2026-12-03 | 初版落盘（主人提出架构方向，猫娘整理成规划） | 慢做，主线优先 |