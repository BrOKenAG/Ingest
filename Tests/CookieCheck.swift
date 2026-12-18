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

        // Login URL coverage
        for platform in Platform.allCases {
            if platform == .alipan {
                precondition(platform.cookieDomains.isEmpty && platform.loginURL?.host == "www.alipan.com")
            } else if platform.cookieDomains.isEmpty {
                precondition(platform.loginURL == nil)
            } else {
                precondition(platform.loginURL?.scheme == "https")
            }
        }

        let driveCookies = ".baidu.com\tTRUE\t/\tTRUE\t0\tBDUSS\ttest\nmail.baidu.com\tFALSE\t/\tTRUE\t0\tmail\tprivate"
        precondition(AppSettings.filterCookieFile(driveCookies, domains: Platform.baidu.cookieDomains, asHeader: true) == "BDUSS=test")

        // cURL extraction & paste parsing
        let curlSingle = """
        curl 'https://www.youtube.com/watch?v=1' \\
          -H 'user-agent: test' \\
          -H 'cookie: SID=abc; HSID=def=='
        """
        precondition(AppSettings.parseCookieInput(curlSingle, for: .youtube) == "SID=abc; HSID=def==")
        let curlFlag = #"curl -b "SESSDATA=xyz; bili_jct=123" "https://www.bilibili.com/""#
        precondition(AppSettings.parseCookieInput(curlFlag, for: .bilibili) == "SESSDATA=xyz; bili_jct=123")
        let curlEq = #"curl --header="Cookie: web_session=ok" https://www.xiaohongshu.com/"#
        precondition(AppSettings.parseCookieInput(curlEq, for: .xiaohongshu) == "web_session=ok")
        precondition(AppSettings.parseCookieInput("curl https://example.com/", for: .youtube).isEmpty)

        // HTTPCookie formatting (Netscape + header + expiry + domain filtering)
        let now = Date()
        let future = now.addingTimeInterval(3600)
        let past = now.addingTimeInterval(-3600)
        let httpOnlyCookie = HTTPCookie.cookies(withResponseHeaderFields: [
            "Set-Cookie": "SESSDATA=secret; Domain=.bilibili.com; Path=/; Secure; HttpOnly; Max-Age=3600"
        ], for: URL(string: "https://www.bilibili.com/")!).first!
        let plainCookie = HTTPCookie(properties: [
            .domain: "www.bilibili.com", .path: "/video", .name: "b_lsid", .value: "42",
            .expires: future
        ])!
        let expiredCookie = HTTPCookie(properties: [
            .domain: ".bilibili.com", .path: "/", .name: "old", .value: "dead", .expires: past
        ])!
        let foreignCookie = HTTPCookie(properties: [
            .domain: ".evilbilibili.com", .path: "/", .name: "bad", .value: "1", .expires: future
        ])!
        let formatted = AppSettings.formatCookies([plainCookie, expiredCookie, foreignCookie, httpOnlyCookie],
                                                  domains: Platform.bilibili.cookieDomains, asHeader: false, now: now)
        let httpOnlyExpiry = String(Int64(httpOnlyCookie.expiresDate!.timeIntervalSince1970))
        let plainExpiry = String(Int64(plainCookie.expiresDate!.timeIntervalSince1970))
        precondition(httpOnlyCookie.isHTTPOnly)
        precondition(formatted == "# Netscape HTTP Cookie File\n#HttpOnly_.bilibili.com\tTRUE\t/\tTRUE\t\(httpOnlyExpiry)\tSESSDATA\tsecret\nwww.bilibili.com\tFALSE\t/video\tFALSE\t\(plainExpiry)\tb_lsid\t42\n")
        let formattedHeader = AppSettings.formatCookies([plainCookie, httpOnlyCookie, foreignCookie],
                                                        domains: Platform.bilibili.cookieDomains, asHeader: true, now: now)
        precondition(formattedHeader == "SESSDATA=secret; b_lsid=42")

        // Batch import & paste
        try fm.removeItem(at: store)
        let batch = AppSettings(defaults: defaults, supportDirectory: root)
        let multiFile = [
            "# Netscape HTTP Cookie File",
            "#HttpOnly_.bilibili.com\tTRUE\t/\tTRUE\t0\tSESSDATA\tb1",
            ".xiaohongshu.com\tTRUE\t/\tTRUE\t0\tweb_session\tx1",
            ".unknown.example\tTRUE\t/\tTRUE\t0\tfoo\tbar"
        ].joined(separator: "\n")
        let imported = batch.importAllCookies(from: multiFile)
        precondition(Set(imported) == Set([.bilibili, .xiaohongshu]))
        precondition(batch.cookie(for: .xiaohongshu) == "web_session=x1")
        precondition(batch.cookie(for: .bilibili).hasPrefix("# Netscape HTTP Cookie File"))
        precondition(batch.cookie(for: .youtube).isEmpty)
        precondition(batch.importAllCookies(from: "plain=1").isEmpty && batch.cookieError != nil)
        batch.pasteCookie(for: .youtube, from: curlSingle)
        precondition(batch.cookie(for: .youtube) == "SID=abc; HSID=def==" && batch.cookieError == nil)
        batch.pasteCookie(for: .youtube, from: "   ")
        precondition(batch.cookieError != nil)

        try fm.removeItem(at: root)
        print("Cookie 旧配置、域名过滤、cURL 解析、HTTPCookie 格式化、批量导入、粘贴与损坏文件保护测试通过")
    }
}
