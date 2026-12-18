import Foundation
import ImageIO

@MainActor
final class DownloadCoordinator: ObservableObject {
    @Published private(set) var tasks: [DownloadTask] = []
    @Published private(set) var busy = false
    @Published private(set) var activity = ""
    @Published var lastMessage = ""

    var queueStatus: String {
        if busy { return activity.isEmpty ? "下载中" : activity }
        if tasks.contains(where: { if case .failed = $0.state { return true }; return false }) {
            return "有任务未完成"
        }
        return "已完成"
    }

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
    private typealias SavedMedia = (files: [URL], notice: String?)
    private var current: Task<SavedMedia, Error>?

    init(engines: EngineManager, settings: AppSettings) {
        Diagnostics.shared.record(.launch)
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
            if task.platform.isDrive { task.title = task.platform.label }
            task.quality = quality
            tasks.append(task)
            Diagnostics.shared.record(.queued, task: task)
        }
        Task { await drain() }
    }

    func retry(_ id: UUID, quality: Quality) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), case .failed = tasks[index].state else { return }
        tasks[index].quality = quality
        tasks[index].state = .queued
        Diagnostics.shared.record(.retry, task: tasks[index])
        Task { await drain() }
    }

    func cancel(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        switch tasks[index].state {
        case .running: current?.cancel()
        case .queued:
            Diagnostics.shared.record(.cancelled, task: tasks[index])
            tasks[index].state = .failed("已取消")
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
            Diagnostics.shared.record(.started, task: job)
            tasks[index].state = .running(0)
            activity = ""
            let worker = Task { try await download(job) }
            current = worker
            let result = await worker.result
            current = nil
            activity = ""
            guard let row = tasks.firstIndex(where: { $0.id == job.id }) else {
                Diagnostics.shared.record(.cancelled, task: job)
                continue
            }
            switch result {
            case .success(let media):
                Diagnostics.shared.record(.completed, task: job)
                tasks[row].state = .done
                tasks[row].fileURL = media.files.first
                tasks[row].title = media.files[0].deletingPathExtension().lastPathComponent
                lastMessage = "已保存 \(media.files.count) 个文件" + (media.notice.map { "，\($0)" } ?? "")
            case .failure(let error):
                if worker.isCancelled || error is CancellationError {
                    Diagnostics.shared.record(.cancelled, task: job)
                } else {
                    Diagnostics.shared.record(.failed, task: job, code: (error as NSError).code)
                }
                lastMessage = worker.isCancelled || error is CancellationError ? "已取消" : error.localizedDescription
                tasks[row].state = .failed(lastMessage)
            }
        }
    }

    private func download(_ job: DownloadTask) async throws -> SavedMedia {
        let fm = FileManager.default
        let directory = settings.downloadDirectory
        let stage = directory.appendingPathComponent(".hdget-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer {
            do { try fm.removeItem(at: stage) }
            catch { NSLog("清理下载临时目录失败 %@", error.localizedDescription) }
        }
        if job.platform.isDrive {
            Diagnostics.shared.record(.resolving, task: job)
            activity = "解析分享"
            let drive = try DriveShare(job, cookie: settings.cookie(for: job.platform),
                                       aliAccessToken: job.platform == .alipan ? settings.aliAccessToken : nil)
            let saved = try await drive.download(stage: stage, directory: directory, onTitle: { title in
                Diagnostics.shared.record(.downloading, task: job)
                activity = "正在下载"
                if let index = tasks.firstIndex(where: { $0.id == job.id }) { tasks[index].title = title }
            }) { current, total, fraction in
                Task { @MainActor [weak self] in
                    guard let self, let i = tasks.firstIndex(where: { $0.id == job.id }),
                          case .running = tasks[i].state else { return }
                    if total > 1 { activity = "正在下载 \(current)/\(total)" }
                    tasks[i].state = .running(fraction)
                }
            }
            return (saved, nil)
        }
        Diagnostics.shared.record(.downloading, task: job)
        let ffmpeg = try await engines.ensure(.ffmpeg).deletingLastPathComponent()
        var notice: String?
        switch job.platform {
        case .douyin:
            try await DouKService.download(source: job.source, cookie: settings.cookie(for: .douyin), folder: stage) { value in
                Task { @MainActor [weak self] in
                    guard let self, let index = tasks.firstIndex(where: { $0.id == job.id }),
                          case .running = tasks[index].state else { return }
                    tasks[index].state = .running(min(1, max(0, value)))
                }
            }
        case .xiaohongshu:
            try await XHSService.download(source: job.source, cookie: settings.cookie(for: .xiaohongshu), folder: stage) { value in
                Task { @MainActor [weak self] in
                    guard let self, let index = tasks.firstIndex(where: { $0.id == job.id }),
                          case .running = tasks[index].state else { return }
                    tasks[index].state = .running(min(1, max(0, value)))
                }
            }
        default:
            notice = try await downloadVideo(job, ffmpeg: ffmpeg, stage: stage)
            if let index = tasks.firstIndex(where: { $0.id == job.id }) {
                tasks[index].state = .running(0.99)
                activity = "正在校验"
            }
        }
        Diagnostics.shared.record(.verifying, task: job)
        let media = [.douyin, .xiaohongshu].contains(job.platform) ? stage.appendingPathComponent("HDGet") : stage
        guard fm.fileExists(atPath: media.path) else { throw EngineError("未下载到媒体，请检查链接和 Cookie") }
        let files = try fm.contentsOfDirectory(at: media, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "ExploreData.db" }.sorted { $0.path < $1.path }
        guard !files.isEmpty else { throw EngineError("未下载到媒体，请检查链接和 Cookie") }
        for file in files {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw EngineError("输出文件异常")
            }
            try await verify(file, ffmpeg: ffmpeg, requireAudio: VideoDownload.requiresAudio(job.platform))
        }
        try Task.checkCancellation()
        // 按去扩展名分组，保证动态照片（同 stem 的 .jpg + .mp4/.mov）在重名时同步追加相同后缀。
        var stemOrder: [String] = []
        var stemGroups: [String: [URL]] = [:]
        for file in files {
            let stem = file.deletingPathExtension().lastPathComponent
            if stemGroups[stem] == nil { stemOrder.append(stem) }
            stemGroups[stem, default: []].append(file)
        }
        var saved: [URL] = []
        for stem in stemOrder {
            guard let group = stemGroups[stem] else { continue }
            var resolvedStem = stem
            var n = 1
            while group.contains(where: {
                fm.fileExists(atPath: directory.appendingPathComponent(resolvedStem)
                    .appendingPathExtension($0.pathExtension).path)
            }) {
                resolvedStem = "\(stem)-\(n)"
                n += 1
            }
            for file in group {
                let destination = directory.appendingPathComponent(resolvedStem)
                    .appendingPathExtension(file.pathExtension)
                try fm.moveItem(at: file, to: destination)
                saved.append(destination)
            }
        }
        return (saved, notice)
    }

    private func downloadVideo(_ job: DownloadTask, ffmpeg: URL, stage: URL) async throws -> String? {
        activity = "正在解析"
        let engine = try await engines.ensure(.ytDlp)
        var args = try VideoDownload.arguments(for: job, ffmpeg: ffmpeg)
        let raw = settings.cookie(for: job.platform)
        let hasCookie = !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Keep credentials out of external and cloud-synced destination folders.
        let fm = FileManager.default
        var cookieDirectory: URL?
        defer {
            if let cookieDirectory {
                do { try fm.removeItem(at: cookieDirectory) }
                catch { NSLog("清理临时 Cookie 失败 %@", error.localizedDescription) }
            }
        }
        if hasCookie {
            guard let netscape = VideoDownload.netscapeCookies(from: raw, for: job.platform) else {
                throw EngineError("请在设置中重新导入 \(job.platform.label) Cookie")
            }
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            cookieDirectory = folder
            let file = folder.appendingPathComponent("cookies.txt")
            try netscape.write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            args += ["--cookies", file.path]
        }

        let result = try await runProcess(executable: engine, arguments: args + ["--", job.source], currentDirectory: stage) { line in
            guard let event = VideoDownload.event(from: line) else { return }
            Task { @MainActor [weak self] in
                guard let self, let index = tasks.firstIndex(where: { $0.id == job.id }),
                      case .running(let current) = tasks[index].state, current < 0.99 else { return }
                switch event {
                case .title(let title):
                    tasks[index].title = title
                case .progress(let fraction, let label):
                    tasks[index].state = .running(max(current, fraction))
                    activity = label
                }
            }
        }
        return try VideoDownload.notice(for: result, platform: job.platform, hasCookie: hasCookie)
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
        try VideoDownload.verifyProbe(result, requireAudio: requireAudio)
    }
}

