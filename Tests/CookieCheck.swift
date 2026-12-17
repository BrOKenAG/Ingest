import Foundation

@main
struct CookieCheck {
    @MainActor static func main() throws {
        let fm = FileManager.default
        let id = "dev.rickyo.HDGet.CookieCheck." + UUID().uuidString
        let root = fm.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let defaults = UserDefaults(suiteName: id)!
        defaults.set(root.path, forKey: "downloadDirectory")
        defer { defaults.removePersistentDomain(forName: id) }
        let store = root.appendingPathComponent("cookies.json")
        let legacy = [
            "douyinCookie": "douyin=one", "xhsCookie": "xhs=two",
            "bilibiliCookie": "bili=three", "youtubeCookie": "yt=four"
        ]
        try JSONEncoder().encode(legacy).write(to: store)
        let settings = AppSettings(defaults: defaults, supportDirectory: root)
        precondition(settings.cookieError == nil && settings.downloadDirectory.path == root.path)
        precondition(settings.cookie(for: .douyin) == "douyin=one")
        precondition(settings.cookie(for: .xiaohongshu) == "xhs=two")
        precondition(settings.cookie(for: .bilibili) == "bili=three")
        precondition(settings.cookie(for: .youtube) == "yt=four")
        precondition(settings.cookie(for: .vimeo).isEmpty)

        let header = "# Netscape HTTP Cookie File\n"
        let session = "#HttpOnly_.Vimeo.com\tTRUE\t/\tTRUE\t0\tsession\ttest=="
        let empty = "player.vimeo.com\tFALSE\t/\tTRUE\t0\tempty\t"
        let other = ".examplevimeo.com\tTRUE\t/\tTRUE\t0\twrong\t1"
        let fake = ".vimeo.com.example.org\tTRUE\t/\tTRUE\t0\twrong\t2"
        let mixed = header + [other, session, fake, empty].joined(separator: "\r\n")
        let domains = Platform.vimeo.cookieDomains
        let filtered = AppSettings.filterCookieFile(mixed, domains: domains)
        precondition(filtered == header + session + "\n" + empty + "\n")
        precondition(AppSettings.filterCookieFile(mixed, domains: Platform.youtube.cookieDomains).isEmpty)
        precondition(AppSettings.filterCookieFile(mixed, domains: domains, asHeader: true) == "session=test==; empty=")
        precondition(AppSettings.filterCookieFile("Cookie: key=value", domains: []).isEmpty)
        precondition(AppSettings.filterCookieFile(" cOoKiE: k=test==; b= \n", domains: domains) == "k=test==; b=")
        for invalid in ["", " \n", "Cookie:", "Cookie: =value", "k=1\nx=2", header, other, fake] {
            precondition(AppSettings.filterCookieFile(invalid, domains: domains).isEmpty)
        }

        settings.setCookie(filtered, for: .vimeo)
        settings.setCookie("ignored=true", for: .generic)
        let saved = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: store))
        precondition(saved == legacy.merging(["vimeoCookie": filtered]) { _, new in new })
        let attributes = try fm.attributesOfItem(atPath: store.path)
        precondition(attributes[.posixPermissions] as? Int == 0o600)
        let reopened = AppSettings(defaults: defaults, supportDirectory: root)
        precondition(reopened.cookie(for: .vimeo) == filtered)
        reopened.setCookie("", for: .xiaohongshu)
        precondition(reopened.cookie(for: .xiaohongshu).isEmpty && reopened.cookie(for: .vimeo) == filtered)
        for platform in [Platform.vimeo, .douyin, .youtube, .bilibili] {
            reopened.setCookie("", for: platform)
        }
        precondition(reopened.cookieError == nil && !fm.fileExists(atPath: store.path))
        let fresh = AppSettings(defaults: defaults, supportDirectory: root)
        precondition(fresh.cookieError == nil)
        fresh.setCookie("a=1", for: .weibo)
        precondition(fresh.cookieError == nil && fresh.cookie(for: .weibo) == "a=1")

        let broken = Data(#"{"xhsCookie":"#.utf8)
        try broken.write(to: store)
        fresh.setCookie("", for: .weibo)
        precondition(fresh.cookieError != nil && fresh.cookie(for: .weibo) == "a=1")
        let damaged = AppSettings(defaults: defaults, supportDirectory: root)
        precondition(damaged.cookieError != nil)
        damaged.setCookie("new=1", for: .twitter)
        precondition(damaged.cookieError != nil && damaged.cookie(for: .twitter).isEmpty)
        let retained = try Data(contentsOf: store)
        precondition(retained == broken)
        try fm.removeItem(at: root)
        print("Cookie 旧配置、域名过滤、空值、跨站保留与清除、损坏文件保护测试通过")
    }
}
