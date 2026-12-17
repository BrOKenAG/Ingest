import Foundation

// MARK: - Douyin Parser Support Types

enum MediaKind: String, Codable, Equatable {
    case image
    case video
}

struct MediaCandidate: Codable, Equatable {
    let url: URL
    let declaredWidth: Int
    let declaredHeight: Int
    let qualityRank: Int

    init(url: URL, declaredWidth: Int = 0, declaredHeight: Int = 0, qualityRank: Int = 0) {
        self.url = url
        self.declaredWidth = declaredWidth
        self.declaredHeight = declaredHeight
        self.qualityRank = qualityRank
    }
}

struct MediaItem: Codable, Identifiable, Equatable {
    let id: String
    let kind: MediaKind
    var candidates: [MediaCandidate]
    let declaredWidth: Int
    let declaredHeight: Int
    var coverCandidates: [MediaCandidate] = []
    var liveVideoCandidates: [MediaCandidate] = []
}

enum ShareLinkParser {
    static let allowedShareHosts = [
        "douyin.com", "iesdouyin.com",
        "xiaohongshu.com", "xhslink.com", "xhslink.cn", "rednote.com",
    ]
    static let allowedMediaHosts = [
        "douyin.com", "iesdouyin.com", "douyinvod.com", "douyinpic.com",
        "byteimg.com", "snssdk.com", "zjcdn.com", "bytecdn.cn",
        "xiaohongshu.com", "xhscdn.com",
    ]
    static let maxInputUTF8Bytes = 16 * 1024

