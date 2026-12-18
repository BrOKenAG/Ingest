import AppKit

private typealias JSON = [String: Any]

private extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String {
        self[key] as? String ?? (self[key] as? NSNumber)?.stringValue ?? ""
    }

    func require(_ key: String) throws -> String {
        let value = string(key)
        guard !value.isEmpty else { throw EngineError("网盘未返回 \(key)，请检查登录和分享权限") }
        return value
    }
}

private final class DriveTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let platform: Platform
    let progress: @Sendable (Double) -> Void

    init(_ platform: Platform, progress: @escaping @Sendable (Double) -> Void) {
        self.platform = platform
        self.progress = progress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard task is URLSessionDownloadTask, let url = request.url,
              DriveShare.allowed(url, platform) else { completionHandler(nil); return }
        var next = request
        if url.host != response.url?.host {
            next.setValue(nil, forHTTPHeaderField: "Cookie")
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            progress(min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

@MainActor
final class DriveShare {
    struct File {
        let name: String
        let size: Int64
        let url: URL
    }

    private let platform: Platform
    private let id: String
    private let code: String
    private let configuration: URLSessionConfiguration
    private var cookie: String
    private var headers = [String: String]()
    private let invalid = EngineError("分享不可用，请检查提取码、有效期或登录状态")

    init(_ job: DownloadTask, cookie: String, aliAccessToken: String? = nil, configuration: URLSessionConfiguration = .ephemeral) throws {
        guard job.platform.isDrive, let parts = URLComponents(string: job.source),
              parts.user == nil, parts.password == nil, parts.port == nil,
              LinkParser.platform(for: job.source) == job.platform,
              let match = parts.path.firstMatch(of: #/^/s/([a-zA-Z0-9_-]+)(?:/.*)?$/#) else {
            throw EngineError("请粘贴网盘的 /s/ 分享链接")
        }
        platform = job.platform
        id = String(match.1)
        code = parts.queryItems?.first { ["pwd", "passcode"].contains($0.name) }?.value ?? ""
        self.cookie = platform == .alipan ? "" : cookie
        if platform == .alipan, let aliAccessToken {
            headers["Authorization"] = "Bearer " + aliAccessToken
        }
        self.configuration = configuration
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
    }

    nonisolated static func allowed(_ url: URL, _ platform: Platform) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        let domains: [String]
        switch platform {
        case .quark:
            // 夸克分享直链也会分配到区域 PDS 下载节点。
            if host.wholeMatch(of: #/dl-pc-[a-z0-9]+\.pds\.quark\.cn/#) != nil { return true }
            domains = ["drive.quark.cn"]
        case .baidu: domains = ["baidupcs.com", "pan.baidu.com", "baidubce.com"]
        case .alipan: domains = ["alipan.com", "aliyundrive.com", "aliyuncs.com"]
        default: return false
        }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private enum QuarkError: Error { case linkRejected }

    private func api(_ endpoint: String, query: [String: String] = [:], body: JSON? = nil,
                     form: [String: String]? = nil) async throws -> JSON {
        guard var parts = URLComponents(string: endpoint) else { throw invalid }
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw invalid }
        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = headers
        request.setValue(platform.loginURL?.absoluteString, forHTTPHeaderField: "Referer")
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else if let form {
            var values = URLComponents()
            values.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = values.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        }
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: DriveTransfer(platform) { _ in })
        guard let http = response as? HTTPURLResponse else { throw invalid }
        Diagnostics.shared.record(.api, platform: platform, code: http.statusCode)
        guard let result = try? JSONSerialization.jsonObject(with: data) as? JSON else {
            throw EngineError("\(platform.label)未返回有效数据（HTTP \(http.statusCode)）")
        }
        if platform == .quark, let fields = http.allHeaderFields as? [String: String] {
            var pairs = cookie.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            for update in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) where update.domain == ".quark.cn" {
                pairs.removeAll { $0.hasPrefix(update.name + "=") }
                if update.expiresDate ?? .distantFuture > Date() { pairs.append(update.name + "=" + update.value) }
            }
            cookie = pairs.joined(separator: "; ")
        }
        let code = result.string(platform == .baidu ? "errno" : "code")
        if platform == .quark, url.path == "/1/clouddrive/file/download", code == "23018" {
            throw QuarkError.linkRejected
        }
        if platform == .quark && code == "31001" {
            Diagnostics.shared.record(.loginRequired, platform: platform, code: 31001)
            throw EngineError("夸克网盘需要登录，请在设置 → 网站中登录后重试（31001）")
        }
        guard (200...299).contains(http.statusCode), code.isEmpty || code == "0" else {
            Diagnostics.shared.record(.failed, platform: platform, code: Int(code))
            let stage = ["download", "sharedownload", "get_share_link_download_url"].contains(url.lastPathComponent)
                ? "获取下载地址失败，请检查网站登录和下载权限" : "分享解析失败，请检查提取码和有效期"
            let reason = code.isEmpty ? "HTTP \(http.statusCode)" : String(code.prefix(36))
            throw EngineError("\(platform.label)\(stage)（\(reason)）")
        }
        return result
    }

    private enum Selection {
        case open(JSON)
        case downloadItem(JSON)
        case downloadCurrent
        case nextPage
    }

    @MainActor
    private final class PickerTarget: NSObject {
        let onChange: (Int) -> Void
        init(_ onChange: @escaping (Int) -> Void) { self.onChange = onChange }
        @objc func changed(_ sender: NSPopUpButton) { onChange(sender.indexOfSelectedItem) }
    }

    private func validateName(_ name: String) throws -> String {
        guard !name.isEmpty, !name.hasPrefix("."),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)) == nil
        else { throw EngineError("网盘返回的文件或文件夹名称无效") }
        return name
    }

    private func choose(_ files: [JSON], name: String, folder: (JSON) -> Bool, more: Bool,
                        allowFolderDownload: Bool = false) throws -> Selection {
        try Task.checkCancellation()
        guard !files.isEmpty else { throw EngineError("分享中没有可下载的文件") }
        if files.count == 1 && !more && !folder(files[0]) { return .downloadItem(files[0]) }
        let alert = NSAlert()
        alert.messageText = platform.label
        alert.informativeText = allowFolderDownload ? "选择文件或文件夹" : "选择文件下载，或打开文件夹"
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
        for (index, file) in files.enumerated() {
            menu.addItem(withTitle: "\(index + 1). " + (folder(file) ? "📁 " : "") + (try file.require(name)))
        }
        alert.accessoryView = menu
        if allowFolderDownload {
            let primary = alert.addButton(withTitle: "下载文件夹")
            let secondary = alert.addButton(withTitle: "打开文件夹")
            alert.addButton(withTitle: "取消")
            if more { alert.addButton(withTitle: "下一页") }
            let flags = files.map(folder)
            let sync: (Int) -> Void = { index in
                let isDir = index >= 0 && index < flags.count && flags[index]
                primary.title = isDir ? "下载文件夹" : "下载文件"
                secondary.title = isDir ? "打开文件夹" : "下载全部"
            }
            sync(0)
            let target = PickerTarget(sync)
            menu.target = target
            menu.action = #selector(PickerTarget.changed(_:))
            let response = withExtendedLifetime(target) { alert.runModal() }
            let selected = files[menu.indexOfSelectedItem]
            let isDir = folder(selected)
            switch response {
            case .alertFirstButtonReturn: return .downloadItem(selected)
            case .alertSecondButtonReturn: return isDir ? .open(selected) : .downloadCurrent
            case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
                return .nextPage
            default: throw CancellationError()
            }
        }
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: "取消")
        if more { alert.addButton(withTitle: "下一页") }
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let selected = files[menu.indexOfSelectedItem]
            return folder(selected) ? .open(selected) : .downloadItem(selected)
        case .alertThirdButtonReturn: return .nextPage
        default: throw CancellationError()
        }
    }

    func resolve() async throws -> File {
        switch platform {
        case .quark: return try await quark()
        case .baidu: return try await baidu()
        case .alipan: return try await ali()
        default: throw invalid
        }
    }

    func download(stage: URL, directory: URL, onTitle: (String) -> Void = { _ in },
                  progress: @escaping @Sendable (Int, Int, Double) -> Void) async throws -> [URL] {
        if platform == .quark {
            return try await downloadQuark(stage: stage, directory: directory, onTitle: onTitle, progress: progress)
        }
        let file = try await resolve()
        try Task.checkCancellation()
        onTitle(file.name)
        let saved = try await save(file, stage: stage, directory: directory) { fraction in
            progress(1, 1, fraction)
        }
        return [saved]
    }

    private func file(_ item: JSON, name: String, link: String) throws -> File {
        guard var parts = URLComponents(string: link) else { throw EngineError("下载地址格式错误") }
        // 仅升级初始地址。保留签名查询串，重定向仍逐跳要求 HTTPS。
        if platform == .quark, parts.scheme == "http", parts.port == nil || parts.port == 80 {
            parts.scheme = "https"
            parts.port = nil
        }
        guard let url = parts.url, Self.allowed(url, platform) else {
            Diagnostics.shared.record(.rejectedAddress, platform: platform)
            throw EngineError("下载地址未通过安全校验（\(parts.host ?? "未知主机")）")
        }
        guard let size = Int64(item.string("size")), size >= 0 else {
            Diagnostics.shared.record(.invalidSize, platform: platform)
            throw EngineError("未获取到有效的文件大小")
        }
        return File(name: try item.require(name), size: size, url: url)
    }

    private static let quarkRoot = "https://drive-pc.quark.cn/1/clouddrive/"
    private static let quarkClient = ["pr": "ucpro", "fr": "pc", "sys": "win32", "ve": "6.9.7.761"]
    private static let maxFolderDepth = 20
    private static let maxFolderFiles = 500

    private struct QuarkEntry {
        let fid: String
        let shareFidToken: String
        let parentFid: String
        let page: Int
        let row: JSON
        let relativeDirectory: [String]
    }

    private func configureQuarkHeaders() {
        headers["Origin"] = "https://pan.quark.cn"
        headers["User-Agent"] = "Mozilla/5.0 QuarkPC/6.9.7.761"
    }

    private func quarkShareToken() async throws -> String {
        let auth = try await api(Self.quarkRoot + "share/sharepage/token", query: Self.quarkClient,
                                 body: ["pwd_id": id, "passcode": code])
        guard let data = auth["data"] as? JSON else { throw EngineError("夸克未返回分享凭证") }
        return try data.require("stoken")
    }

    private func quarkListPage(folder: String, page: Int, token: String) async throws -> (rows: [JSON], hasMore: Bool) {
        var params = Self.quarkClient
        params["pwd_id"] = id
        params["stoken"] = token
        params["pdir_fid"] = folder
        params["_page"] = String(page)
        params["_size"] = "50"
        let result = try await api(Self.quarkRoot + "share/sharepage/detail", query: params)
        guard let rows = (result["data"] as? JSON)?["list"] as? [JSON] else { throw EngineError("夸克未返回文件列表") }
        let total = Int((result["metadata"] as? JSON)?.string("_total") ?? "")
        let hasMore = rows.count == 50 && (total == nil || page * 50 < total!)
        return (rows, hasMore)
    }

    private static func isQuarkFolder(_ row: JSON) -> Bool {
        row["dir"] as? Bool == true || row.string("file_type") == "0"
    }

    private func quarkDownloadURL(for entry: QuarkEntry, token: inout String) async throws -> File {
        var current = entry
        var retried = false
        while true {
            let payload: JSON = ["pwd_id": id, "stoken": token, "fids": [current.fid],
                                 "fids_token": [current.shareFidToken]]
            let download: JSON
            do {
                download = try await api(Self.quarkRoot + "file/download", query: Self.quarkClient, body: payload)
            } catch QuarkError.linkRejected {
                guard !retried else {
                    Diagnostics.shared.record(.failed, platform: platform, code: 23018)
                    throw EngineError("夸克未提供下载地址（23018），请在官网检查该文件能否直接下载")
                }
                Diagnostics.shared.record(.retry, platform: platform, code: 23018)
                retried = true
                try await Task.sleep(nanoseconds: 1_000_000_000)
                token = try await quarkShareToken()
                let refreshed = try await quarkListPage(folder: current.parentFid, page: current.page, token: token)
                guard let original = refreshed.rows.first(where: { $0.string("fid") == current.fid && !Self.isQuarkFolder($0) }) else {
                    throw EngineError("文件列表已变化，请重新选择文件")
                }
                current = QuarkEntry(fid: current.fid, shareFidToken: try original.require("share_fid_token"),
                                     parentFid: current.parentFid, page: current.page, row: original,
                                     relativeDirectory: current.relativeDirectory)
                continue
            }
            guard let first = (download["data"] as? [JSON])?.first else {
                throw EngineError("夸克未返回下载信息")
            }
            let link = first.string("download_url")
            guard !link.isEmpty else { throw EngineError("夸克未提供直链，请检查下载权限") }
            var metadata = current.row
            if current.row.string("size").isEmpty { metadata["size"] = first["size"] }
            return try file(metadata, name: "file_name", link: link)
        }
    }

    private func collectQuarkFolder(fid: String, relative: [String], depth: Int, token: String,
                                    visited: inout Set<String>, entries: inout [QuarkEntry]) async throws {
        try Task.checkCancellation()
        guard depth <= Self.maxFolderDepth else {
            throw EngineError("文件夹层级过深（超过 \(Self.maxFolderDepth) 层），请进入子文件夹下载")
        }
        guard visited.insert(fid).inserted else { return }
        var page = 1
        while true {
            try Task.checkCancellation()
            let listing = try await quarkListPage(folder: fid, page: page, token: token)
            for row in listing.rows {
                let itemFid = try row.require("fid")
                let itemName = try validateName(try row.require("file_name"))
                if Self.isQuarkFolder(row) {
                    try await collectQuarkFolder(fid: itemFid, relative: relative + [itemName], depth: depth + 1,
                                                 token: token, visited: &visited, entries: &entries)
                } else {
                    guard entries.count < Self.maxFolderFiles else {
                        throw EngineError("文件夹内文件数量超过 \(Self.maxFolderFiles) 个，请进入子文件夹分批下载")
                    }
                    entries.append(QuarkEntry(fid: itemFid, shareFidToken: try row.require("share_fid_token"),
                                              parentFid: fid, page: page, row: row, relativeDirectory: relative))
                }
            }
            guard listing.hasMore else { break }
            page += 1
        }
    }

    private func quark() async throws -> File {
        configureQuarkHeaders()
        var token = try await quarkShareToken()
        var folder = "0", page = 1
        while true {
            let listing = try await quarkListPage(folder: folder, page: page, token: token)
            let selection = try choose(listing.rows, name: "file_name", folder: Self.isQuarkFolder, more: listing.hasMore)
            switch selection {
            case .nextPage:
                page += 1
            case .open(let row):
                folder = try row.require("fid")
                page = 1
            case .downloadItem(let row):
                let entry = QuarkEntry(fid: try row.require("fid"), shareFidToken: try row.require("share_fid_token"),
                                       parentFid: folder, page: page, row: row, relativeDirectory: [])
                return try await quarkDownloadURL(for: entry, token: &token)
            case .downloadCurrent:
                throw EngineError("请先选择单个文件")
            }
        }
    }

    func downloadQuarkFolder(fid: String, name: String, stage: URL, directory: URL,
                             onTitle: (String) -> Void = { _ in },
                             progress: @escaping @Sendable (Int, Int, Double) -> Void) async throws -> [URL] {
        configureQuarkHeaders()
        var token = try await quarkShareToken()
        return try await downloadQuarkFolder(fid: fid, name: name, token: &token, stage: stage,
                                             directory: directory, onTitle: onTitle, progress: progress)
    }

    private func downloadQuarkFolder(fid: String, name: String, token: inout String, stage: URL, directory: URL,
                                     onTitle: (String) -> Void,
                                     progress: @escaping @Sendable (Int, Int, Double) -> Void) async throws -> [URL] {
        let folderName = try validateName(name)
        var visited = Set<String>()
        var entries = [QuarkEntry]()
        try await collectQuarkFolder(fid: fid, relative: [], depth: 0, token: token, visited: &visited, entries: &entries)
        guard !entries.isEmpty else { throw EngineError("文件夹中没有可下载的文件") }
        let fm = FileManager.default
        var rootTarget = directory.appendingPathComponent(folderName)
        var suffix = 1
        while fm.fileExists(atPath: rootTarget.path) {
            rootTarget = directory.appendingPathComponent("\(folderName)-\(suffix)")
            suffix += 1
        }
        try fm.createDirectory(at: rootTarget, withIntermediateDirectories: true)
        onTitle(rootTarget.lastPathComponent)
        let total = entries.count
        let totalBytes = entries.reduce(Int64(0)) { sum, entry in
            sum + max(0, Int64(entry.row.string("size")) ?? 0)
        }
        var completedBytes: Double = 0
        var saved = [URL]()
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let file = try await quarkDownloadURL(for: entry, token: &token)
            let destination = entry.relativeDirectory.reduce(rootTarget) { $0.appendingPathComponent($1) }
            if !fm.fileExists(atPath: destination.path) {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            }
            let baseBytes = completedBytes
            let fileSize = Double(max(0, file.size))
            let url = try await save(file, stage: stage, directory: destination) { fraction in
                let overall: Double
                if totalBytes > 0 {
                    overall = min(0.99, (baseBytes + fileSize * fraction) / Double(totalBytes))
                } else {
                    overall = min(0.99, (Double(index) + fraction) / Double(total))
                }
                progress(index + 1, total, overall)
            }
            completedBytes += fileSize
            saved.append(url)
            let doneOverall = totalBytes > 0
                ? min(0.99, completedBytes / Double(totalBytes))
                : min(0.99, Double(index + 1) / Double(total))
            progress(index + 1, total, doneOverall)
        }
        return saved
    }

    private func downloadQuark(stage: URL, directory: URL, onTitle: (String) -> Void,
                               progress: @escaping @Sendable (Int, Int, Double) -> Void) async throws -> [URL] {
        configureQuarkHeaders()
        var token = try await quarkShareToken()
        var folder = "0", folderName = "", page = 1
        while true {
            let listing = try await quarkListPage(folder: folder, page: page, token: token)
            let selection = try choose(listing.rows, name: "file_name", folder: Self.isQuarkFolder,
                                       more: listing.hasMore, allowFolderDownload: true)
            switch selection {
            case .nextPage:
                page += 1
            case .open(let row):
                folder = try row.require("fid")
                folderName = try row.require("file_name")
                page = 1
            case .downloadCurrent:
                let targetName = folderName.isEmpty ? "夸克分享-\(id.prefix(8))" : folderName
                return try await downloadQuarkFolder(fid: folder, name: targetName, token: &token, stage: stage,
                                                     directory: directory, onTitle: onTitle, progress: progress)
            case .downloadItem(let row):
                let fid = try row.require("fid")
                if Self.isQuarkFolder(row) {
                    return try await downloadQuarkFolder(fid: fid, name: try row.require("file_name"), token: &token,
                                                         stage: stage, directory: directory, onTitle: onTitle,
                                                         progress: progress)
                }
                let entry = QuarkEntry(fid: fid, shareFidToken: try row.require("share_fid_token"),
                                       parentFid: folder, page: page, row: row, relativeDirectory: [])
                let file = try await quarkDownloadURL(for: entry, token: &token)
                try Task.checkCancellation()
                onTitle(file.name)
                let saved = try await save(file, stage: stage, directory: directory) { fraction in
                    progress(1, 1, fraction)
                }
                return [saved]
            }
        }
    }

    private func baidu() async throws -> File {
        let root = "https://pan.baidu.com/"
        let client = ["app_id": "250528", "web": "1", "channel": "chunlei", "clienttype": "0"]
        let short = id.hasPrefix("1") ? String(id.dropFirst()) : id
        var key = ""
        if !code.isEmpty {
            var verify = client
            verify["surl"] = short
            let response = try await api(root + "share/verify", query: verify, form: ["pwd": code])
            let encoded = try response.require("randsk")
            key = encoded.removingPercentEncoding ?? encoded
            cookie += (cookie.isEmpty ? "" : "; ") + "BDCLND=" + encoded
        }
        var page = 1, path = ""
        while true {
            var query = client
            query["shorturl"] = short
            query["page"] = String(page)
            query["num"] = "100"
            if path.isEmpty { query["root"] = "1" } else { query["dir"] = path }
            let listing = try await api(root + "share/list", query: query)
            guard let rows = listing["list"] as? [JSON] else { throw invalid }
            let folder: (JSON) -> Bool = { $0.string("isdir") == "1" }
            let row: JSON
            switch try choose(rows, name: "server_filename", folder: folder, more: rows.count == 100) {
            case .nextPage: page += 1; continue
            case .open(let selected): path = try selected.require("path"); page = 1; continue
            case .downloadItem(let selected): row = selected
            case .downloadCurrent: throw EngineError("请先选择单个文件")
            }
            var config = client
            config["surl"] = id
            config["fields"] = "sign,timestamp"
            let signature = try await api(root + "share/tplconfig", query: config)
            guard let data = signature["data"] as? JSON else { throw invalid }
            var params = client
            params["sign"] = try data.require("sign")
            params["timestamp"] = try data.require("timestamp")
            let fid = try row.require("fs_id")
            var form = ["encrypt": "0", "product": "share", "timestamp": try data.require("timestamp"),
                        "uk": try listing.require("uk"), "primaryid": try listing.require("share_id"),
                        "fid_list": String(decoding: try JSONSerialization.data(withJSONObject: [fid]), as: UTF8.self)]
            if !key.isEmpty {
                form["extra"] = String(decoding: try JSONSerialization.data(withJSONObject: ["sekey": key]), as: UTF8.self)
            }
            let response = try await api(root + "api/sharedownload", query: params, form: form)
            guard let first = (response["list"] as? [JSON])?.first else { throw invalid }
            return try file(row, name: "server_filename", link: first.require("dlink"))
        }
    }

    private func ali() async throws -> File {
        let root = "https://api.aliyundrive.com/"
        headers["Origin"] = "https://www.alipan.com"
        let auth = try await api(root + "v2/share_link/get_share_token", body: ["share_id": id, "share_pwd": code])
        headers["X-Share-Token"] = try auth.require("share_token")
        var folder = "root", marker = ""
        while true {
            let response = try await api(root + "adrive/v2/file/list_by_share",
                                         body: ["share_id": id, "parent_file_id": folder, "limit": 100, "marker": marker])
            guard let rows = response["items"] as? [JSON] else { throw invalid }
            let next = response.string("next_marker")
            let isFolder: (JSON) -> Bool = { $0.string("type") == "folder" }
            let row: JSON
            switch try choose(rows, name: "name", folder: isFolder, more: !next.isEmpty) {
            case .nextPage: marker = next; continue
            case .open(let selected): folder = try selected.require("file_id"); marker = ""; continue
            case .downloadItem(let selected): row = selected
            case .downloadCurrent: throw EngineError("请先选择单个文件")
            }
            let fid = try row.require("file_id")
            let payload: JSON = ["share_id": id, "file_id": fid, "expire_sec": 600]
            let download = try await api(root + "v2/file/get_share_link_download_url", body: payload)
            return try file(row, name: "name", link: download.require("download_url"))
        }
    }

    func save(_ file: File, stage: URL, directory: URL,
              progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard Self.allowed(file.url, platform), !file.name.isEmpty, !file.name.hasPrefix("."),
              file.name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)) == nil
        else { throw EngineError("网盘返回的文件名或下载地址无效") }
        var request = URLRequest(url: file.url)
        request.setValue(platform.loginURL?.absoluteString, forHTTPHeaderField: "Referer")
        if platform == .quark {
            request.setValue(headers["User-Agent"], forHTTPHeaderField: "User-Agent")
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        } else if platform == .baidu {
            request.setValue("pan.baidu.com", forHTTPHeaderField: "User-Agent")
            if let value = cookie.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { $0.hasPrefix("BDUSS=") }), file.url.host?.hasSuffix(".baidupcs.com") == true {
                request.setValue(value, forHTTPHeaderField: "Cookie")
            }
        }
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (temporary, response) = try await session.download(for: request, delegate: DriveTransfer(platform, progress: progress))
        let fm = FileManager.default
        let staged = stage.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staged) }
        try fm.moveItem(at: temporary, to: staged)
        try Task.checkCancellation()
        Diagnostics.shared.record(.transfer, platform: platform, code: (response as? HTTPURLResponse)?.statusCode)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let final = response.url, Self.allowed(final, platform),
              let size = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) == file.size
        else { throw EngineError("网盘下载失败或文件大小不符，请重试") }
        let name = file.name as NSString
        var target = directory.appendingPathComponent(file.name)
        var index = 1
        while fm.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(name.deletingPathExtension)-\(index)")
            if !name.pathExtension.isEmpty { target.appendPathExtension(name.pathExtension) }
            index += 1
        }
        try fm.moveItem(at: staged, to: target)
        return target
    }
}
