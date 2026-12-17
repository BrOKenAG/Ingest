import AppKit
import Foundation

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var downloadDirectory: URL {
        didSet { defaults.set(downloadDirectory.path, forKey: "downloadDirectory") }
    }
    @Published var quality: Quality = .highest
    @Published var douyinCookie: String {
        didSet { saveCookies() }
    }
    @Published var xhsCookie: String {
        didSet { saveCookies() }
    }
    @Published var bilibiliCookie: String {
        didSet { saveCookies() }
    }
    @Published var youtubeCookie: String {
        didSet { saveCookies() }
    }

    private let defaults = UserDefaults.standard
    private static var cookieStoreURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("HDGet", isDirectory: true).appendingPathComponent("cookies.json")
    }

    private init() {
        if let path = defaults.string(forKey: "downloadDirectory") {
            downloadDirectory = URL(fileURLWithPath: path)
        } else {
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let dir = downloads.appendingPathComponent("Ingest", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            downloadDirectory = dir
        }
        let saved = Self.loadCookies()
        douyinCookie = saved["douyinCookie"] ?? ""
        xhsCookie = saved["xhsCookie"] ?? ""
        bilibiliCookie = saved["bilibiliCookie"] ?? ""
        youtubeCookie = saved["youtubeCookie"] ?? ""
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

    func importCookieFile(domains: [String], asHeader: Bool = false, assign: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "导入"
        panel.begin { response in
            guard response == .OK, let url = panel.url,
                  let content = try? String(contentsOf: url, encoding: .utf8) else { return }
            let filtered = Self.filterCookieFile(content, domains: domains, asHeader: asHeader)
            guard !filtered.isEmpty else { return }
            DispatchQueue.main.async { assign(filtered) }
        }
    }

    nonisolated static func filterCookieFile(_ content: String, domains: [String], asHeader: Bool = false) -> String {
        let lines = content.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let netscape = lines.filter { line in
            guard !line.isEmpty, (!line.hasPrefix("#") || line.hasPrefix("#HttpOnly_")) else { return false }
            return line.split(separator: "\t", omittingEmptySubsequences: false).count == 7
        }
        guard !netscape.isEmpty else {
            var plain = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if asHeader && plain.lowercased().hasPrefix("cookie:") {
                plain = String(plain.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return plain
        }
        let matched = netscape.filter { line in
            let rawDomain = line.split(separator: "\t", omittingEmptySubsequences: false)[0]
                .replacingOccurrences(of: "#HttpOnly_", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            return domains.contains { rawDomain == $0 || rawDomain.hasSuffix("." + $0) }
        }
        let kept = matched.isEmpty ? netscape : matched
        if asHeader {
            return kept.compactMap { line in
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard parts.count == 7, !parts[5].isEmpty else { return nil }
                return "\(parts[5])=\(parts[6])"
            }.joined(separator: "; ")
        }
        return (["# Netscape HTTP Cookie File"] + kept).joined(separator: "\n") + "\n"
    }

    private func saveCookies() {
        let fm = FileManager.default
        let url = Self.cookieStoreURL
        let dict: [String: String] = [
            "douyinCookie": douyinCookie,
            "xhsCookie": xhsCookie,
            "bilibiliCookie": bilibiliCookie,
            "youtubeCookie": youtubeCookie,
        ].filter { !$0.value.isEmpty }
        if dict.isEmpty {
            try? fm.removeItem(at: url)
            return
        }
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func loadCookies() -> [String: String] {
        guard let data = try? Data(contentsOf: cookieStoreURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return [:]
        }
        return dict
    }
}