// Keep the command and its machine-readable output format together.
enum VideoDownload {
    enum Event: Equatable {
        case title(String)
        case progress(Double, String)
    }

    static func requiresAudio(_ platform: Platform) -> Bool {
        [.youtube, .bilibili].contains(platform)
    }

    static func verifyProbe(_ result: ProcessResult, requireAudio: Bool) throws {
        // FFprobe can include nested side_data_list even when only codec_type is requested.
        struct Probe: Decodable {
            struct Stream: Decodable { let codec_type: String? }
            struct Format: Decodable { let duration: String? }
            let streams: [Stream]
            let format: Format
        }
        guard result.code == 0, result.stderr.isEmpty else { throw EngineError("无法读取视频，文件可能已损坏") }
        guard let probe = try? JSONDecoder().decode(Probe.self, from: Data(result.stdout.utf8)) else {
            throw EngineError("无法解析 FFprobe 返回的媒体信息")
        }
        guard let duration = Double(probe.format.duration ?? ""), duration.isFinite, duration > 0 else {
            throw EngineError("视频时长无效")
        }
        guard probe.streams.contains(where: { $0.codec_type == "video" }) else { throw EngineError("缺少视频轨道") }
        if requireAudio && !probe.streams.contains(where: { $0.codec_type == "audio" }) {
            throw EngineError("缺少音频轨道")
        }
    }

