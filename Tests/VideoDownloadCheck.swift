import Foundation

@main
struct VideoDownloadCheck {
    static func main() async throws {
        let ffmpeg = FileManager.default.temporaryDirectory
        let youtube = DownloadTask(source: "https://www.youtube.com/watch?v=abcdefghijk", platform: .youtube)
        let bilibili = DownloadTask(source: "https://www.bilibili.com/video/BV1bK411W797?p=2", platform: .bilibili)
        let generic = DownloadTask(source: "https://example.org/video.mp4", platform: .generic)
        for job in [youtube, bilibili, generic] {
            let args = try VideoDownload.arguments(for: job, ffmpeg: ffmpeg)
            precondition(args.contains("--no-playlist") && args.contains("--no-simulate"))
            precondition(args.contains("--ignore-config") && !args.contains("--cookies-from-browser"))
            precondition(args.contains(job.platform == .generic ? "bv*+ba/b/bv" : "bv*+ba/b"))
            if job.platform == .youtube { precondition(args.contains("--playlist-items")) }
        }

        for url in ["https://www.youtube.com/playlist?list=123", "https://space.bilibili.com/123"] {
            let job = DownloadTask(source: url, platform: LinkParser.platform(for: url))
            do {
                _ = try VideoDownload.arguments(for: job, ffmpeg: ffmpeg)
                fatalError("应拒绝合集或频道链接")
            } catch let error as EngineError {
                precondition(error.localizedDescription.contains("单个视频"))
            }
        }

        // Split a UTF-8 character across writes, combine events and leave the
        // final line unterminated. Shell input is constant, never user data.
        var lines: [String] = []
        let command = #"printf 'INGEST_TITLE "\344'; sleep 0.1; printf '\270\255文 70%%"\r\nINGEST_PROGRESS\tavc1\tnone\t1920x1080\t100\t  2MiB/s\nINGEST_PROGRESS\tnone\taac\taudio only\t1\tNA\nINGEST_MERGE 0'"#
        let result = try await runProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", command]) {
            lines.append($0)
        }
        precondition(result.code == 0 && lines.count == 4)
        let events = lines.compactMap(VideoDownload.event)
        precondition(events.count == 4 && events[0] == .title("中文 70%"))
        precondition(events[1] == .progress(0.8, "1920x1080 · 2MiB/s"))
        guard case .progress(let fraction, "音频") = events[2], fraction > 0.8 && fraction < 0.98 else {
            fatalError("分轨下载时进度应继续增加")
        }
        precondition(events[3] == .progress(0.98, "合并音视频"))
        precondition(VideoDownload.event(from: "WARNING: 100%") == nil)

        // FFprobe 9 emits side_data_list for E-AC-3 audio and some video streams.
        let video = #"{"codec_type":"video","side_data_list":[{}]}"#
        let audio = #"{"codec_type":"audio","side_data_list":[{}]}"#
        func probe(_ tracks: [String], duration: String = "0.400000", stderr: String = "", code: Int32 = 0) -> ProcessResult {
            let json = #"{"format":{"duration":"\#(duration)"},"streams":[\#(tracks.joined(separator: ","))]}"#
            return ProcessResult(stdout: json, stderr: stderr, code: code)
        }
        try VideoDownload.verifyProbe(probe([video, audio]), requireAudio: true)
        try VideoDownload.verifyProbe(probe([video]), requireAudio: false)
        for invalid in [probe([video]), probe([audio]), probe([video, audio], duration: "0"),
                        probe([video, audio], duration: "inf"), probe([video, audio], stderr: "corrupt"),
                        probe([video, audio], code: 1), ProcessResult(stdout: "{}", stderr: "", code: 0)] {
            do {
                try VideoDownload.verifyProbe(invalid, requireAudio: true)
                fatalError("缺轨、无效时长或损坏的媒体不可当作成功")
            } catch is EngineError {}
        }

        let plain = VideoDownload.netscapeCookies(from: "Cookie: example=abc==; test=123", for: .vimeo)
        precondition(plain?.contains(".vimeo.com\tTRUE\t/\tTRUE\t2147483647\texample\tabc==") == true)
        let mixed = "#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t0\tyt\t1\n.bilibili.com\tTRUE\t/\tTRUE\t0\tbv\t2\n"
        let scoped = VideoDownload.netscapeCookies(from: mixed, for: .youtube)
        precondition(scoped?.contains("#HttpOnly_.youtube.com") == true && scoped?.contains("bilibili") == false)
        precondition(VideoDownload.netscapeCookies(from: mixed, for: .instagram) == nil)
        precondition(VideoDownload.netscapeCookies(from: "test=123", for: .generic) == nil)

        func notice(_ text: String, _ status: Int32, _ site: Platform, cookie: Bool = false) throws -> String? {
            try VideoDownload.notice(for: ProcessResult(stdout: "", stderr: text, code: status), platform: site, hasCookie: cookie)
        }
        let normal = try notice("", 0, .youtube)
        let limited = try notice("WARNING: challenge solving failed: Some formats may be missing", 0, .youtube)
        let member = try notice("WARNING: you have to become a premium member to download them", 0, .bilibili)
        precondition(normal == nil && limited != nil && member != nil)
        for (message, site, cookie, hint) in [
            ("ERROR: [youtube] abc429defgh: Sign in to confirm", Platform.youtube, false, "导入"),
            ("ERROR: Sign in to confirm", .youtube, true, "更新 Cookie"),
            ("ERROR: HTTP Error 412", .bilibili, false, "拒绝访问"),
            ("ERROR: HTTP Error 429", .twitter, false, "稍后重试"),
            ("ERROR: Unsupported URL: https://example.org/", .generic, false, "暂不支持")
        ] {
            do {
                _ = try notice(message, 1, site, cookie: cookie)
                fatalError("下载失败不可当作成功")
            } catch let error as EngineError {
                precondition(error.localizedDescription.contains(hint))
            }
        }
        print("单视频选择、分轨进度、附加元数据、轨道校验、画质提示与错误分类通过")
    }
}
