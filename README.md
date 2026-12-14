# HDGet

macOS 13 及以上的 SwiftUI 下载工具。用 Xcode 26 打开 HDGet.xcodeproj。粘贴有权下载的链接或分享文案，选择画质并下载。最高画质取决于平台为当前会话提供的媒体。

## 引擎

引擎在首次使用或手动更新时从各自的发布方下载，保存在用户的 Application Support/HDGet/Engines 下。安装前核对发布摘要并运行启动检查，切换目录时保留旧配置。摘要验证用于发现下载损坏，不能替代发布者身份验证。

| 组件 | 上游和分发说明 |
| --- | --- |
| yt-dlp | [macOS 可执行包](https://github.com/yt-dlp/yt-dlp#licensing) 包含 GPLv3+ 组件，源项目的 Unlicense 不适用于整个打包程序 |
| FFmpeg、FFprobe | [dfloresc 的 macOS LGPL 构建](https://github.com/dfloresc/ffmpeg-macos-builds)，从 npm 获取架构对应的二进制、共享库和 LICENSES，使用 LGPL-2.1-or-later 变体 |
| 小红书 | [XHS-Downloader](https://github.com/JoeanAmier/XHS-Downloader)，GPL-3.0 |
| 抖音 | [DouK-Downloader](https://github.com/JoeanAmier/TikTokDownloader)，GPL-3.0，使用前阅读上游声明 |
| YouTube 脚本运行时 | 使用已安装在 Homebrew 默认位置的 [Deno](https://github.com/denoland/deno)，由用户独立安装，MIT |

HDGet 通过命令行调用以上程序。App 不内置、镜像或再分发引擎。发布前需按届时的实际版本、使用方式及发行地区重新核实许可、媒体授权和平台条款。如改变分发方式，先核实各组件版权声明、许可证文本、对应源代码提供义务及 [FFmpeg 许可要求](https://ffmpeg.org/legal.html)。

## 本地验证

运行 `xcodebuild -project HDGet.xcodeproj -scheme HDGet -configuration Release CODE_SIGNING_ALLOWED=NO build`。测试独立于正式引擎和用户下载目录。用已安装 yt-dlp 和 FFmpeg 的隔离引擎目录绝对路径执行 `Tests/check-download.sh <目录>`，测试机需有 python3 和带 libx264 的 ffmpeg 用于生成素材。脚本在回环地址提供双分辨率 DASH 流，验证取消、重试和合并后的音视频压缩流哈希。平台验收还需真实链接、落盘媒体和轨道或图片核验。
