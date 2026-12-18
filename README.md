# Ingest

macOS 13 及以上的 SwiftUI 下载工具。用 Xcode 26 打开 HDGet.xcodeproj。粘贴有权下载的视频链接、分享文案或单个 BV 号，默认获取当前会话可用的最高画质。B 站保留所选分 P。YouTube 分享链接指向单条视频时只下载该视频。

抖音和小红书使用原生解析。B 站、YouTube、微博、西瓜视频、TikTok、X / Twitter、Instagram、Pinterest、Facebook、Vimeo、Twitch、Dailymotion 和维基共享资源使用 yt-dlp，其他链接也会交给引擎尝试。可用性取决于具体页面、账号、地区和引擎版本。需要登录时，在「设置 → 网站」为对应网站导入 cookies.txt。通用网页不使用已导入的 Cookie。

## 网盘分享（实验性）

粘贴夸克、百度或阿里云盘的 `/s/` 分享链接，可附带提取码。单文件直接尝试下载，多文件可进入文件夹并选择一个文件。下载后核对字节数，重名自动编号。需要登录时在「设置 → 网站」连接对应网盘后重试。阿里云盘授权仅在当前应用会话中有效。受限分享或要求转存的文件可能无法直接下载，应用不会自动转存。

## 诊断日志

点击主窗口版本号或「… → 诊断日志」预览、复制或清空本次运行最近 200 条记录。日志只记录应用和系统版本、时间、平台、随机任务短标识、事件类型及数字状态码，不包含原始错误文本、文件名、链接或登录凭证。退出后不保留。只有点击「发送日志」才通过 HTTPS 将预览内容发往开发者邮箱，无需本机邮件客户端。显示「已提交，未确认送达」表示中转服务已提交邮件，不能确认收件箱送达。

独立 Worker 配置见 `Scripts/diagnostics.jsonc`。上线前需在 Cloudflare 配置发件子域并验证固定收件人。用 `node Tests/diagnostics.mjs` 验证格式限制、收件地址、限流和邮件异常，测试不会发送真实邮件。调整事件类型时同步修改客户端与服务端允许列表。

## 客户端更新和打包

从「Ingest → 检查更新…」或「设置 → 通用」检查正式版，可选启动时检查。应用通过原生 `URLSession` 优先访问自有 Cloudflare Worker 边缘缓存节点 `https://ingest.bka0313.ccwu.cc`（源码见 `Scripts/ingest-releases-worker.js`，5 分钟元数据缓存 / 24 小时安装包缓存），不可达时自动回退至公开仅发布仓库 [Ingest-releases](https://github.com/BrOKenAG/Ingest-releases/releases)（无需安装 `gh` 或登录 GitHub，自动继承 macOS 系统代理）。下载及重启均需确认，任务和引擎安装结束后才能替换。源码继续保留在私有仓库 `BrOKenAG/Ingest`。

新版本从 HDGet.xcodeproj 的 `MARKETING_VERSION` 和 `CURRENT_PROJECT_VERSION` 取值，两者均需递增。按上级发行规范准备正式版。运行 `Scripts/build-dmg.sh <Release/Ingest.app> <输出目录>` 生成 `Ingest-X.Y.Z.dmg` 和 `SHA256SUMS.txt`。以仓库所有者 BrOKenAG 账号发布到 [Ingest-releases](https://github.com/BrOKenAG/Ingest-releases/releases)，标签使用 `vX.Y.Z`，保留历史资产。

更新器校验发布者、附件上传者、GitHub 提供的 SHA-256、包标识、版本、Build 和系统要求。当前构建未使用 Developer ID 签名，更新信任 GitHub 仓库及发布账号。旧版 ZIP 不参与新版本安装。

## 引擎

引擎在首次使用或手动更新时从各自的发布方下载，保存在用户的 Application Support/HDGet/Engines 下。安装前核对发布摘要并运行启动检查，切换目录时保留旧配置。摘要验证用于发现下载损坏，不能替代发布者身份验证。

| 组件 | 上游和分发说明 |
| --- | --- |
| yt-dlp | [macOS 可执行包](https://github.com/yt-dlp/yt-dlp#licensing) 包含 GPLv3+ 组件，源项目的 Unlicense 不适用于整个打包程序 |
| FFmpeg、FFprobe | [dfloresc 的 macOS LGPL 构建](https://github.com/dfloresc/ffmpeg-macos-builds)，从 npm 获取架构对应的二进制、共享库和 LICENSES，使用 LGPL-2.1-or-later 变体 |
| YouTube 脚本运行时 | 使用 Homebrew 默认位置下已安装的 [Deno](https://github.com/denoland/deno) 或 [Node.js](https://nodejs.org/)，也识别 `~/.deno/bin/deno`。缺少运行时时尝试下载可用画质 |

HDGet 通过命令行调用以上程序。App 不内置、镜像或再分发引擎。发布前需按届时的实际版本、使用方式及发行地区重新核实许可、媒体授权和平台条款。如改变分发方式，先核实各组件版权声明、许可证文本、对应源代码提供义务及 [FFmpeg 许可要求](https://ffmpeg.org/legal.html)。

## 本地验证

运行 `Tests/check-local.sh` 验证解析、Cookie、引擎限流、下载进度与更新回退。运行 `xcodebuild -project HDGet.xcodeproj -scheme HDGet -configuration Release CODE_SIGNING_ALLOWED=NO build` 构建。打包后可将本地 DMG 绝对路径传给 `Tests/check-local.sh` 追加挂载和安装包校验。

测试独立于正式引擎和用户下载目录。用已安装 yt-dlp 和 FFmpeg 的隔离引擎目录绝对路径执行 `Tests/check-download.sh <目录>`，测试机需有 python3 和带 libx264 的 ffmpeg 用于生成素材。脚本在回环地址提供双分辨率 DASH 流，验证取消、重试和合并后的音视频压缩流哈希。平台验收还需真实链接、落盘媒体和轨道或图片核验。
