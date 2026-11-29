# 第三方组件说明

## scrcpy 5.0.1

- 上游项目：[Genymobile/scrcpy](https://github.com/Genymobile/scrcpy)
- 官方版本：[v5.0.1](https://github.com/Genymobile/scrcpy/releases/tag/v5.0.1)
- 下载文件：`scrcpy-macos-aarch64-v5.0.1.tar.gz`
- SHA-256：`33611e51977a8289e2e124b220f727895181ef2eb9060e0987a4dc2db9cf0d6b`，已与同一发行版的官方 `SHA256SUMS.txt` 核对。
- scrcpy 使用 Apache License 2.0。其原始 `LICENSE` 随官方压缩包获取，并由构建脚本复制到应用的 `Contents/Resources/tools/LICENSE`。
- ADB 和发行包中的其他依赖继续使用各自许可证；LinkDesk 的 MIT 许可证不替代这些许可。

源码仓库不包含下载后的 scrcpy、scrcpy-server 或 ADB 二进制。`tools/fetch-deps.py` 在本地构建时从官方发行地址获取并校验它们。LinkDesk 未修改 scrcpy 的功能源码，额外的原生包装负责应用标识、图标和窗口置顶。

当前 Release 随附第三方二进制，其许可与 notices 保存在应用的 `Contents/Resources/ThirdParty`，源码仓库中的原件位于 [Resources/ThirdParty](Resources/ThirdParty)。ADB 的官方 `NOTICE.txt` 已完整保留，并核对其发行包中的 ADB 与所用二进制一致。

官方 macOS 静态版还使用 FFmpeg 9.0.2（LGPL-2.1-or-later）、libusb 1.0.30（LGPL-2.1-or-later）、SDL 3.4.18（zlib）、dav1d 1.5.4（BSD-2-Clause）与 zlib 1.3.2（zlib）。FFmpeg 的上游配置没有启用 GPL 或 nonfree 选项。

每个二进制发行版在同一 [GitHub Release](https://github.com/windowssr/LinkDesk/releases) 提供 `LinkDesk-v版本号-third-party-sources.zip`，包含 scrcpy 与上述库的完整对应源码；scrcpy 源码中保留了官方依赖与发行构建脚本。请选择与安装包标签相同的源码附件。来源、固定版本和校验值见 [sources.json](Resources/ThirdParty/sources.json)，重新构建与替换说明见 [ThirdParty/README.md](Resources/ThirdParty/README.md)。

## LocalSend v2 协议

- 公开规范：[localsend/protocol](https://github.com/localsend/protocol)
- LinkDesk 根据协议独立实现 HTTPS 文件传输与 UDP 发现，未复制 LocalSend 的 Flutter 界面或应用源码。
- 本项目不是 LocalSend 官方客户端。兼容性仍在验证，详见 README 中的边界说明。

## Apple 框架

界面、窗口、截图、二维码识别和桌面小组件使用系统提供的 AppKit、SwiftUI、ScreenCaptureKit、CoreImage、Vision、WidgetKit 等框架，遵循相应平台条款。

## 项目图标与文档配图

应用图标由本项目的 `tools/make-icon.swift` 绘制。文档配图由项目 View 和演示数据离屏渲染，随自有代码采用 MIT 许可证。

## 远程连接测试版新增组件

- Node.js 24（MIT 及其随附许可），仅在独立转接容器中运行。
- ws 8.23.1（MIT），版本与完整性见 `relay/package-lock.json`；完整许可保留在容器的 node_modules/ws/LICENSE。
- Java-WebSocket 1.6.0（MIT）、SLF4J API 2.0.13（MIT）和 ZXing Core 3.5.4（Apache-2.0），仅用于安卓配套 App。版本、来源与 SHA-256 见 `android/dependencies.json`；原始许可见 `android/licenses/`，并随 APK 的 `assets/licenses/` 分发。

Android SDK 构建工具只用于本机构建，不打包到应用安装包中。APK 自有代码继续采用项目 MIT 许可。
