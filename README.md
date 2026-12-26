# Cocoon AI · Agent Platform

把完整开发工具链装进口袋：内置 IDE 编辑器、对话专属工作区、公共 GitHub 工作流、远程 SSH 工作区、多系统终端与 AI 工具模块分块开关。

- **平台**：Android（arm64-v8a / armeabi-v7a / x86_64）、Windows（x64 / ARM64）、Linux（x64 / ARM64）、macOS
- **官网**：https://app.agentpad.ddns.ge
- **当前版本**：2.0.2 (104)
- **开源协议**：[MIT](LICENSE) —— 可商用、可修改、可闭源二次开发，分发时请保留版权与许可声明（标明出处）。

## 主要功能

- **内置 IDE**：底栏 `</>` 直达，侧边栏文件树挂在「当前对话工作区根目录」（每对话独立），多 Tab + 17 种语法高亮；手机侧滑抽屉 / 桌面三栏可拖拽布局。
- **AI ↔ IDE 联动**：8 个 `ide_*` 工具让 AI 直接读写编辑器缓冲，实时刷新 + 一键撤销审阅条；网页零构建预览、Android 布局直出预览、完整 APK 打包。
- **工具模块分块**：10 个模块独立总开关，关掉的模块不发给模型，缩短工具提示词。
- **公共工作流**：8 个服务端 `wf_*` 接口 + 3 个 AI 工具，公共 CI 仓库每人一条独立分支，快照一键恢复，GitHub 令牌只在服务器。
- **远程工作区**：内置纯 Dart SSH/SFTP 协议栈（不依赖终端安装 ssh），9 个 `remote_*` 工具，主机指纹首次信任 + 变更拦截。
- **思考预览**：对齐 Operit2 preview.49 单行横向 Ticker + 增量清理缓冲。
- **多系统终端**：proot 多 rootfs + xterm 渲染 + 编译工具链（aapt2 / ecj / d8 / apksigner）。

## 构建

GitHub Actions 自动构建全平台产物（`.github/workflows/flutter-build.yml`），支持 `push` 与 `workflow_dispatch`。

```bash
flutter pub get
flutter run
```

## 许可

[MIT License](LICENSE) · Copyright (c) 2026 Cocoon AI / Agent Platform Contributors

允许商用、修改、分发与闭源使用；唯一要求是分发时保留版权声明与许可文本。
