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
    @Published var cookieError: String?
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
            do {
                let content = try String(contentsOf: url, encoding: .utf8)
                let filtered = Self.filterCookieFile(content, domains: platform.cookieDomains,
                                                     asHeader: platform == .douyin || platform == .xiaohongshu)
                guard !filtered.isEmpty else {
                    cookieError = "文件中没有可用于\(platform.label) 的 Cookie。"
                    return
                }
                setCookie(filtered, for: platform)
            } catch { cookieError = "无法读取所选文件，请选择 UTF-8 格式的 cookies.txt。" }
        }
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
            guard domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
            return asHeader ? "\(parts[5])=\(parts[6])" : line
        }
        guard !entries.isEmpty else { return "" }
        if asHeader { return entries.joined(separator: "; ") }
        return (["# Netscape HTTP Cookie File"] + entries).joined(separator: "\n") + "\n"
    }

    func setCookie(_ value: String, for platform: Platform) {
        guard !platform.cookieDomains.isEmpty else { return }
        do {
            // Re-read before saving so a damaged store is never replaced with an empty dictionary.
            var updated = try loadCookies()
            updated[platform.cookieKey] = value.isEmpty ? nil : value
            let fm = FileManager.default
            if updated.isEmpty {
                if fm.fileExists(atPath: cookieStoreURL.path) { try fm.removeItem(at: cookieStoreURL) }
            } else {
                try fm.createDirectory(at: cookieStoreURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(updated).write(to: cookieStoreURL, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cookieStoreURL.path)
            }
            cookies = updated
            cookieError = nil
        } catch { cookieError = "无法保存 Cookie，请检查文件或权限。" }
    }

    private func loadCookies() throws -> [String: String] {
        do { return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: cookieStoreURL)) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
    }
}

private extension Platform {
    var cookieKey: String { self == .xiaohongshu ? "xhsCookie" : rawValue + "Cookie" }
}
