import Foundation
import ImageIO

@MainActor
final class DownloadCoordinator: ObservableObject {
    @Published private(set) var tasks: [DownloadTask] = []
    @Published private(set) var busy = false
    @Published var lastMessage = ""

    var progressFraction: Double {
        guard !tasks.isEmpty else { return 0 }
        let done = tasks.filter { $0.state == .done }.count
        var running = 0.0
        for task in tasks {
            if case .running(let value) = task.state { running += value }
        }
        return min(1, (Double(done) + running) / Double(tasks.count))
    }

    private let engines: EngineManager
    private let settings: AppSettings
    private var current: Task<[URL], Error>?

    init(engines: EngineManager, settings: AppSettings) {
        self.engines = engines
        self.settings = settings
    }

    func hasActiveOrDoneTask(for source: String) -> Bool {
        tasks.contains { task in
            guard task.source == source else { return false }
            if case .failed = task.state { return false }
            return true
        }
    }

    func enqueue(text: String, quality: Quality) {
        let links = LinkParser.extractURLs(from: text)
        guard !links.isEmpty else { lastMessage = "未识别到链接"; return }
        let fresh = links.filter { !hasActiveOrDoneTask(for: $0) }
        guard !fresh.isEmpty else { lastMessage = "已在队列中"; return }
        for link in fresh {
            var task = DownloadTask(source: link, platform: LinkParser.platform(for: link))
            task.quality = quality
            tasks.append(task)
        }
        Task { await drain() }
    }

