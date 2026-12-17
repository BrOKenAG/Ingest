import Foundation

/// 原生小红书下载器：静态抓取页面初始状态，解析无水印原片（originVideoKey）与原图（ci.xiaohongshu.com）并流式落盘。
enum XHSService {
    private static let allowedShareHosts = ["xiaohongshu.com", "xhslink.com", "xhslink.cn", "rednote.com"]
    private static let maxRedirects = 8
    private static let maxPageBytes = 5 * 1024 * 1024
    private static let referer = "https://www.xiaohongshu.com/"

    static func download(source: String, cookie: String, folder: URL,
                         onProgress: @escaping @Sendable (Double) -> Void) async throws {
        guard let rawURL = URL(string: source),
              let validSource = validatedXHSURL(rawURL) else {
            throw EngineError("小红书链接无效")
        }

        let cookieHeader = normalizedCookieHeader(from: cookie)
        let parser = XHSPageParser()

        let parsedNote: XHSPageParser.ParsedNote
        do {
            parsedNote = try await fetchAndParse(url: validSource, userAgent: DouyinWebResolver.mobileUserAgent,
                                                 cookieHeader: cookieHeader, parser: parser)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 移动端 UA 失败时尝试桌面 UA 兜底（部分带 xsec_token 的桌面链接结构不同）
            parsedNote = try await fetchAndParse(url: validSource, userAgent: DouyinWebResolver.desktopUserAgent,
                                                 cookieHeader: cookieHeader, parser: parser)
        }
        try Task.checkCancellation()

        let outDir = folder.appendingPathComponent("HDGet", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let baseTitle = sanitizeFilename(parsedNote.title, fallback: "xhs-\(parsedNote.noteID)")
        let itemCount = max(1, parsedNote.media.count)
        let totalUnits = max(1, parsedNote.media.reduce(0) { $0 + 1 + ($1.liveVideoCandidates.isEmpty ? 0 : 1) })
        var completedUnits = 0
        for (index, item) in parsedNote.media.enumerated() {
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

    private static func fetchAndParse(url: URL, userAgent: String, cookieHeader: String?,
                                      parser: XHSPageParser) async throws -> XHSPageParser.ParsedNote {
        let fetched = try await fetchHTML(url, userAgent: userAgent, cookieHeader: cookieHeader)
        guard (200...299).contains(fetched.statusCode) else {
            if fetched.statusCode == 401 || fetched.statusCode == 403 {
                throw EngineError("小红书页面拒绝访问，请在设置中配置或更新 Cookie")
            }
            throw EngineError("小红书页面请求失败 HTTP \(fetched.statusCode)")
        }
        guard let html = String(data: fetched.data, encoding: .utf8) else {
            throw EngineError("小红书页面内容无法解码")
        }
        do {
            return try parser.parse(html: html, finalURL: fetched.finalURL, sourceURL: url).note
        } catch XHSPageParser.ParseError.stateNotFound {
            let hint = cookieHeader == nil ? "请在设置中配置小红书 Cookie 后重试" : "请检查链接或更新小红书 Cookie"
            throw EngineError("未能从小红书页面读取笔记数据，\(hint)")
        } catch {
            throw EngineError("未在小红书页面解析到可下载媒体，请检查链接")
        }
    }

    private static func fetchHTML(_ url: URL, userAgent: String, cookieHeader: String?) async throws
        -> (finalURL: URL, statusCode: Int, data: Data) {
        var current = url
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        var redirects = 0
        var visited: Set<String> = []

        while true {
            try Task.checkCancellation()
            var identity = URLComponents(url: current, resolvingAgainstBaseURL: false)
            identity?.fragment = nil
            guard visited.insert(identity?.string ?? current.absoluteString).inserted else {
                throw EngineError("小红书链接重定向次数过多")
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw EngineError("小红书页面请求超时，请重试") }

            var request = URLRequest(url: current)
            request.httpMethod = "GET"
            request.timeoutInterval = min(25, remaining)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(referer, forHTTPHeaderField: "Referer")
            request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if let cookieHeader, !cookieHeader.isEmpty {
                request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }

            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = min(25, remaining)
            config.timeoutIntervalForResource = remaining
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            let delegate = NoRedirectDelegate()
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { session.invalidateAndCancel() }

            let (finalURL, statusCode, data, location) = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse,
                      let responseURL = http.url,
                      let validURL = validatedXHSURL(responseURL) else {
                    throw EngineError("小红书链接跳转到不受信任的地址")
                }
                let loc = (300...399).contains(http.statusCode)
                    ? http.value(forHTTPHeaderField: "Location") : nil
                var collected = Data()
                if loc == nil {
                    if http.expectedContentLength > Int64(maxPageBytes) {
                        throw EngineError("小红书页面响应过大")
                    }
                    collected.reserveCapacity(min(maxPageBytes, 256 * 1024))
                    for try await byte in bytes {
                        guard collected.count < maxPageBytes else {
                            throw EngineError("小红书页面响应过大")
                        }
                        collected.append(byte)
                        if collected.count.isMultiple(of: 16 * 1024) {
                            try Task.checkCancellation()
                            guard ProcessInfo.processInfo.systemUptime < deadline else {
                                throw EngineError("小红书页面请求超时，请重试")
                            }
                        }
                    }
                }
                return (validURL, http.statusCode, collected, loc)
            } onCancel: {
                session.invalidateAndCancel()
            }

            if let location {
                redirects += 1
                guard redirects <= maxRedirects else {
                    throw EngineError("小红书链接重定向次数过多")
                }
                guard let next = URL(string: location, relativeTo: finalURL)?.absoluteURL,
                      let validated = validatedXHSURL(next) else {
                    throw EngineError("小红书链接跳转到不受信任的地址")
                }
                current = validated
                continue
            }
            return (finalURL, statusCode, data)
        }
    }

    private static func downloadCandidates(_ candidates: [MediaCandidate], kind: MediaKind,
                                           baseName: String, into directory: URL,
                                           onProgress: @escaping @Sendable (Double) -> Void) async throws {
        var lastError: Error = EngineError("小红书媒体下载失败")
        for candidate in candidates {
            try Task.checkCancellation()
            do {
                var request = URLRequest(url: candidate.url)
                request.timeoutInterval = 60
                request.setValue(DouyinWebResolver.desktopUserAgent, forHTTPHeaderField: "User-Agent")
                request.setValue(referer, forHTTPHeaderField: "Referer")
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

    private static func validatedXHSURL(_ url: URL) -> URL? {
        guard let valid = ShareLinkParser.validatedShareURL(url),
              let host = valid.host,
              ShareLinkParser.hostMatches(host, domains: allowedShareHosts) else { return nil }
        return valid
    }

    private static func normalizedCookieHeader(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filtered = AppSettings.filterCookieFile(trimmed, domains: ["xiaohongshu.com", "xhscdn.com"], asHeader: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return filtered.isEmpty ? nil : filtered
    }

    private static func fileExtension(for kind: MediaKind, contentType: String, url: URL) -> String {
        if kind == .video {
            return (contentType.contains("quicktime") || url.pathExtension.lowercased() == "mov") ? "mov" : "mp4"
        }
        if contentType.contains("webp") { return "webp" }
        if contentType.contains("png") { return "png" }
        if contentType.contains("heic") { return "heic" }
        if contentType.contains("avif") { return "avif" }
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

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
