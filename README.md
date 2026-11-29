# LinkDesk

**把安卓投屏、文件互传和屏幕扫码，放进一个轻巧的 Mac 工具箱。**

原生 SwiftUI / AppKit 界面，USB 和 Wi-Fi 都能连接。平时从菜单栏、桌面小组件或屏幕边缘的快捷条唤起，需要时再打开主窗口。

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-24292f) ![Apple Silicon](https://img.shields.io/badge/Apple_Silicon-arm64-087b6b) ![MIT](https://img.shields.io/badge/license-MIT-087b6b)

![LinkDesk 连接手机界面](docs/screenshots/connection.png)

> 图片由应用的真实界面组件配合演示数据渲染，设备名、文件和传输进度均为示例。没有包含真实聊天、配对凭据或手机内容。

> **v0.3.0-beta.1 公开测试版**：新增安卓配套 App、局域网优先与公网加密转接。[Mac 安装包](https://github.com/windowssr/LinkDesk/releases/download/v0.3.0-beta.1/LinkDesk-v0.3.0-beta.1-macos-arm64.zip) · [安卓 APK](https://github.com/windowssr/LinkDesk/releases/download/v0.3.0-beta.1/LinkDeskCompanion-v0.3.0-beta.1-android.apk) · [服务器转接包](https://github.com/windowssr/LinkDesk/releases/download/v0.3.0-beta.1/LinkDesk-v0.3.0-beta.1-relay.zip) · [版本说明](https://github.com/windowssr/LinkDesk/releases/tag/v0.3.0-beta.1)。手机后台长连接仍待完整实机验收，使用前请阅读 [远程连接说明](docs/REMOTE.md)。v0.2.0 稳定包继续提供。

## 能做什么

- **安卓投屏与控制**：基于 scrcpy，支持 USB 和 Android 无线调试；可用键鼠操作，带返回、主页、最近任务和置顶按钮。
- **双向传文件**：从 Mac 发送到手机 Download，浏览手机目录并保存到 Mac；显示进度、速度、成功或失败结果，失败可重试。
- **透明取景扫码**：窗口外框保持清晰，中央区域透明；拖动顶栏对准二维码，拖动边框调整大小，识别时有扫描线和成功反馈。
- **随手可用的入口**：菜单栏、macOS 桌面小组件、可贴靠屏幕四边的启动条。鼠标移入展开，移开约半秒收起。
- **远程连接（测试版）**：配套 App 扫码配对；同网优先加密直连，跨网络通过自建服务器转接，带省流画面、导航和文件传输。
- **本地功能免服务器**：二维码使用 Apple Vision 本机识别；USB / Wi-Fi 调试控制使用 ADB，无需 LinkDesk 账号。远程功能需要自行部署转接服务。

## 快速开始

支持 **Apple Silicon Mac、macOS 14 或更新版本**。Intel Mac 暂未适配。安卓投屏使用 scrcpy；无线调试配对需要 Android 11 或更新版本。

### 下载安装（稳定版）

从 [GitHub Release](https://github.com/windowssr/LinkDesk/releases/latest) 下载 `LinkDesk-v0.2.0-macos-arm64.zip`。解压后将 `LinkDesk.app` 拖入「应用程序」，启动后从菜单栏或屏幕边缘的绿色窄条打开功能。Gitee 镜像同步源码与版本标签，软件附件目前托管于 GitHub Release。

当前版本的后端使用 `/usr/bin/python3`。如果电脑尚未安装 Apple Command Line Tools，请先在终端运行 `xcode-select --install` 完成安装；无需完整 Xcode，也无需编译本项目。

此版本使用项目开发签名，尚未经过 Apple 公证。首次打开如被系统拦截，可在确认下载来源后，按 [Apple 的说明](https://support.apple.com/zh-cn/102445) 到「系统设置 → 隐私与安全性 → 仍要打开」授权此应用。Release 同时提供 `SHA256SUMS.txt` 校验文件。

安装包使用 scrcpy，以及其静态链接的 FFmpeg（LGPL-2.1-or-later）、libusb 等组件；完整许可包含在应用的 `Contents/Resources/ThirdParty`。对应源码与上游构建脚本见同一 Release 的 `LinkDesk-v0.2.0-third-party-sources.zip`，详情见 [第三方说明](THIRD_PARTY.md)。

### 从源码构建

先安装 Apple Command Line Tools（包含 Swift、Clang 和 Python 3），不需要完整 Xcode：

```sh
xcode-select --install
```

下载源码并构建：

```sh
git clone https://github.com/windowssr/LinkDesk.git
cd LinkDesk
./build.sh
open build/LinkDesk.app
```

也可以从 [Gitee](https://gitee.com/windowssr/LinkDesk) 下载源码，或双击项目里的 `启动 LinkDesk.command`。首次构建会下载官方 scrcpy 5.0.1 ARM64 发行包，校验固定的 SHA-256 后再解压。后续构建复用本地依赖。

构建脚本为当前项目生成独立的本地签名身份，用于保持应用身份稳定。私有签名文件只保存在被 Git 忽略的 `.signing/` 中，不能上传或分享。本地构建及当前 Release 均使用开发签名，尚未经过 Apple 公证。

启动后从菜单栏的 LinkDesk 图标选择「打开 LinkDesk」。首次屏幕扫码时，按提示在系统设置中允许屏幕录制；无线连接和局域网互传需要允许本地网络访问。

### USB 连接：插线后直接用

1. 用支持数据传输的线连接手机与 Mac。
2. 在手机「开发者选项」开启「USB 调试」。尚未启用开发者选项时，通常可在「关于手机」连续点击版本号开启。
3. 在手机弹窗允许这台电脑，然后在 LinkDesk「连接手机 → USB」打开投屏。

以后通常插线即可连接，无需在手机安装 LinkDesk 应用。不同品牌的开发者选项入口略有不同。

### Wi-Fi 连接：首次配对，以后重连

1. 手机与 Mac 连接同一 Wi-Fi，手机开启「开发者选项 → 无线调试」。
2. 在 LinkDesk 选择「Wi-Fi 无线连接」。
3. 手机打开无线调试里的「使用二维码配对」，扫描 LinkDesk 当前显示的连接码。这里使用系统的无线调试入口。
4. 配对完成后等待连接，再打开投屏或传文件。

部分路由器会拦截设备发现，部分手机也可能不广播连接入口。可在界面填入手机**无线调试主页**显示的 IP 和端口；主页连接端口与六位配对码弹窗的配对端口不同。已配对却连接被拒绝时，可关闭再打开手机的无线调试，使用刷新后的连接地址，无需反复删除配对。

### 公网远程连接（v0.3.0-beta.1）

下载本页上方的 Mac 测试版与安卓 APK，并部署对应的转接服务。Mac 在「远程 / 自动」中配置自己的服务器，手机用配套 App 扫描配对码。相同局域网且认证直连可用时优先直连，其他情况使用服务器；两种通道均由客户端加密。

安卓端需要用户启用远程操作权限。后台常驻还需要允许后台电池运行，荣耀等系统可能需要单独允许后台活动。新增保活处理尚未完成这一轮实机验收，不能据此承诺所有机型后台不断连。安装步骤、当前限制和服务器部署见 [远程连接说明](docs/REMOTE.md)。

## 三个日常用法

### 1. 识别电脑屏幕上的二维码

从快捷条、小组件或菜单栏打开「扫码」。主界面会收起，将扫码框拖到二维码上，必要时拖动边框放大。扫码在本机进行，识别后可以复制内容、打开网页，或把二维码图片发到已连接手机。

![透明扫码框，对准示例二维码](docs/screenshots/scanner.png)

选择复制、打开链接或发送等操作后，扫码窗口会退出，避免继续挡在屏幕顶层。「继续扫描」用于识别下一个二维码，也可直接选择图片识别。

**关于微信等应用专用码：** 通用扫码只能解出二维码内容，无法代替对应应用的身份认证。「用手机微信识别」是实验功能，会把取景图片交给已连接安卓手机上的微信，并打开电脑投屏供你继续操作；不代表可以脱离手机完成任意微信扫码登录。登录、支付或发送确认均由用户操作。手机相册界面存在版本差异，自动选择图片并未完成全面实机验证。

### 2. 把 APK 发给手机，把图片取回 Mac

打开「文件互传」，选中已连接的安卓手机，把 APK 或文档拖入主窗口，或点「选择文件并发送」。文件保存到手机 Download，发送文件本身不会自动安装 APK。

反向传输时，浏览手机的 Download、DCIM、Pictures 或 Documents，选中文件并指定 Mac 保存位置。传输队列显示进度与速度，完成后可在 Finder 中查看；失败时保留原因和重试入口。

![文件互传、进度和完成反馈](docs/screenshots/transfers.png)

USB 与已配对的 Wi-Fi 无线调试均支持双向传输，会避免直接覆盖同名文件。另有实验性的 LocalSend v2 协议互传实现，可供同一局域网中的兼容客户端使用；已通过独立接收端测试，尚未完成手机官方 LocalSend 客户端的完整互通验收。

### 3. 边工作边看手机，入口随用随开

打开投屏后，使用跟随窗口的导航条返回、回到手机桌面或切换最近任务。点「置顶」可让投屏留在其他窗口上方，再点一次取消。

快捷启动条可以拖到屏幕左、右、上、下边缘。贴边后收成窄条，鼠标移入展开，移开约半秒收起；按住拖动时不会收起。拖离边缘则保留为浮动条，也可以右键指定贴靠方向。菜单栏和主界面都可以显示或隐藏启动条。

![启动条收起与展开的界面示例](docs/screenshots/launcher.png)

更喜欢桌面入口，可以将构建的 `LinkDesk.app` 放入 `~/Applications` 或系统「应用程序」目录，退出旧进程后从该位置启动一次，再在桌面空白处右键 →「编辑小组件」，搜索 **LinkDesk**，添加中号快捷小组件。

![LinkDesk 原生桌面小组件预览](docs/screenshots/widget.png)

小组件提供扫码、投屏和传文件入口，不常驻屏幕顶层。应用更新后若系统暂未显示小组件，先确认已从安装位置启动新版，再重新打开小组件库。

## 隐私与当前边界

- 透明扫码仅在取景时读取对应屏幕区域，切换到其他应用时暂停；关闭扫码框时结束取景进程。使用 Apple Vision 本地识别。处理微信专用码时，需主动选择将图片发送到手机。
- USB / Wi-Fi 调试通过用户授权的 ADB 访问手机；远程测试版使用配套 App，只能读取主动共享的文件，控制需要用户启用安卓远程操作权限。无需 root，授权和配对均可撤销。
- Mac 下载文件默认保存在 `~/Downloads/LinkDesk`；运行日志、配对与服务数据位于 `~/Library/Application Support/LinkDesk`。
- 本机控制接口仅绑定回环地址，使用每次启动生成的令牌；局域网文件接收包含确认步骤。
- LinkDesk 是独立项目，未复制 LocalSend 的 Flutter 界面或应用代码，也不是 scrcpy、LocalSend 或微信的官方产品。

## 开发与贡献

原生界面使用 SwiftUI / AppKit；屏幕取景与识别使用 ScreenCaptureKit / Vision；Python 标准库后端负责 ADB、发现、文件任务和 LocalSend 协议。WidgetKit 提供桌面小组件。

源码结构、测试命令、截图生成和签名说明见 [开发说明](docs/DEVELOPMENT.md)。欢迎通过 Issue 提供 macOS、安卓版本与可复现步骤；提交日志前请移除设备标识、IP、令牌和文件路径等私人信息。

本项目自有代码采用 [MIT License](LICENSE)。scrcpy、ADB 及其他第三方组件继续适用各自许可证，详见 [第三方组件说明](THIRD_PARTY.md)。
