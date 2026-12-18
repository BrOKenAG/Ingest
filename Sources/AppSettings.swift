import AppKit
import Foundation

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings(defaults: .standard, supportDirectory:
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("HDGet"))

    @Published var downloadDirectory: URL {
        didSet { defaults.set(downloadDirectory.path, forKey: "downloadDirectory") }
    }
    @Published var quality: Quality = .highest
    @Published private var cookies: [String: String] = [:]
    @Published var aliAccessToken: String?
    @Published var cookieError: String?
    @Published var cookieNotice: String?
    private let defaults: UserDefaults
    private let cookieStoreURL: URL

    init(defaults: UserDefaults, supportDirectory: URL) {
        self.defaults = defaults
        self.cookieStoreURL = supportDirectory.appendingPathComponent("cookies.json")
        if let path = defaults.string(forKey: "downloadDirectory") {
            downloadDirectory = URL(fileURLWithPath: path)
        } else {
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let dir = downloads.appendingPathComponent("Ingest", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            downloadDirectory = dir
        }
        do { cookies = try loadCookies() }
        catch { cookieError = "无法读取 Cookie 文件，请检查文件或权限。" }
    }

    func chooseDownloadDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            DispatchQueue.main.async { self?.downloadDirectory = url }
        }
    }

    func isConnected(_ platform: Platform) -> Bool {
        platform == .alipan ? aliAccessToken != nil : !cookie(for: platform).isEmpty
    }

    func cookie(for platform: Platform) -> String {
        cookies[platform.cookieKey] ?? ""
    }

    func importCookieFile(for platform: Platform) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "导入"
        panel.message = "选择 \(platform.label) 的 cookies.txt"
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            importCookieFile(at: url, for: platform)
        }
    }

    func importCookieFile(at url: URL, for platform: Platform) {
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            let filtered = Self.filterCookieFile(content, domains: platform.cookieDomains,
                                                 asHeader: platform.usesHeaderCookie)
            guard !filtered.isEmpty else {
                cookieNotice = nil
                cookieError = "文件中没有可用于 \(platform.label) 的 Cookie。"
                return
            }
            if saveCookie(filtered, for: platform) {
                cookieNotice = "已导入 \(platform.label)"
            }
        } catch {
            cookieNotice = nil
            cookieError = "无法读取所选文件，请选择 UTF-8 格式的 cookies.txt。"
        }
    }

    func pasteCookie(for platform: Platform, from text: String? = nil) {
        let raw = text ?? NSPasteboard.general.string(forType: .string) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cookieNotice = nil
            cookieError = "剪贴板为空。"
            return
        }
        let parsed = Self.parseCookieInput(trimmed, for: platform)
        guard !parsed.isEmpty else {
            cookieNotice = nil
            cookieError = "剪贴板中没有可用于 \(platform.label) 的 Cookie。"
            return
        }
        if saveCookie(parsed, for: platform) {
            cookieNotice = "已导入 \(platform.label)"
        }
    }

    func importAllCookieFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "导入"
        panel.message = "选择包含多个网站的 cookies.txt"
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            importAllCookieFile(at: url)
        }
    }

    func importAllCookieFile(at url: URL) {
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            _ = importAllCookies(from: content)
        } catch {
            cookieNotice = nil
            cookieError = "无法读取所选文件，请选择 UTF-8 格式的 cookies.txt。"
        }
    }

    @discardableResult
    func importAllCookies(from content: String) -> [Platform] {
        var matched: [(Platform, String)] = []
        let lines = content.components(separatedBy: .newlines)
        let isNetscape = lines.contains { $0.contains("\t") || $0.hasPrefix("# Netscape") }
        guard isNetscape else {
            cookieNotice = nil
            cookieError = "批量导入仅支持 Netscape 格式的 cookies.txt。"
            return []
        }
        for platform in Platform.allCases where !platform.cookieDomains.isEmpty {
            let filtered = Self.filterCookieFile(content, domains: platform.cookieDomains,
                                                 asHeader: platform.usesHeaderCookie)
            if !filtered.isEmpty { matched.append((platform, filtered)) }
        }
        guard !matched.isEmpty else {
            cookieNotice = nil
            cookieError = "文件中没有匹配支持网站的 Cookie。"
            return []
        }
        do {
            var updated = try loadCookies()
            for (platform, value) in matched {
                updated[platform.cookieKey] = value
            }
            try writeCookies(updated)
            cookies = updated
            cookieError = nil
            let names = matched.prefix(3).map(\.0.label).joined(separator: "、")
            let suffix = matched.count > 3 ? " 等 \(matched.count) 个网站" : ""
            cookieNotice = "已导入 \(names)\(suffix)"
            return matched.map(\.0)
        } catch {
            cookieNotice = nil
            cookieError = "无法保存 Cookie，请检查文件或权限。"
            return []
        }
    }

    nonisolated static func parseCookieInput(_ content: String, for platform: Platform) -> String {
        guard !platform.cookieDomains.isEmpty else { return "" }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("curl ") || trimmed.lowercased().hasPrefix("curl\t") {
            guard let extracted = extractCookieFromCurl(trimmed) else { return "" }
            return filterCookieFile(extracted, domains: platform.cookieDomains, asHeader: platform.usesHeaderCookie)
        }
        return filterCookieFile(content, domains: platform.cookieDomains, asHeader: platform.usesHeaderCookie)
    }

    /// 从浏览器「复制为 cURL」命令中安全提取 Cookie 值（支持 -H/--header 与 -b/--cookie）。
    nonisolated static func extractCookieFromCurl(_ command: String) -> String? {
        let normalized = command.replacingOccurrences(of: "\\\r\n", with: " ")
            .replacingOccurrences(of: "\\\n", with: " ")
        let tokens = shellTokens(normalized)
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token == "-b" || token == "--cookie" {
                if index + 1 < tokens.count {
                    let value = tokens[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty { return value }
                }
                index += 2
            } else if token.hasPrefix("--cookie=") {
                let value = String(token.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
                index += 1
            } else if token == "-H" || token == "--header" {
                if index + 1 < tokens.count {
                    let header = tokens[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if header.lowercased().hasPrefix("cookie:") {
                        let value = String(header.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !value.isEmpty { return value }
                    }
                }
                index += 2
            } else if token.hasPrefix("--header=") {
                let header = String(token.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines)
                if header.lowercased().hasPrefix("cookie:") {
                    let value = String(header.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty { return value }
                }
                index += 1
            } else {
                index += 1
            }
        }
        return nil
    }

    private nonisolated static func shellTokens(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        var hasToken = false
        for ch in input {
            if escaped {
                current.append(ch)
                escaped = false
                hasToken = true
            } else if inSingle {
                if ch == "'" { inSingle = false }
                else { current.append(ch) }
            } else if inDouble {
                if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
                else { current.append(ch) }
            } else {
                if ch == "\\" {
                    escaped = true
                    hasToken = true
                } else if ch == "'" {
                    inSingle = true
                    hasToken = true
                } else if ch == "\"" {
                    inDouble = true
                    hasToken = true
                } else if ch.isWhitespace {
                    if hasToken {
                        tokens.append(current)
                        current = ""
                        hasToken = false
                    }
                } else {
                    current.append(ch)
                    hasToken = true
                }
            }
        }
        if hasToken { tokens.append(current) }
        return tokens
    }

    private nonisolated static func acceptsCookieHost(_ host: String, domains: [String]) -> Bool {
        // 网盘登录信息会转换成请求头，不能混入同一主域下其他产品的 Cookie。
        if domains == Platform.baidu.cookieDomains || domains == Platform.quark.cookieDomains {
            return domains.contains(host)
        }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    nonisolated static func matchingCookies(_ cookies: [HTTPCookie], domains: [String], now: Date = Date()) -> [HTTPCookie] {
        guard !domains.isEmpty else { return [] }
        return cookies.filter { cookie in
            guard !cookie.name.isEmpty else { return false }
            if let expires = cookie.expiresDate, expires <= now { return false }
            let host = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return acceptsCookieHost(host, domains: domains)
        }.sorted { lhs, rhs in
            if lhs.domain != rhs.domain { return lhs.domain < rhs.domain }
            if lhs.path != rhs.path { return lhs.path < rhs.path }
            return lhs.name < rhs.name
        }
    }

    nonisolated static func formatCookies(_ cookies: [HTTPCookie], domains: [String], asHeader: Bool = false, now: Date = Date()) -> String {
        let matched = matchingCookies(cookies, domains: domains, now: now)
        guard !matched.isEmpty else { return "" }
        func clean(_ value: String) -> String {
            value.replacingOccurrences(of: "\t", with: "")
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
        }
        if asHeader {
            var seen: Set<String> = []
            let pairs: [String] = matched.compactMap { cookie in
                let name = clean(cookie.name)
                guard !name.isEmpty, seen.insert(name).inserted else { return nil }
                return "\(name)=\(clean(cookie.value))"
            }
            return pairs.joined(separator: "; ")
        }
        let lines: [String] = matched.compactMap { cookie in
            let name = clean(cookie.name)
            guard !name.isEmpty else { return nil }
            let rawDomain = clean(cookie.domain)
            let domain = cookie.isHTTPOnly ? "#HttpOnly_\(rawDomain)" : rawDomain
            let includeSubdomains = rawDomain.hasPrefix(".") ? "TRUE" : "FALSE"
            let path = cookie.path.isEmpty ? "/" : clean(cookie.path)
            let secure = cookie.isSecure ? "TRUE" : "FALSE"
            let expiry = cookie.expiresDate.map { String(Int64($0.timeIntervalSince1970)) } ?? "0"
            return "\(domain)\t\(includeSubdomains)\t\(path)\t\(secure)\t\(expiry)\t\(name)\t\(clean(cookie.value))"
        }
        guard !lines.isEmpty else { return "" }
        return (["# Netscape HTTP Cookie File"] + lines).joined(separator: "\n") + "\n"
    }

    nonisolated static func filterCookieFile(_ content: String, domains: [String], asHeader: Bool = false) -> String {
        guard !domains.isEmpty else { return "" }
        let lines = content.components(separatedBy: .newlines)
        let netscape = lines.contains { $0.contains("\t") || $0.hasPrefix("# Netscape") }
        if !netscape {
            var plain = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if plain.lowercased().hasPrefix("cookie:") {
                plain = String(plain.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !plain.contains(where: \.isNewline), !plain.hasPrefix("#"),
                  let separator = plain.firstIndex(of: "="), separator > plain.startIndex,
                  !plain[..<separator].contains(where: \.isWhitespace) else { return "" }
            return plain
        }
        let entries: [String] = lines.compactMap { line in
            guard !line.hasPrefix("#") || line.hasPrefix("#HttpOnly_") else { return nil }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 7, !parts[5].isEmpty else { return nil }
            let host = parts[0].replacingOccurrences(of: "#HttpOnly_", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            guard acceptsCookieHost(host, domains: domains) else { return nil }
            return asHeader ? "\(parts[5])=\(parts[6])" : line
        }
        guard !entries.isEmpty else { return "" }
        if asHeader { return entries.joined(separator: "; ") }
        return (["# Netscape HTTP Cookie File"] + entries).joined(separator: "\n") + "\n"
    }

    func setCookie(_ value: String, for platform: Platform) {
        _ = saveCookie(value, for: platform)
    }

    @discardableResult
    private func saveCookie(_ value: String, for platform: Platform) -> Bool {
        guard !platform.cookieDomains.isEmpty else { return false }
        do {
            // Re-read before saving so a damaged store is never replaced with an empty dictionary.
            var updated = try loadCookies()
            updated[platform.cookieKey] = value.isEmpty ? nil : value
            try writeCookies(updated)
            cookies = updated
            cookieError = nil
            if value.isEmpty { cookieNotice = nil }
            return true
        } catch {
            cookieNotice = nil
            cookieError = "无法保存 Cookie，请检查文件或权限。"
            return false
        }
    }

    private func writeCookies(_ updated: [String: String]) throws {
        let fm = FileManager.default
        if updated.isEmpty {
            if fm.fileExists(atPath: cookieStoreURL.path) { try fm.removeItem(at: cookieStoreURL) }
        } else {
            try fm.createDirectory(at: cookieStoreURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(updated).write(to: cookieStoreURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cookieStoreURL.path)
        }
    }

    private func loadCookies() throws -> [String: String] {
        do { return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: cookieStoreURL)) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
    }
}

private extension Platform {
    var cookieKey: String { self == .xiaohongshu ? "xhsCookie" : rawValue + "Cookie" }
}
