# 拾流 · Apple 客户端

SwiftUI 原生工程，最低 iOS 17、macOS 14。只处理用户有权保存的点播视频。不会复制浏览器 Cookie、关闭证书校验或移除 DRM。浏览器能播放的页面可能需要重新授权。

## 生成工程

在 macOS 上安装 Xcode 15 或更新版本及 XcodeGen。进入 `apple/` 执行以下命令。

```sh
brew install xcodegen
xcodegen generate
open StreamPick.xcodeproj
```

在 `project.yml` 中按需替换应用标识和 `APP_GROUP_ID`。给应用与其扩展选同一开发团队，注册 App Group 并在对应的 provisioning profile 中启用。修改标识时保持扩展 Bundle ID 以宿主应用 ID 加点号开头，Safari 的 `background.js` 也要使用对应的 Mac 应用标识。修改工程配置后重新生成工程。

- 运行 `StreamPickMobile` 会嵌入 `StreamPickShare`。
- 运行 `StreamPickMac` 会嵌入 `StreamPickSafari` 和命令行宿主 `StreamPickHost`。桌面端按非沙盒发行设计，发布前需要开发者签名、公证及依赖许可复核。
- 已配置 Darwin SDK、Swift、链接器及 ldid 的 WSL 环境可用 `python3 -X utf8 build-wsl.py` 交叉编译 ARM64 开发包，输出到仓库的 `dist/`。临时签名不能替代 iOS 真机的描述文件或正式签名，也无法保证系统授予 App Group 权限。

## 抖音公开视频

iPhone、iPad 和 Mac 都能粘贴含链接的分享文案，也支持抖音短链和作品页。iOS 分享菜单可发送网址或文字，Mac 支持拖入网址或文字。应用从公开分享页读取该作品的原始播放地址，保留来源水印。链接过期后重试时会重新解析。直播、图文和需登录的作品不在支持范围内。

## 设置、检查更新和反馈

在 Mac 应用菜单中或侧栏底部打开「设置」。在 iPhone、iPad 主界面右上角点击齿轮打开「设置」。设置页显示当前版本和构建号，本次版本为 `0.0.3`（构建 `6`）。

「下载完成后自动转为 MP4」默认关闭，开关保存在本机。开启后，后续下载的普通视频通过校验时会保留原件并另存 MP4，已有 MP4 和 iOS 的 HLS 离线包会跳过转换。转换可取消，失败时仍可使用原件。导出「原格式」会直接复制原文件。

