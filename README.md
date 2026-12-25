# StreamPick
StreamPick（拾流）是一款面向 Android、iOS、Windows 和 macOS 的原生视频下载器，可从浏览器或分享链接发现视频，选择清晰度和音轨，保存到本地离线观看。

## 开始使用

从 [GitHub Releases 下载最新版本](https://github.com/sunqing37/StreamPick/releases/latest)。Windows 提供 x64 安装向导，内含[第三方工具](windows/ThirdParty.md)。Apple 端提供临时签名开发包，安装条件见 [Apple 说明](apple/README.md)。

| 平台 | 导入方式 | 保存方式 |
| --- | --- | --- |
| [Windows x64](windows/README.md) | 粘贴、拖放、Chrome 或 Edge 扩展 | 选择画质和可用音轨，合并校验后保存到所选目录 |
| [macOS 14+](apple/README.md) | 粘贴、拖放、菜单栏、Chrome、Edge 或 Safari 扩展 | 选择轨道后保存到系统下载目录 |
| [Android 10+](android/README.md) | 系统分享、粘贴、内置浏览器 | 直链写入下载目录，单时段 HLS 和 DASH 保存为应用内离线包 |
| [iOS 17+](apple/README.md) | 系统分享、粘贴、静态网页中的媒体元素 | 普通视频可转码并导出到文件，支持内置音轨的未加密 HLS 点播离线播放 |

桌面端使用本机 yt-dlp、FFmpeg 和 ffprobe。下载时传入所选格式 ID。音视频分离时可选音轨，视频自带音频时保留原声。移动端使用各自的系统媒体框架。首版各端独立实现，没有额外的解析服务器。

### 应用内播放

四端均可在应用内播放已保存的视频，支持拖动进度、快进快退、倍速、全屏和自动续播。Android 可从首页或下载页进入，iOS 和 macOS 可在资料库中播放，Windows 点击已完成任务的「播放」。播放进度仅保存在当前设备。可用的解码格式取决于系统和设备，桌面端也可使用默认播放器打开文件。

### 转码与导出

在「设置」里开启下载后自动转 MP4，后续下载的非 MP4 视频会额外生成 MP4 副本。此选项默认关闭，取消或转换失败时仍可使用原视频。已完成的任务可以单独导出，选择格式和保存位置。选择「原格式」会直接复制普通视频文件。

| 平台 | 可选转码格式 | 使用说明 |
| --- | --- | --- |
| Windows、macOS | MP4、MOV、MKV、WebM、AVI | 在原视频所在文件夹生成自动转换的副本 |
| Android | MP4、WebM | WebM 取决于设备编码能力。已缓存的 HLS 和 DASH 离线包也可尝试转为独立文件 |
| iOS | MP4、MOV、M4V | 取决于系统和源视频。自动转换的副本保存在应用内，HLS 离线包仅支持应用内播放 |

### 浏览器接入

先安装桌面端，再按[扩展说明](extension/README.md)加载 `extension/`。点击扩展可发送当前页面，也可以选择页面中的某个视频。需要观察新播放请求时再开启本站检测，重新播放后查看候选。使用 Safari 时按 Apple 端说明配置随应用分发的扩展。

### 发行与更新

Windows 和 Android 可直接粘贴抖音分享文案。视频下载完成后可按需去水印并另存副本。具体操作见各端说明。

各端和浏览器扩展都可在「设置」中查看版本、检查更新和提交意见反馈。[反馈入口](https://github.com/sunqing37/StreamPick/issues/new)会打开公开的 GitHub 议题编辑页，请勿填写私人链接或凭据。

「检查更新」使用 GitHub Releases 的最新公开正式版。发布时使用 `v主版本.次版本.修订号` 标签，例如 `v0.0.3`。各安装包的内部版本应与标签一致。草稿和预发布版不参与更新。没有正式版时客户端会给出提示。

| 平台 | 发行文件 | 更新方式 |
| --- | --- | --- |
| Windows | `StreamPick-Setup-x64.exe` | 校验后启动安装向导，覆盖升级 |
| Android | `StreamPick-android.apk` | 校验文件、包名、版本和签名后交给系统安装。后续版本沿用同一签名并递增 versionCode |
| macOS | `StreamPick-mac-arm64.zip` | 校验后在访达中定位，退出旧版并解压替换 |
| iOS | `StreamPick-ios.ipa` | 开发包需重新签名安装。正式渠道可配置 App Store 或 TestFlight 链接 |
| Chrome 和 Edge | `StreamPick-extension.zip` | 开发模式下覆盖原目录并重新加载，Windows 内置扩展跟随安装包更新 |

Windows、Android 和 macOS 使用 GitHub 为发布资产生成的 SHA-256 摘要校验文件。仓库不包含分发私钥。请使用正式签名的安装包发布，勿将本地调试 APK 当作生产包上传。

### 使用限制

- 仅保存自己拥有或获准下载的点播内容。直播、DRM、需要额外网站登录授权或仅提供内存地址的内容可能无法下载。应用不会批量导出浏览器 Cookie。
- 临时链接可能过期，恢复失败时请从原页面重新获取链接。下载记录和未完成任务在本机保存，可能包含签名地址，请勿公开分享。
- `dist/` 用于本地安装包，不纳入版本控制。Apple 开发包需要有效的设备签名与相应的 App Group 授权才能验证完整分享流程。对外分发前需核对各平台签名、素材与依赖许可。
