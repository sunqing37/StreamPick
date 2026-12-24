# 拾流 Android

Kotlin、Jetpack Compose、WorkManager 和 Media3 实现的原生客户端。包名 `app.streampick`，最低 Android 10（API 29）。

## 构建

安装 JDK 17 和 Android SDK Platform 35，设置 `JAVA_HOME` 和 `ANDROID_HOME`。也可在此目录的 `local.properties` 里指定 `sdk.dir`。从 `android/` 执行下列命令。

```powershell
.\gradlew.bat :app:assembleDebug --console=plain
```

macOS 或 Linux 使用 `sh gradlew :app:assembleDebug`。调试 APK 在 `app/build/outputs/apk/debug/app-debug.apk`。首次构建需要访问 Gradle、Google Maven 和 Maven Central。

正式构建前，通过环境变量设置密钥库路径 `STREAMPICK_STORE_FILE`（绝对路径或相对 `android/` 的路径）、密钥库密码 `STREAMPICK_STORE_PASSWORD`、密钥别名 `STREAMPICK_KEY_ALIAS` 和密钥密码 `STREAMPICK_KEY_PASSWORD`。四项均非空时，执行 `./gradlew.bat :app:assembleRelease` 会生成签名包 `app/build/outputs/apk/release/app-release.apk`。任一项缺失时仅生成未签名包，无法直接安装。请在仓库外安全保存密钥库和密码。

## 使用

- 在浏览器里分享文本链接到拾流，或在首页粘贴网址。网页会在内置浏览器打开，播放后点击底部的视频按钮，选择候选资源。可用“检测”开关停止识别。
- 对 MP4、MOV、WebM 和 MKV 等直链，确认保存后先下载到应用私有目录。通过系统媒体解析器检查视频轨、时长和 DRM 信息后，再发布到系统的 `Download/StreamPick` 目录。发布时需要额外的临时空间。移除记录不会删除公共文件。
- 对单时段 HLS 或 DASH 点播，选择设备支持的画质和音轨。应用将 Media3 的轨道编号写入任务，按任务隔离离线缓存，完成时使用本地数据源核对轨道。离线包可在应用内播放或导出为独立视频。卸载应用或删除离线包会清除缓存。
- 在下载页暂停、继续、重试或取消任务。WorkManager 负责联网调度和前台通知。直链有强 ETag 或 Last-Modified 时尝试 Range 续传，资源改变或服务器不支持时从头下载。

## 视频导出

- 在“设置”中开启“下载后自动转 MP4”（默认关闭）。后续下载的非 MP4 文件及离线包会另存为 MP4，加入资料库并保存在 `Download/StreamPick`。转换时可在下载页取消转换，失败或取消后原视频仍可使用。
- 在“下载”页对已完成的视频点击“导出视频”。可选 MP4（H.264 / AAC），支持 VP9 或 VP8 及 Opus 编码的设备还可选 WebM。普通文件另可选择“原格式”直接复制。离线包只读取已缓存的所选轨道，缺失分片时不会联网补齐。
- 默认目录中的副本会出现在资料库。选择其他文件夹时，使用系统文件夹选择器授予写入权限，副本由文件管理器管理。手动导出时请保持页面打开，转换需要额外临时空间，部分设备可能不支持源视频的编码或分辨率。

## 抖音与去水印

支持分享或粘贴带抖音短链接的完整文案。拾流按作品 ID 读取公开分享页提供的播放地址。页面未提供可用地址时仍可在内置浏览器查看。

已下载的 MP4 可在「下载 → 去水印」中手动画框或选择固定角落。抖音预设从左上角开始，每 5 秒与右下角交替。检测到作品与文件时长相差约 3 秒时，可选择裁去片尾。导出时请保持页面打开。副本保存在下载目录，原片不变。修补区域可能模糊，请仅处理有权编辑的内容。

## 设置

在底部“设置”页点击“意见反馈”可打开 GitHub 新建 Issue 页面。仅预填 Android 平台和应用版本，需自行确认提交。反馈内容公开，请勿附上隐私信息。

在“设置”页查看当前版本，点击“检查更新”可查询 GitHub 最新正式版，发现新版本后点击“下载并安装”。首次更新如需授权，请在系统设置中允许拾流安装应用并返回。下载期间保持更新弹窗打开，校验通过后在系统安装界面确认覆盖安装。

发布时使用 `v主版本.次版本.修订号` 标签，`versionName` 与标签去掉 `v` 后一致，递增 `versionCode`。上传使用原签名密钥签署的 `StreamPick-android.apk`。客户端会校验 GitHub 提供的 SHA-256 摘要、文件大小、包名、版本和签名。不同机器的默认调试密钥通常不同，签名不一致时无法覆盖更新。

## 使用边界

只保存自有或获得授权的点播内容。应用不导出浏览器 Cookie，不录制直播，不处理需要 DRM 授权的媒体。页面检测依赖 WebView 可观察到的资源请求和媒体元素，不保证覆盖重定向、动态播放器、只有分片或 blob URL 的网页。登录受限或链接过期时，请从来源重新获取可独立访问的授权链接。

下载记录含恢复任务所需的原始链接，保存在应用私有存储中，已关闭系统备份。应用兼容 HTTP 链接，建议优先使用 HTTPS。后台任务受系统网络、电量和前台服务策略限制。
