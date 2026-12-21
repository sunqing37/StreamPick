# Windows 发行包中的外部工具

拾流通过命令行调用下列独立工具。原始发行包、源码与许可说明可从上游获取。

- [yt-dlp 2026.12.12](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12) 的 Windows 独立可执行文件包含第三方依赖，按 GPLv3+ 分发。见[源码与构建说明](https://github.com/yt-dlp/yt-dlp/tree/2026.12.12#license)和[第三方许可](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/THIRD_PARTY_LICENSES.txt)。
- FFmpeg 和 ffprobe 来自 [Gyan 的 Windows 构建](https://www.gyan.dev/ffmpeg/builds/)，本版使用 7.1.1 full build，GPLv3。参见[对应源码](https://github.com/FFmpeg/FFmpeg/commit/db69d06eee)。安装目录 tools 下的 FFmpeg-README.txt 包含构建配置，FFmpeg-LICENSE.txt 包含 GPLv3 全文。