    func retry(_ id: UUID, quality: Quality) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), case .failed = tasks[index].state else { return }
        tasks[index].quality = quality
        tasks[index].state = .queued
        Task { await drain() }
    }

    func cancel(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        switch tasks[index].state {
        case .running: current?.cancel()
        case .queued: tasks[index].state = .failed("已取消")
        default: break
        }
    }

    func clearCompleted() {
        tasks.removeAll { $0.state == .done }
        if tasks.isEmpty { lastMessage = "" }
    }

    func remove(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        if case .running = tasks[index].state {
            current?.cancel()
        }
        tasks.remove(at: index)
        if tasks.isEmpty { lastMessage = "" }
    }

    func clearAll() {
        current?.cancel()
        tasks.removeAll()
        lastMessage = ""
    }

    private func drain() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        while let index = tasks.firstIndex(where: { $0.state == .queued }) {
            let job = tasks[index]
            tasks[index].state = .running(0)
            let worker = Task { try await download(job) }
            current = worker
            let result = await worker.result
            current = nil
            guard let row = tasks.firstIndex(where: { $0.id == job.id }) else { continue }
            switch result {
            case .success(let files):
                tasks[row].state = .done
                tasks[row].fileURL = files.first
                tasks[row].title = files[0].deletingPathExtension().lastPathComponent
                lastMessage = "已保存 \(files.count) 个文件"
            case .failure(let error):
                lastMessage = worker.isCancelled || error is CancellationError ? "已取消" : error.localizedDescription
                tasks[row].state = .failed(lastMessage)
            }
        }
    }

    private func download(_ job: DownloadTask) async throws -> [URL] {
        let fm = FileManager.default
        let directory = settings.downloadDirectory
        let stage = directory.appendingPathComponent(".hdget-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer {
            do { try fm.removeItem(at: stage) }
            catch { NSLog("清理下载临时目录失败 %@", error.localizedDescription) }
        }
        let ffmpeg = try await engines.ensure(.ffmpeg).deletingLastPathComponent()
        switch job.platform {
        case .douyin:
            try await DouKService.download(source: job.source, cookie: settings.douyinCookie, folder: stage) { value in
                Task { @MainActor [weak self] in
                    guard let self, let index = tasks.firstIndex(where: { $0.id == job.id }),
                          case .running = tasks[index].state else { return }
                    tasks[index].state = .running(min(1, max(0, value)))
                }
            }
        case .xiaohongshu:
            let engine = try await engines.ensure(.xhs)
            let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer {
                do { try fm.removeItem(at: work) }
                catch { NSLog("清理小红书临时配置失败 %@", error.localizedDescription) }
            }
            let config = work.appendingPathComponent("settings.json")
            try JSONSerialization.data(withJSONObject: ["cookie": settings.xhsCookie]).write(to: config)
            let result = try await runProcess(executable: engine, arguments: [
                "--url", job.source, "--settings", config.path, "--work_path", stage.path,
                "--folder_name", "HDGet", "--image_format", "AUTO", "--video_preference", "resolution",
                "--language", "zh_CN", "--download_record", "false", "--max_retry", "1"
            ], currentDirectory: work)
            guard result.code == 0, !result.stdout.contains("下载失败") else {
                throw EngineError("小红书下载失败，请检查链接和 Cookie")
            }
        default:
            try await downloadVideo(job, ffmpeg: ffmpeg, stage: stage)
        }
        let media = [.douyin, .xiaohongshu].contains(job.platform) ? stage.appendingPathComponent("HDGet") : stage
        guard fm.fileExists(atPath: media.path) else { throw EngineError("未下载到媒体，请检查链接和 Cookie") }
        let files = try fm.contentsOfDirectory(at: media, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "ExploreData.db" }.sorted { $0.path < $1.path }
        guard !files.isEmpty else { throw EngineError("未下载到媒体，请检查链接和 Cookie") }
        for file in files {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw EngineError("输出文件异常")
            }
            try await verify(file, ffmpeg: ffmpeg, requireAudio: [.youtube, .bilibili].contains(job.platform))
        }
        try Task.checkCancellation()
        var saved: [URL] = []
        for file in files {
            var destination = directory.appendingPathComponent(file.lastPathComponent)
            var n = 1
            while fm.fileExists(atPath: destination.path) {
                destination = directory.appendingPathComponent("\(file.deletingPathExtension().lastPathComponent)-\(n)")
                    .appendingPathExtension(file.pathExtension)
                n += 1
            }
            try fm.moveItem(at: file, to: destination)
            saved.append(destination)
        }
        return saved
    }

    private func downloadVideo(_ job: DownloadTask, ffmpeg: URL, stage: URL) async throws {
        let engine = try await engines.ensure(.ytDlp)
        let limit: String
        switch job.quality {
        case .highest: limit = ""
        case .fullHD: limit = "[height<=1080]"
        case .hd: limit = "[height<=720]"
        }
        var args = [
            "--ignore-config", "--no-cache-dir", "--no-playlist", "--newline", "--abort-on-unavailable-fragments",
            "--ffmpeg-location", ffmpeg.path, "--socket-timeout", "20", "--retries", "2",
            "-f", "bv*\(limit)+ba/b\(limit)", "-S", "res,fps,hdr",
            "-o", stage.appendingPathComponent("%(title).140B [%(id)s].%(ext)s").path
        ]
        var cookieFile: URL?
        if let cookie = cookieConfig(for: job.platform),
           let netscape = Self.netscapeCookies(from: cookie.raw, defaultDomain: cookie.domain) {
            let file = stage.appendingPathComponent(".cookies.txt")
            try netscape.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            cookieFile = file
            args += ["--cookies", file.path]
        }
        defer {
            if let cookieFile { try? FileManager.default.removeItem(at: cookieFile) }
        }
        if job.platform == .youtube {
            guard let deno = ["/opt/homebrew/bin/deno", "/usr/local/bin/deno"].first(where: FileManager.default.isExecutableFile) else {
                throw EngineError("YouTube 最高画质需要 Deno，请先安装")
            }
            args += ["--js-runtimes", "deno:" + deno]
        }
        let result = try await runProcess(executable: engine, arguments: args + ["--", job.source], currentDirectory: stage) { line in
            guard let percent = line.firstIndex(of: "%"),
                  let value = Double(line[..<percent].split(separator: " ").last ?? "") else { return }
            Task { @MainActor [weak self] in
                guard let self, let index = tasks.firstIndex(where: { $0.id == job.id }),
                      case .running = tasks[index].state else { return }
                tasks[index].state = .running(min(1, max(0, value / 100)))
            }
        }
        if result.stderr.contains("Sign in to confirm") {
            let hint = cookieFile == nil ? "请在设置中填写 Cookie" : "请检查或更新 YouTube Cookie"
            throw EngineError("YouTube 要求登录验证，\(hint)")
        }
        guard result.code == 0 else {
            throw EngineError(result.stderr.isEmpty ? "下载引擎异常退出" : String(result.stderr.suffix(400)))
        }
        if result.stderr.contains("Some formats may be missing") || result.stderr.contains("challenge solving failed") {
            throw EngineError("引擎未能获取完整画质列表，已停止下载")
        }
    }

    private func cookieConfig(for platform: Platform) -> (raw: String, domain: String)? {
        switch platform {
        case .bilibili: return (settings.bilibiliCookie, ".bilibili.com")
        case .youtube: return (settings.youtubeCookie, ".youtube.com")
        default: return nil
        }
    }

    nonisolated static func netscapeCookies(from raw: String, defaultDomain: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let netscape = lines.filter { line in
            guard !line.isEmpty, (!line.hasPrefix("#") || line.hasPrefix("#HttpOnly_")) else { return false }
            return line.split(separator: "\t", omittingEmptySubsequences: false).count == 7
        }
        if !netscape.isEmpty {
            return (["# Netscape HTTP Cookie File"] + netscape).joined(separator: "\n") + "\n"
        }
        var header = trimmed
        if header.lowercased().hasPrefix("cookie:") {
            header = String(header.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let entries: [String] = header
            .replacingOccurrences(of: "\r", with: ";")
            .replacingOccurrences(of: "\n", with: ";")
            .split(separator: ";")
            .compactMap { part in
                let item = part.trimmingCharacters(in: .whitespaces)
                guard let eq = item.firstIndex(of: "=") else { return nil }
                let name = item[..<eq].trimmingCharacters(in: .whitespaces)
                let value = item[item.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, name.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
                return "\(defaultDomain)\tTRUE\t/\tTRUE\t2147483647\t\(name)\t\(value)"
            }
        guard !entries.isEmpty else { return nil }
        return (["# Netscape HTTP Cookie File"] + entries).joined(separator: "\n") + "\n"
    }

    private func verify(_ url: URL, ffmpeg: URL, requireAudio: Bool) async throws {
        if ["png", "webp", "jpeg", "jpg", "heic", "avif", "gif"].contains(url.pathExtension.lowercased()) {
            guard !requireAudio, let image = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceCreateImageAtIndex(image, 0, nil) != nil,
                  CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete else { throw EngineError("图片不完整") }
            return
        }
        let result = try await runProcess(executable: ffmpeg.appendingPathComponent("ffprobe"),
            arguments: ["-v", "error", "-show_entries", "stream=codec_type:format=duration", "-of", "json", url.path])
        guard result.code == 0, result.stderr.isEmpty,
              let data = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
              let format = data["format"] as? [String: String], let duration = Double(format["duration"] ?? ""), duration > 0,
              let streams = data["streams"] as? [[String: String]], streams.contains(where: { $0["codec_type"] == "video" }),
              !requireAudio || streams.contains(where: { $0["codec_type"] == "audio" }) else {
            throw EngineError("视频不完整或缺少音视频流")
        }
    }
}