    static func netscapeCookies(from raw: String, for platform: Platform) -> String? {
        guard let domain = platform.cookieDomains.first else { return nil }
        let filtered = AppSettings.filterCookieFile(raw, domains: platform.cookieDomains)
        if filtered.hasPrefix("# Netscape HTTP Cookie File") { return filtered }
        let entries: [String] = filtered.split(separator: ";").compactMap { part in
            guard let eq = part.firstIndex(of: "=") else { return nil }
            let name = part[..<eq].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.contains(where: \.isWhitespace) else { return nil }
            return ".\(domain)\tTRUE\t/\tTRUE\t2147483647\t\(name)\t\(value)"
        }
        guard !entries.isEmpty else { return nil }
        return (["# Netscape HTTP Cookie File"] + entries).joined(separator: "\n") + "\n"
    }

    static func arguments(for job: DownloadTask, ffmpeg: URL) throws -> [String] {
        let url = URL(string: job.source)
        let path = url?.path.lowercased() ?? ""
        if job.platform == .youtube && (path == "/playlist" || path.hasPrefix("/@") ||
                path.hasPrefix("/channel/") || path.hasPrefix("/user/")) ||
            job.platform == .bilibili && (url?.host == "space.bilibili.com" || path.hasPrefix("/list/")) {
            throw EngineError("请粘贴单个视频链接")
        }
        var args = [
            "--ignore-config", "--no-plugin-dirs", "--no-cache-dir", "--no-playlist", "--abort-on-unavailable-fragments",
            "--ffmpeg-location", ffmpeg.path, "--socket-timeout", "20", "--retries", "3",
            "--concurrent-fragments", "4", "--fragment-retries", "3",
            "--no-simulate", "--newline", "--progress", "--progress-delta", "0.3",
            "--print", "before_dl:INGEST_TITLE %(title)j",
            "--print", "post_process:INGEST_MERGE %(requested_formats.0.format_id)s",
            "--progress-template", "download:INGEST_PROGRESS\t%(info.vcodec)s\t%(info.acodec)s\t%(info.resolution)s\t%(progress._percent)s\t%(progress._speed_str)s",
            "-f", requiresAudio(job.platform) ? "bv*+ba/b" : "bv*+ba/b/bv", "-S", "res,fps,hdr,vbr,br,size",
            "-o", "%(title).140B [%(id).64B].%(ext)s"
        ]
        // --no-playlist alone does not limit playlist-only links. Legacy Bilibili
        // videos can be delivered as multiple parts of one video (multi_video).
        if job.platform != .bilibili || !path.hasPrefix("/video/") {
            args += ["--playlist-items", "1"]
        }
        if job.platform == .youtube {
            let deno = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deno/bin/deno").path
            for (name, paths) in [
                ("deno", ["/opt/homebrew/bin/deno", "/usr/local/bin/deno", deno]),
                ("node", ["/opt/homebrew/bin/node", "/usr/local/bin/node"])
            ] {
                if let path = paths.first(where: FileManager.default.isExecutableFile) {
                    args += ["--js-runtimes", name + ":" + path]
                }
            }
        }
        return args
    }

