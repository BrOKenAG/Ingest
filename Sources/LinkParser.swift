import Foundation

enum LinkParser {
    static func extractURLs(from text: String) -> [String] {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.range(of: #"^BV[A-Za-z0-9]{10}$"#, options: .regularExpression) != nil {
            return ["https://www.bilibili.com/video/" + input]
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return []
        }
        var seen = Set<String>()
        let range = NSRange(text.startIndex..., in: text)
        let matches = detector.matches(in: text, range: range)
        return matches.enumerated().compactMap { index, match in
            guard let url = match.url, let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", url.host != nil else { return nil }
            var link = videoLink(url) ?? url.absoluteString
            if platform(for: link).isDrive, var parts = URLComponents(string: link),
               !(parts.queryItems ?? []).contains(where: { ["pwd", "passcode"].contains($0.name) }) {
                let start = NSMaxRange(match.range)
                let end = index + 1 < matches.count ? matches[index + 1].range.location : range.length
                let tail = (text as NSString).substring(with: NSRange(location: start, length: end - start))
                if let code = tail.firstMatch(of: #/(?:提取码|访问码|密码)\s*[:：]?\s*([a-zA-Z0-9]{4,8})(?![a-zA-Z0-9])/#) {
                    parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "pwd", value: String(code.1))]
                    link = parts.string ?? link
                }
            }
            return seen.insert(link).inserted ? link : nil
        }
    }

    static func platform(for urlString: String) -> Platform {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return .generic }
        return Platform.allCases.first { platform in
            platform.linkDomains.contains { host == $0 || host.hasSuffix("." + $0) }
        } ?? .generic
    }

    // 仅改写明确指向单个视频的分享页，未知参数（如签名）及媒体直链原样保留。
    private static func videoLink(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), url.port == nil, url.user == nil,
              url.password == nil, url.fragment == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath.split(separator: "/")
        let query = parts.queryItems ?? []
        switch host {
        case "commons.wikimedia.org", "commons.m.wikimedia.org":
            // yt-dlp recognises the desktop File: URL with a literal colon.
            guard path.count == 2, path[0] == "wiki", query.isEmpty,
                  let prefix = path[1].range(of: #"^File(:|%3[aA])"#, options: .regularExpression),
                  prefix.upperBound < path[1].endIndex else { return nil }
            return "https://commons.wikimedia.org/wiki/File:" + path[1][prefix.upperBound...]
        case "bilibili.com", "www.bilibili.com", "m.bilibili.com", "b23.tv":
            let allowed: Set<String> = [
                "p", "t", "spm_id_from", "vd_source", "from_spmid", "spmid", "from", "buvid",
                "is_story_h5", "mid", "share_from", "share_medium", "share_plat", "share_session_id",
                "share_source", "share_tag", "timestamp", "unique_k", "up_id", "bbid", "ts"
            ]
            guard query.allSatisfy({ allowed.contains($0.name) }) else { return nil }
            var suffix = ""
            let pages = query.filter { $0.name == "p" }
            if let first = pages.first {
                guard pages.count == 1, let value = first.value, let page = Int(value), page > 0 else { return nil }
                if page > 1 { suffix = "?p=\(page)" }
            }
            if host == "b23.tv" {
                guard path.count == 1, path[0].range(of: #"^[a-zA-Z0-9]+$"#, options: .regularExpression) != nil else { return nil }
                return "https://b23.tv/\(path[0])" + suffix
            }
            guard path.count == 2, path[0] == "video",
                  path[1].range(of: #"^(BV[A-Za-z0-9]{10}|av[0-9]+)$"#, options: .regularExpression) != nil else { return nil }
            return "https://www.bilibili.com/video/\(path[1])" + suffix

        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com",
             "youtu.be", "www.youtu.be", "www.youtube-nocookie.com", "youtube-nocookie.com":
            let allowed: Set<String> = ["v", "si", "feature", "list", "index", "t", "pp", "ab_channel", "start_radio"]
            guard query.allSatisfy({ allowed.contains($0.name) }) else { return nil }
            let ids = query.filter { $0.name == "v" }
            let video: String
            if host == "youtu.be" || host == "www.youtu.be" {
                guard path.count == 1, ids.isEmpty else { return nil }
                video = String(path[0])
            } else if path == ["watch"], ids.count == 1, let id = ids[0].value {
                video = id
            } else if path.count == 2, ["shorts", "embed", "live"].contains(path[0]), ids.isEmpty {
                video = String(path[1])
            } else { return nil }
            guard video.range(of: #"^[a-zA-Z0-9_-]{11}$"#, options: .regularExpression) != nil else { return nil }
            return "https://www.youtube.com/watch?v=" + video
        default:
            return nil
        }
    }
}
