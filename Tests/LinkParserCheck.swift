import Foundation

@main
struct LinkParserCheck {
    static func main() {
        let video = "aB_c-9xyZ12"
        let watch = "https://www.youtube.com/watch?v=\(video)"
        let bv = "BV1GJ411x7h7"
        let bili = "https://www.bilibili.com/video/\(bv)"
        let shares = """
        【分享】https://m.bilibili.com/video/\(bv)/?p=2&spm_id_from=123.456&vd_source=X
        https://youtu.be/\(video)?si=ABcd&t=12
        \(bili)?p=2
        https://m.youtube.com/shorts/\(video)?feature=share
        \(bili)?p=1
        \(watch)&list=PLabcd&index=5
        https://www.youtube-nocookie.com/embed/\(video)
        \(bili)?p=3
        https://b23.tv/ABcDx12?share_source=copy_web
        """
        precondition(LinkParser.extractURLs(from: shares) == [
            bili + "?p=2", watch, bili, bili + "?p=3", "https://b23.tv/ABcDx12"
        ])
        precondition(LinkParser.extractURLs(from: " \(bv)\n") == [bili])
        precondition(LinkParser.extractURLs(from: "http://m.bilibili.com/video/av123?p=4") ==
                     ["https://www.bilibili.com/video/av123?p=4"])
        precondition(LinkParser.extractURLs(from: "https://www.youtube.com/live/\(video)?si=x") == [watch])

        precondition(LinkParser.extractURLs(from: "https://commons.m.wikimedia.org/wiki/File%3AExample.webm") ==
                     ["https://commons.wikimedia.org/wiki/File:Example.webm"])

        let unchanged = [
            "https://www.youtube.com/playlist?list=PLabcd",
            "https://www.youtube.com/clip/\(video)",
            "\(watch)&v=another1234", "\(watch)&sig=a%2Fb%3D&si=x",
            "\(bili)?p=2&p=3", "\(bili)?p=0", "\(bili)?p=2&w_rid=abc",
            "https://www.xiaohongshu.com/explore/123?xsec_token=abc%2Bdef",
            "https://cdn.example.com/clip.mp4?Signature=xyz%2Fa%3D&Expires=123",
            "https://instagram.com.example.org/reels/abc"
        ]
        for link in unchanged {
            precondition(LinkParser.extractURLs(from: link) == [link], link)
        }
        precondition(LinkParser.extractURLs(from: "ftp://files.example.com/a not-a-link").isEmpty)

        let sites: [String: Platform] = [
            "b23.tv": .bilibili, "m.bilibili.com": .bilibili, "youtu.be": .youtube,
            "music.youtube.com": .youtube, "xhslink.cn": .xiaohongshu, "v.douyin.com": .douyin,
            "www.instagram.com": .instagram, "pin.it": .pinterest, "player.vimeo.com": .vimeo,
            "vt.tiktok.com": .tiktok, "X.com": .twitter, "mobile.twitter.com": .twitter,
            "clips.twitch.tv": .twitch, "fb.watch": .facebook, "dai.ly": .dailymotion,
            "m.weibo.cn": .weibo, "www.ixigua.com": .xigua,
            "evilinstagram.com": .generic, "pin.it.example.com": .generic,
            "google.com": .generic, "youtube.com.example.org": .generic
        ]
        for (host, platform) in sites {
            precondition(LinkParser.platform(for: "https://\(host)/123") == platform, host)
        }
        precondition(Platform.generic.cookieDomains.isEmpty)
        for platform in Platform.allCases where platform != .generic {
            guard let primary = platform.cookieDomains.first else { preconditionFailure(platform.label) }
            precondition(!primary.hasPrefix("."))
            precondition(LinkParser.platform(for: "https://\(primary)/") == platform)
        }
        print("分享链接规范化、分 P、去重、签名保留及平台域名测试通过")
    }
}
