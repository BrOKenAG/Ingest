import Foundation

enum Platform: String, Identifiable, CaseIterable {
    case douyin
    case xiaohongshu
    case youtube
    case bilibili
    case instagram
    case pinterest
    case vimeo
    case tiktok
    case twitter
    case twitch
    case facebook
    case dailymotion
    case weibo
    case xigua
    case wikimedia
    case quark, baidu, alipan
    case generic

    var isDrive: Bool { self == .quark || self == .baidu || self == .alipan }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .douyin: return "抖音"
        case .xiaohongshu: return "小红书"
        case .youtube: return "YouTube"
        case .bilibili: return "B站"
        case .instagram: return "Instagram"
        case .pinterest: return "Pinterest"
        case .vimeo: return "Vimeo"
        case .tiktok: return "TikTok"
        case .twitter: return "X / Twitter"
        case .twitch: return "Twitch"
        case .facebook: return "Facebook"
        case .dailymotion: return "Dailymotion"
        case .weibo: return "微博"
        case .xigua: return "西瓜视频"
        case .wikimedia: return "维基共享资源"
        case .quark: return "夸克网盘"
        case .baidu: return "百度网盘"
        case .alipan: return "阿里云盘"
        case .generic: return "网页"
        }
    }

    // 仅首个域名用于没有域名信息的 Cookie 请求头。
    var cookieDomains: [String] {
        switch self {
        case .douyin: return ["douyin.com", "iesdouyin.com"]
        case .xiaohongshu: return ["xiaohongshu.com", "xhscdn.com"]
        case .youtube: return ["youtube.com", "google.com", "googlevideo.com"]
        case .bilibili: return ["bilibili.com", "bilivideo.com"]
        case .instagram: return ["instagram.com"]
        case .pinterest: return ["pinterest.com"]
        case .vimeo: return ["vimeo.com"]
        case .tiktok: return ["tiktok.com"]
        case .twitter: return ["x.com", "twitter.com"]
        case .twitch: return ["twitch.tv"]
        case .facebook: return ["facebook.com"]
        case .dailymotion: return ["dailymotion.com"]
        case .weibo: return ["weibo.com", "weibo.cn"]
        case .xigua: return ["ixigua.com"]
        case .wikimedia: return ["commons.wikimedia.org"]
        case .quark: return ["pan.quark.cn", "quark.cn", "drive-pc.quark.cn"]
        case .baidu: return ["pan.baidu.com", "baidu.com"]
        case .alipan: return [] // 仅使用内存中的登录会话
        case .generic: return []
        }
    }

    var usesHeaderCookie: Bool { isDrive || self == .douyin || self == .xiaohongshu }

    var loginURL: URL? {
        let raw: String
        switch self {
        case .douyin: raw = "https://www.douyin.com/"
        case .xiaohongshu: raw = "https://www.xiaohongshu.com/"
        case .youtube: raw = "https://www.youtube.com/"
        case .bilibili: raw = "https://passport.bilibili.com/login"
        case .instagram: raw = "https://www.instagram.com/accounts/login/"
        case .pinterest: raw = "https://www.pinterest.com/login/"
        case .vimeo: raw = "https://vimeo.com/log_in"
        case .tiktok: raw = "https://www.tiktok.com/login"
        case .twitter: raw = "https://x.com/i/flow/login"
        case .twitch: raw = "https://www.twitch.tv/login"
        case .facebook: raw = "https://www.facebook.com/login/"
        case .dailymotion: raw = "https://www.dailymotion.com/signin"
        case .weibo: raw = "https://weibo.com/newlogin"
        case .xigua: raw = "https://www.ixigua.com/"
        case .wikimedia: raw = "https://commons.wikimedia.org/w/index.php?title=Special:UserLogin"
        case .quark: raw = "https://pan.quark.cn/"
        case .baidu: raw = "https://pan.baidu.com/"
        case .alipan: raw = "https://www.alipan.com/"
        case .generic: return nil
        }
        return URL(string: raw)
    }

    // 分享短链用于识别站点，不参与 Cookie 导入。
    var linkDomains: [String] {
        switch self {
        case .xiaohongshu: return ["xiaohongshu.com", "xhslink.com", "xhslink.cn", "rednote.com"]
        case .youtube: return ["youtube.com", "youtu.be", "youtube-nocookie.com"]
        case .bilibili: return ["bilibili.com", "b23.tv", "bili2233.cn"]
        case .instagram: return cookieDomains + ["instagr.am"]
        case .pinterest: return cookieDomains + ["pin.it"]
        case .twitter: return cookieDomains + ["t.co"]
        case .facebook: return cookieDomains + ["fb.watch", "fb.com"]
        case .dailymotion: return cookieDomains + ["dai.ly"]
        case .alipan: return ["alipan.com", "aliyundrive.com"]
        case .baidu: return ["pan.baidu.com", "yun.baidu.com"]
        case .quark: return ["pan.quark.cn"]
        default: return cookieDomains
        }
    }
}

enum Quality: String, Identifiable, CaseIterable {
    case highest
    case fullHD
    case hd

    var id: String { rawValue }

    var label: String {
        switch self {
        case .highest: return "最高画质"
        case .fullHD: return "1080p"
        case .hd: return "720p"
        }
    }
}

enum TaskState: Equatable {
    case queued
    case running(Double)
    case done
    case failed(String)
}

struct DownloadTask: Identifiable, Equatable {
    let id: UUID
    let source: String
    let platform: Platform
    var quality: Quality = .highest
    var title: String
    var state: TaskState
    var fileURL: URL?

    init(source: String, platform: Platform) {
        self.id = UUID()
        self.source = source
        self.platform = platform
        self.title = source
        self.state = .queued
        self.fileURL = nil
    }
}

enum EngineKind: String, CaseIterable {
    case ytDlp
    case ffmpeg

    var label: String {
        switch self {
        case .ytDlp: return "yt-dlp"
        case .ffmpeg: return "FFmpeg / FFprobe"
        }
    }
}