    static func hostMatches(_ host: String, domains: [String]) -> Bool {
        let h = host.lowercased()
        return domains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    static func validatedShareURL(_ url: URL) -> URL? {
        validatedURL(url, allowedHosts: allowedShareHosts)
    }

    static func validatedMediaURL(_ url: URL) -> URL? {
        validatedURL(url, allowedHosts: allowedMediaHosts)
    }

    private static func validatedURL(_ url: URL, allowedHosts: [String]) -> URL? {
        guard url.absoluteString.utf8.count <= maxInputUTF8Bytes,
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard comps.user == nil, comps.password == nil else { return nil }
        guard let host = comps.host?.lowercased(), !host.isEmpty else { return nil }
        guard hostMatches(host, domains: allowedHosts) else { return nil }
        switch comps.scheme?.lowercased() {
        case "https":
            guard comps.port == nil || comps.port == 443 else { return nil }
        case "http":
            guard comps.port == nil || comps.port == 80 || comps.port == 443 else { return nil }
        default: return nil
        }
        comps.scheme = "https"
        comps.host = host
        comps.port = nil
        return comps.url
    }
}

// MARK: - Native Douyin Downloader

enum DouKService {
    static func download(source: String, cookie: String, folder: URL,
                         onProgress: @escaping @Sendable (Double) -> Void) async throws {
        guard let rawURL = URL(string: source),
              let validSource = ShareLinkParser.validatedShareURL(rawURL) else {
            throw EngineError("抖音链接无效")
        }

        let finalURL = try await expandShortLink(validSource)
        try Task.checkCancellation()

        guard let workID = DouyinPageParser.workID(from: finalURL)
                ?? DouyinPageParser.workID(from: validSource) else {
            throw EngineError("无法从抖音链接识别作品 ID")
        }
        let pathLower = finalURL.path.lowercased()
        let isNote = pathLower.contains("/note/") || pathLower.contains("/slides/")
            || (finalURL.query?.contains("is_slides=1") ?? false)

        let resolver = await MainActor.run { DouyinWebResolver() }
        let capture: DouyinWebResolver.Capture
        do {
            capture = try await resolver.resolve(workID: workID, sourceURL: finalURL, isNote: isNote, cookie: cookie)
        } catch let error as DouyinWebResolver.ResolveError {
            switch error {
            case .cancelled: throw CancellationError()
            case .timeout: throw EngineError("抖音页面解析超时，请重试")
            default: throw EngineError("抖音页面解析失败，请检查链接")
            }
        }
        try Task.checkCancellation()

        let parser = DouyinPageParser()
        let note: DouyinPageParser.ParsedNote
        do {
            note = try parser.parse(html: capture.payload, finalURL: capture.finalURL, sourceURL: finalURL)
        } catch {
            throw EngineError("未在抖音页面解析到可下载媒体")
        }

        let outDir = folder.appendingPathComponent("HDGet", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let baseTitle = sanitizeFilename(note.title, fallback: "douyin-\(workID)")
        let itemCount = max(1, note.media.count)
        let totalUnits = max(1, note.media.reduce(0) { $0 + 1 + ($1.liveVideoCandidates.isEmpty ? 0 : 1) })
        var completedUnits = 0
        for (index, item) in note.media.enumerated() {
            try Task.checkCancellation()
            let fileBase = itemCount == 1 ? baseTitle : "\(baseTitle)-\(index + 1)"
            let currentDone = completedUnits
            try await downloadCandidates(item.candidates, kind: item.kind, baseName: fileBase, into: outDir) { p in
                onProgress(min(1, max(0, (Double(currentDone) + p) / Double(totalUnits))))
            }
            completedUnits += 1
            if !item.liveVideoCandidates.isEmpty {
                try Task.checkCancellation()
                let liveDone = completedUnits
                try await downloadCandidates(item.liveVideoCandidates, kind: .video, baseName: fileBase, into: outDir) { p in
                    onProgress(min(1, max(0, (Double(liveDone) + p) / Double(totalUnits))))
                }
                completedUnits += 1
            }
        }
        onProgress(1)
    }

    private static func expandShortLink(_ url: URL) async throws -> URL {
        if DouyinPageParser.workID(from: url) != nil { return url }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(DouyinWebResolver.mobileUserAgent, forHTTPHeaderField: "User-Agent")
        let (_, response) = try await URLSession.shared.data(for: request)
        if let finalURL = response.url, ShareLinkParser.validatedShareURL(finalURL) != nil {
            return finalURL
        }
        return url
    }

    private static func downloadCandidates(_ candidates: [MediaCandidate], kind: MediaKind,
                                           baseName: String, into directory: URL,
                                           onProgress: @escaping @Sendable (Double) -> Void) async throws {
        var lastError: Error = EngineError("抖音媒体下载失败")
        for candidate in candidates {
            try Task.checkCancellation()
            do {
                var request = URLRequest(url: candidate.url)
                request.timeoutInterval = 60
                request.setValue(DouyinWebResolver.desktopUserAgent, forHTTPHeaderField: "User-Agent")
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    continue
                }
                let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                if contentType.contains("text/html") || contentType.contains("application/json") {
                    continue
                }
                let ext = fileExtension(for: kind, contentType: contentType, url: candidate.url)
                let destination = directory.appendingPathComponent(baseName).appendingPathExtension(ext)
                let temp = directory.appendingPathComponent(".part-" + UUID().uuidString)
                FileManager.default.createFile(atPath: temp.path, contents: nil)
                let handle = try FileHandle(forWritingTo: temp)
                let expected = http.expectedContentLength
                var received: Int64 = 0
                var buffer = Data()
                buffer.reserveCapacity(65_536)
                do {
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        buffer.append(byte)
                        received += 1
                        if buffer.count >= 65_536 {
                            try handle.write(contentsOf: buffer)
                            buffer.removeAll(keepingCapacity: true)
                            if expected > 0 {
                                onProgress(Double(received) / Double(expected))
                            }
                        }
                    }
                    if !buffer.isEmpty {
                        try handle.write(contentsOf: buffer)
                    }
                    try handle.close()
                } catch {
                    try? handle.close()
                    try? FileManager.default.removeItem(at: temp)
                    throw error
                }
                guard received > 1024 else {
                    try? FileManager.default.removeItem(at: temp)
                    continue
                }
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: temp, to: destination)
                onProgress(1)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func fileExtension(for kind: MediaKind, contentType: String, url: URL) -> String {
        if kind == .video {
            return (contentType.contains("quicktime") || url.pathExtension.lowercased() == "mov") ? "mov" : "mp4"
        }
        if contentType.contains("webp") { return "webp" }
        if contentType.contains("png") { return "png" }
        if contentType.contains("heic") { return "heic" }
        if contentType.contains("jpeg") || contentType.contains("jpg") { return "jpg" }
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "webp", "heic", "avif", "gif"].contains(ext) { return ext }
        return "jpg"
    }

    private static func sanitizeFilename(_ raw: String, fallback: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ":", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? fallback : prefix
    }
}
