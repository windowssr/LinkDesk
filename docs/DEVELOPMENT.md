# 开发说明

## 目录与运行结构

- `Sources/`：SwiftUI / AppKit 主界面、扫码、手机导航、贴边启动条和快捷入口。
- `Sources/CaptureWorker.swift`：使用同一签名可执行文件启动的短时取景进程；每次截图完成后退出，避免常驻界面进程持有取景状态。
- `Native/NetworkHelper.swift`：稳定身份的本地网络助手与独立 ADB 服务。
- `Native/MirrorWindow.m`：仅加载到应用自带的 scrcpy，处理投屏窗口置顶与取消置顶。
- `Widgets/`：WidgetKit 中号桌面小组件，通过限定的 `linkdesk://` 操作唤起应用。
- `backend/`：Python 标准库服务，处理 ADB、无线调试发现与配对、传输任务和 LocalSend v2 协议。
- `android/`：安卓配套 App、扫码预览、后台连接服务、文件传输和原始第三方许可。
- `relay/`：独立 Node.js / ws 转接服务与 Docker Compose 部署文件。
- `protocol/`：Swift 与 Java 通用的公开加密测试向量。
- `Resources/`：应用、助手、小组件的元数据和图标。
- `tools/`：固定依赖下载、项目签名、图标与演示图生成脚本。
- `tests/`：协议、传输、导航、置顶、无线发现和微信交接测试。

主界面通过回环地址和每次启动生成的令牌访问后端。独立 ADB 服务避免占用或关闭用户已有的 ADB 服务。USB / Wi-Fi 调试操作基于系统调试授权；远程测试版使用独立配对与安卓无障碍权限，不开放公网 ADB。

## 构建

```sh
./build.sh
```

要求 Apple Silicon、macOS 14+ 和 Apple Command Line Tools。脚本调用系统 `/usr/bin/python3`，不安装 pip、npm 或 Homebrew 包。首次联网构建获取官方 scrcpy ARM64 压缩包并验证 SHA-256，只提取白名单内的普通文件，不接受压缩包中的链接或任意路径。

生成物在 `build/LinkDesk.app`，包含网络助手、WidgetKit 扩展、scrcpy 和 ADB。临时编译缓存 `.build-cache/`、下载缓存 `.downloads/` 均可删除，后续构建会重新生成。

项目使用 `.signing/` 内独立的本地开发签名身份。不要提交、复制到仓库或分享该目录。更换签名身份或安装路径可能需要重新授权系统权限。签名脚本会在结束时恢复用户原有的钥匙串搜索列表，不添加系统信任。

小组件扩展使用 Foundation 的 `_NSExtensionMain` 入口。更新应用时保持 bundle ID 和签名身份稳定，并同步更新主应用与扩展的构建版本。安装到 Applications 目录并实际启动一次后，系统才可能在小组件库中展示它；不要在普通更新时注销已有扩展，以免影响桌面上的小组件。

## 验证

构建后可运行不连接手机的原生检查：

```sh
build/LinkDesk.app/Contents/MacOS/LinkDesk --self-test
build/LinkDesk.app/Contents/MacOS/LinkDesk --navigation-self-test
build/LinkDesk.app/Contents/MacOS/LinkDesk --widget-link-self-test
build/LinkDesk.app/Contents/MacOS/LinkDesk --launcher-self-test
build/LinkDesk.app/Contents/MacOS/LinkDesk --capture-worker-self-test
```

它们分别验证二维码图像识别、导航条布局、受限 URL 入口、四边贴靠几何和取景请求参数。布局检查包含负坐标的副显示器、边界限制与收起后的实际点击范围。

后端检查：

```sh
python3 tests/navigation.py
python3 tests/mirror_pin.py
python3 tests/native_mirror.py
python3 tests/mdns.py
python3 tests/wireless.py
python3 tests/transfers.py
python3 tests/wechat.py
```

上述测试使用隔离环境、模拟设备或本地协议端点。`native_mirror.py` 编译真实的原生置顶模块，在不可见的自有窗口上验证置顶、取消置顶和 JSON 布尔回执，不连接手机。后端兼容旧版模块返回的整数 `0/1`，并将它们归一为布尔值；外部置顶请求仍严格要求 `true/false`，回执必须匹配当前进程与请求。

`tests/integration.py` 启动本地 HTTPS 端点；运行前退出正在运行的 LinkDesk，避免局域网接收端口冲突。

`tests/integration.py --usb` 和 `tests/phone_roundtrip.py` 涉及真实手机，不应在没有用户准备好设备时运行。微信交接的模拟测试不代表完整实机兼容；不同微信版本的相册布局仍需人工验证。

## 取景生命周期

UI 进程只计算扫码框对应的屏幕区域，通过同一签名程序的短时子进程执行 ScreenCaptureKit 截图。macOS 26+ 使用专用截图配置，更早版本使用截图兼容接口。每次图片通过匿名管道返回后，取景进程立即退出；不会创建常驻录屏流，也不会将普通取景图片写入磁盘。

关闭扫码框、退出应用或切换到其他应用时，会停止定时取景并结束正在执行的取景子进程。回到扫码框可继续扫描。这用于减少对微信等应用录屏隐私保护机制的干扰；微信的截图与隐私设置仍由微信自身管理。

## 生成 README 配图

```sh
zsh tools/make-screenshots.sh
```

此工具编译应用的真实 View，并填充明确的演示设备和文件数据；网络请求全部由进程内的演示协议拦截。窗口离屏渲染，不启动后端、不读取用户显示器、不连接手机、不读取私人文件，也不会弹出应用主窗口。输出到 `docs/screenshots/`。

这些图片用于说明布局与操作入口，不代表真实传输测速或真实手机截图。更新界面后可以重新生成并人工查看 PNG，确认文字与按钮没有裁切。

## 许可与发布

自有代码为 MIT；第三方工具不收入源码仓库，构建时获取官方版本。对应许可、notices 和固定来源清单位于 `Resources/ThirdParty`。

发布二进制前运行 `python3 tools/prepare-third-party.py`，收集并校验对应源码和 ADB notices；提交发布输入后，运行 `python3 tools/package-release.py`。打包工具使用已有的 `build/LinkDesk.app`，向副本补充许可与构建信息，再签名、压缩并验证解压后的签名。它不会替换或重启正在使用的应用。修改程序源码后应先重新运行 `./build.sh`，再打包。

产物位于 `build/releases/v版本号/`：Mac 应用 ZIP、第三方对应源码 ZIP 与 `SHA256SUMS.txt`。发布时应将这三个文件一起上传至相同 Release。当前发行使用项目开发签名，尚未经过 Developer ID 签名和 Apple 公证；安装说明应准确注明 Python 3 / Command Line Tools 要求。

## 打包包含安卓与服务器的测试版

先构建和提交发布输入，再构建一次安卓 APK，以记录干净提交的构建信息。`build/LinkDesk.app` 应对应相同源码的 Mac 构建。

```sh
python3 android/build.py
python3 tools/package-release.py --release-tag v0.3.0-beta.1 --apk build/LinkDeskCompanion.apk --relay
```

输出目录为 `build/releases/v0.3.0-beta.1/`，包含 Mac ZIP、签名 APK、转接服务 ZIP、对应第三方源码 ZIP 与校验文件。转接包只使用明确的文件白名单，不含 `.env`、配对数据、证书、日志或运行缓存。测试版使用 GitHub prerelease 标记；后台长连接的未完成实机验收应在发布说明中注明。