在设置页点击「检查更新」后，应用查询 GitHub 最新稳定版，按数字逐段比较 `v0.0.3` 格式的标签和本机版本。后续发布时同步提高 `project.yml` 中的 `MARKETING_VERSION` 和 `CURRENT_PROJECT_VERSION`，仅改构建号不会提示更新。[GitHub 最新稳定版](https://github.com/sunqing37/StreamPick/releases/latest)

- Apple 芯片 Mac 可点击「下载 Mac 更新包」。应用从对应标签下载 `StreamPick-mac-arm64.zip`，核对 GitHub 提供的 SHA-256 后，保存到「下载」并在访达中显示。请先结束下载任务并退出拾流，再解压，将 `StreamPickMac.app` 拖回原位置，确认替换并重新打开。校验仅验证下载内容，系统仍会检查签名和公证。开发包可能被 macOS 拦截。
- iOS 正式分发时，在 `project.yml` 的 `targets.StreamPickMobile.info.properties` 中将 `UpdateURL` 设为真实的 App Store 或 TestFlight HTTPS 链接并重新构建。用户可跳转到对应渠道，能否更新以该渠道实际提供的版本为准。
- 未配置分发链接时，iOS 提供 GitHub 发布页入口。开发者需在电脑上下载 `StreamPick-ios.ipa`，为主应用和扩展使用原团队、应用标识及匹配的描述文件重新签名后覆盖安装。iOS 无法直接从发布页安装开发包。

点击「意见反馈」会打开 GitHub 新建 Issue 页面，仅预填平台、版本和构建号。用户可以编辑内容并自行提交公开反馈。[GitHub 反馈入口](https://github.com/sunqing37/StreamPick/issues/new)

## 应用内播放

首次打开时，在首页粘贴链接，点击「解析」。保存完成后，在「资料库」搜索视频并点击封面播放。封面从本地视频生成，显示时长或上次观看进度。系统播放器支持全屏、拖动进度、快进快退和 0.5 至 2 倍速。进度按任务保存在本机，下次打开自动续播，播完或移除记录后清除。

- iPhone 和 iPad 的「下载」页也可直接播放最近保存的视频。点视频右侧的更多按钮可导出或删除。HLS 离线包仅在应用内播放。
- Mac 在独立窗口播放，工具栏和键盘左右方向键可后退或前进 10 秒。优先播放该任务已生成且可读取的 MP4 副本。系统不支持原件编码时，可从「更多操作」用默认应用打开原件，或回到队列将它导出为 MP4 再播放。

## iPhone 和 iPad

从 Safari 系统分享面板选择「发送到拾流」，确认后打开主应用，在「来自分享」中选链接。也可以直接粘贴。解析器检查前 1 MiB 响应中的静态 video 和 source 地址，不执行网页脚本。建议使用 HTTPS，明文 HTTP 受系统网络安全策略限制。

- MP4、MOV 需有可识别的文件头并可被系统播放器读取。使用「导出到文件」选原格式、MP4、MOV 或 M4V，再在系统文件选择器中选位置。可转换的格式取决于 AVFoundation 和源视频，转换期间请保持应用在前台。自动转换的 MP4 存放在应用内，播放和导出 MP4 会优先使用此副本。删除应用内视频会一并删除此副本，已导出到「文件」的副本不受影响。
- 未加密 HLS 点播可选内置音轨的不同版本，使用 AVAssetDownloadURLSession 在系统分配的位置保存，完成后在应用内播放。没有导出按钮。含外置音轨、加密密钥、直播或过大清单的来源需要换用受支持的点播文件。
- 系统决定后台传输时机，强退、空间不足、过期链接均可能中断。重启后按任务标识核对系统任务和本地文件。普通文件有系统恢复数据时会尝试续传，其余情况重新创建任务。离线资产和后台唤醒仍需在已签名真机上验证。

## Mac

先安装 `brew install yt-dlp ffmpeg`。应用从 `/opt/homebrew/bin` 或 `/usr/local/bin` 读取 yt-dlp、ffmpeg 和 ffprobe。

1. 粘贴或拖入 HTTP(S) 链接，也可从菜单栏发送剪贴板地址。
2. Chrome / Edge 安装仓库提供的扩展，将应用放在固定位置，点击「连接 Chrome / Edge」注册当前用户的 Native Messaging 清单，重启浏览器。移动应用后重新连接。宿主为 `io.streampick.host`，仅允许扩展 `kopdcdobpahlbolbclhjkcinmmfdolok`。如需卸载连接，删除 `~/Library/Application Support/{Google/Chrome,Microsoft Edge}/NativeMessagingHosts/` 两个目录中的 `io.streampick.host.json`。
3. 在 Safari 设置中启用「拾流」，授予当前站点读取权限。点击扩展选择当前页或指定视频。显示「待导入」后打开主应用。Safari 只读取点击时页面中可见的媒体地址，不监听网络。
4. 解析后选画面和音轨，确认保存。单任务串行执行，优先使用用户选中的媒体地址。yt-dlp 只接收解析结果中的指定格式 ID。ffprobe 检查画面、可用的高度、音轨、时长和可比对的语言标签，校验通过才移入系统「下载」目录。没有音轨语言标签时无法独立确认语言。移除完成记录保留成片。
5. 在已保存的记录中点击「导出」，选择原格式、MP4、MOV、MKV、WebM 或 AVI，然后选择文件夹。重名时为新文件添加随机后缀。自动生成的 MP4 与原件保存在同一目录。转换需要本机 FFmpeg 包含相应编码器。

暂停针对当前主进程，已启动的子进程可能继续处理。重试时由引擎决定能否续传。若来源已更换、轨道失效或成片校验失败，使用「重新解析」清理该任务的临时文件并重选。缺少授权时应向来源获取新链接。

## 本地数据

浏览器宿主每次读取一帧长度不超过 64 KiB 的 JSON，以请求 UUID 原子暂存后回执。成功回执表示已接收，解析和下载结果以应用队列为准。Safari 与 iOS 分享通过各自的 App Group 暂存。Mac 在用户 Application Support 的 StreamPick 目录保存队列、已接收的请求 UUID 和临时文件。任务记录中可能含有时效签名地址，请勿公开分享记录文件。
