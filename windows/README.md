# 拾流 · Windows

支持 Windows 10 2004 及以上版本的 x64 系统。界面使用 WinUI 3，安装包包含 .NET 运行时、Windows App SDK、yt-dlp、FFmpeg 和 ffprobe。

## 安装与使用

1. 退出旧版拾流，运行 `StreamPick-Setup-x64.exe`。安装向导会安装到当前用户的 `%LOCALAPPDATA%\Programs\StreamPick`，创建桌面及开始菜单快捷方式，并注册 Chrome 和 Edge 的 Native Messaging 宿主。覆盖安装保留队列和已保存的视频。
2. 在拾流中粘贴或拖入 HTTP(S) 链接。使用扩展时，点击「连接浏览器」打开目录，按[浏览器说明](../extension/README.md)手动加载。宿主仅接受指定的扩展 ID 和固定消息字段。
3. 点击「选择画质」，确认格式、音轨与保存位置。只有独立视频和可用的独立音频同时存在时才显示音轨选择器。大小和分辨率以来源提供的信息为准。
4. 任务依次执行。悬停系统托盘图标查看进度，点击可回到窗口。关闭窗口会中断传输，再次打开后可继续。续传取决于来源及 yt-dlp 支持。已完成任务可打开所在目录，移除记录会保留成片。

默认使用用户目录下的 `Downloads\StreamPick`。任务和临时文件放在 `%LOCALAPPDATA%\StreamPick`，磁盘应能同时容纳下载、合并和最终文件。校验检查可用的高度、时长及音轨是否存在，无法保证缺少语言标签时独立确认语言。解析失败可尝试在扩展中选中媒体直链。

## 抖音与去水印

支持粘贴包含网址的分享文案。对抖音短链或单条作品地址，先读取公开移动分享页，按作品 ID 匹配原始播放地址。不复制浏览器会话，下载时重新获取播放地址。受限视频或网站变更可能导致解析失败。

已完成的任务可点击「去水印」，在预览上确认区域、调整宽高，再导出独立 MP4。抖音预设从左上角开始，每 5 秒与右下角交替。固定水印可选择单个角落。分享页提供的时长与成片相差约 3 秒时，可勾选裁去片尾。处理只用周围像素修补区域，可能留有模糊痕迹。请仅处理有权编辑的视频。

## 设置

右上角「设置」显示当前版本。点击「意见反馈」可打开预填平台和版本的 GitHub 公开议题，提交前请移除私人链接等敏感内容。

点击「设置」里的「检查更新」查看 GitHub 最新正式版。确认下载后会校验安装包大小和 GitHub 提供的 SHA-256。请在队列空闲时更新，校验通过后拾流将退出并交给系统启动安装向导。Windows 可能会提示核实发布者。升级后请在浏览器中重新加载内置扩展。

## 从源码构建

需要 .NET 10 SDK、PowerShell、NSIS 3（Windows PATH 或 WSL 中的 makensis）和已加入 PATH 的 Windows x64 静态版 ffmpeg.exe、ffprobe.exe。FFmpeg 需要支持 delogo 和 libx264。在仓库根目录执行以下命令。

```powershell
.\windows\Package.ps1
```

脚本下载并校验指定版本的 [yt-dlp](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12)，复制本机 [FFmpeg](https://ffmpeg.org/) 工具及扩展，生成 `dist/StreamPick-Setup-x64.exe` 和 `dist/StreamPick-extension.zip`。已有本次代码对应的发布目录时可使用 `-ReusePublish` 仅重新打包。当前开发包未做 Authenticode 签名。对外分发前应核对工具版本、构建选项、许可证及对应源码提供义务。

## 卸载

退出拾流，在 Windows「设置 → 应用 → 已安装的应用」中找到「拾流 StreamPick」并卸载。卸载器会移除安装文件、快捷方式及指向本次安装的本机消息注册。下载文件和用户队列会保留。手动加载的扩展可在浏览器中移除。