    static func event(from line: String) -> Event? {
        if line.hasPrefix("INGEST_TITLE ") {
            let data = Data(line.dropFirst("INGEST_TITLE ".count).utf8)
            guard let title = try? JSONDecoder().decode(String.self, from: data), !title.isEmpty else { return nil }
            return .title(title)
        }
        if line.hasPrefix("INGEST_MERGE ") {
            return .progress(0.98, line.hasSuffix(" NA") ? "正在处理" : "合并音视频")
        }
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count == 6, parts[0] == "INGEST_PROGRESS" else { return nil }
        // yt-dlp starts over at zero for the second stream. Reserve the final
        // two percent for merging and validation. Estimates may overshoot.
        let raw = Double(parts[4]) ?? 0
        let fraction = raw.isFinite ? min(1, max(0, raw / 100)) : 0
        let audio = parts[1] == "none"
        let value = audio ? 0.8 + 0.18 * fraction : (parts[2] == "none" ? 0.8 : 0.98) * fraction
        var label = audio ? "音频" : (parts[3].contains("x") ? String(parts[3]) : "视频")
        let speed = parts[5].trimmingCharacters(in: .whitespaces)
        if speed.first?.isNumber == true { label += " · " + speed }
        return .progress(value, label)
    }

    static func notice(for result: ProcessResult, platform: Platform, hasCookie: Bool) throws -> String? {
        let log = result.stderr.lowercased()
        let runtime = platform == .youtube && (log.contains("javascript runtime") || log.contains("challenge solving failed"))
        guard result.code != 0 else {
            if log.contains("only the preview") { return "仅可获取试看内容" }
            if runtime { return "部分画质可能不可用，请检查 Deno 和 yt-dlp" }
            if log.contains("some formats may be missing") || (platform == .bilibili && log.contains("premium member")) {
                return "仅获取到当前账号可用的画质"
            }
            return nil
        }
        let message = log.components(separatedBy: .newlines).last(where: { $0.hasPrefix("error:") }) ?? log
        let site = platform.label
        func http(_ code: Int) -> Bool {
            message.contains("http error \(code)") || message.contains("http \(code)")
        }
        if message.contains("unsupported url") {
            throw EngineError("暂不支持该链接，请尝试视频详情页")
        }
        if http(429) || message.contains("too many requests") {
            throw EngineError("\(site) 请求过于频繁，请稍后重试")
        }
        if message.contains("not available in your country") || message.contains("geo-restricted") {
            throw EngineError("该视频在当前地区不可用")
        }
        if ["login", "log in", "sign in", "private video", "premium member", "members-only", "supporter-only", "cookies"].contains(where: message.contains) {
            guard !platform.cookieDomains.isEmpty else { throw EngineError("请确认当前账号可访问该视频") }
            throw EngineError(hasCookie ? "请检查 \(site) 账号权限或更新 Cookie" : "请在设置中导入 \(site) Cookie")
        }
        if http(403) || http(412) {
            throw EngineError("\(site) 拒绝访问，请检查链接或稍后重试")
        }
        if message.contains("timed out") || message.contains("failed to establish") || message.contains("resolve host") {
            throw EngineError("无法连接\(site)，请检查网络后重试")
        }
        if runtime { throw EngineError("请安装或更新 Deno 和 yt-dlp 后重试") }
        if message.contains("requested format") || message.contains("no video formats") {
            throw EngineError("\(site) 未提供可下载的音视频，请检查权限或更新引擎")
        }
        if message.contains("video unavailable") || message.contains("not available") || http(404) {
            throw EngineError("视频不可用，请检查链接与访问权限")
        }
        throw EngineError("\(site) 下载失败（\(result.code)），请更新 yt-dlp 后重试")
    }
}
