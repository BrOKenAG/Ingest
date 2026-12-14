import Foundation

enum Platform: String, Identifiable, CaseIterable {
    case douyin
    case xiaohongshu
    case youtube
    case bilibili
    case instagram
    case pinterest
    case generic

    var id: String { rawValue }

    var label: String {
        switch self {
        case .douyin: return "抖音"
        case .xiaohongshu: return "小红书"
        case .youtube: return "YouTube"
        case .bilibili: return "B站"
        case .instagram: return "Instagram"
        case .pinterest: return "Pinterest"
        case .generic: return "网页"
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
    case xhs
    case douk

    var label: String {
        switch self {
        case .ytDlp: return "yt-dlp"
        case .ffmpeg: return "FFmpeg / FFprobe"
        case .xhs: return "小红书引擎"
        case .douk: return "抖音引擎"
        }
    }
}
