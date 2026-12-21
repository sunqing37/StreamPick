# 拾流浏览器扩展

1. 在 Chrome 打开 `chrome://extensions`，或在 Edge 打开 `edge://extensions`。
2. 启用开发人员模式，选择“加载已解压的扩展程序”，指定此目录 `extension/`。
3. 安装并注册拾流桌面应用的浏览器连接。在普通网页上点击“拾流”，可以发送页面或所选视频，也可以复制链接。

Chrome 和 Edge 的本地开发扩展 ID 为 `kopdcdobpahlbolbclhjkcinmmfdolok`。`manifest.json` 中仅保留公钥，用于固定这个 ID。浏览器原生通信宿主为 `io.streampick.host`，清单的 `allowed_origins` 包含 `chrome-extension://kopdcdobpahlbolbclhjkcinmmfdolok/`。如果发布渠道分配了新的 ID，宿主需要同步更新允许列表。

## 检查和安装更新

点击弹窗右上角的“设置”查看当前扩展版本，再点击“检查更新”与 GitHub 上最新的正式版比较。[GitHub Releases](https://github.com/sunqing37/StreamPick/releases)

- 独立加载扩展时，下载 `StreamPick-extension.zip`，解压到原扩展目录并覆盖文件。在 `chrome://extensions` 或 `edge://extensions` 中点击拾流扩展的“重新加载”。
- 如果浏览器加载的是桌面应用安装目录内的扩展，先更新拾流桌面应用，再到浏览器的扩展管理页点击“重新加载”。

从磁盘加载的扩展需要通过上述步骤更新。未来若通过 Chrome 网上应用店或 Microsoft Edge 加载项发布，可由对应商店分发更新。

## 意见反馈

在“设置”的“意见反馈”一栏点击“在 GitHub 提交”，会打开项目的新建 Issue 页面，由你填写并提交。扩展不会附带当前网页信息。[GitHub Issues](https://github.com/sunqing37/StreamPick/issues/new)

## 页面扫描与网络检测

打开弹窗时，扩展使用 `activeTab` 和 `scripting` 检查当前顶层页面中的播放器和媒体链接。`blob:` 地址只能留在浏览器播放环境。遇到此类地址，可尝试发送当前页，或开启“检测本站播放请求”后重新播放。

网络检测默认关闭。它只在用户开启的站点上查看新产生的顶层媒体请求，使用响应的内容类型和 URL 报告 MP4、HLS、DASH 等候选。可在“授权跨域媒体”中填入并授权一个媒体域名。关闭检测会清除该站点候选并释放未用于其他站点的授权。跨域内嵌播放器、浏览器内部页面和受保护媒体可能无法发现或保存。

扩展在当前浏览器会话中保留最近 64 项发送记录。重发同一页面和媒体时复用请求编号，已确认的发送直接返回原任务编号。发送只携带页面地址、标题、请求编号和所选媒体地址。扩展不读取 Cookie、请求体或登录凭据。
