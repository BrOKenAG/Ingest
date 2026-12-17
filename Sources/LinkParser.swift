import Foundation

enum LinkParser {
    static func extractURLs(from text: String) -> [String] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        let links = detector.matches(in: text, range: range).compactMap { match -> String? in
            guard let url = match.url else { return nil }
            let absolute = url.absoluteString
            return absolute.hasPrefix("http") ? absolute : nil
        }
        return Array(NSOrderedSet(array: links)) as? [String] ?? links
    }

    static func platform(for urlString: String) -> Platform {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return .generic }
        func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if matches("douyin.com") || matches("iesdouyin.com") { return .douyin }
        if matches("xiaohongshu.com") || matches("xhslink.com") || matches("xhslink.cn") || matches("rednote.com") { return .xiaohongshu }
        if matches("youtube.com") || matches("youtu.be") { return .youtube }
        if matches("bilibili.com") || matches("b23.tv") { return .bilibili }
        if host.contains("instagram") { return .instagram }
        if host.contains("pinterest") || host.contains("pin.it") { return .pinterest }
        return .generic
    }
}
