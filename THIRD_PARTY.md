# 第三方组件说明

## scrcpy 5.0.1

- 上游项目：[Genymobile/scrcpy](https://github.com/Genymobile/scrcpy)
- 官方版本：[v5.0.1](https://github.com/Genymobile/scrcpy/releases/tag/v5.0.1)
- 下载文件：`scrcpy-macos-aarch64-v5.0.1.tar.gz`
- SHA-256：`33611e51977a8289e2e124b220f727895181ef2eb9060e0987a4dc2db9cf0d6b`，已与同一发行版的官方 `SHA256SUMS.txt` 核对。
- scrcpy 使用 Apache License 2.0。其原始 `LICENSE` 随官方压缩包获取，并由构建脚本复制到应用的 `Contents/Resources/tools/LICENSE`。
- ADB 和发行包中的其他依赖继续使用各自许可证；LinkDesk 的 MIT 许可证不替代这些许可。

源码仓库不包含下载后的 scrcpy、scrcpy-server 或 ADB 二进制。`tools/fetch-deps.py` 在本地构建时从官方发行地址获取并校验它们。LinkDesk 未修改 scrcpy 的功能源码，额外的原生包装负责应用标识、图标和窗口置顶。

如发布包含第三方二进制的安装包，应先收集对应版本全部组件的许可证与 notices。当前仓库发布范围为自有源码、文档及演示界面图片。

## LocalSend v2 协议

- 公开规范：[localsend/protocol](https://github.com/localsend/protocol)
- LinkDesk 根据协议独立实现 HTTPS 文件传输与 UDP 发现，未复制 LocalSend 的 Flutter 界面或应用源码。
- 本项目不是 LocalSend 官方客户端。兼容性仍在验证，详见 README 中的边界说明。

## Apple 框架

界面、窗口、截图、二维码识别和桌面小组件使用系统提供的 AppKit、SwiftUI、ScreenCaptureKit、CoreImage、Vision、WidgetKit 等框架，遵循相应平台条款。

## 项目图标与文档配图

应用图标由本项目的 `tools/make-icon.swift` 绘制。文档配图由项目 View 和演示数据离屏渲染，随自有代码采用 MIT 许可证。
