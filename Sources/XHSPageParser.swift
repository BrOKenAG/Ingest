import Foundation

/// 小红书静态页面解析：从 HTML 初始状态中提取目标笔记与原片/原图媒体候选。
/// 不执行网页 JavaScript，仅做字符串扫描与 JSON 解析。
struct XHSPageParser {

    enum ParseError: Error, Equatable {
        case stateNotFound
        case invalidJSON
        case noteNotFound
        case noteIDMismatch
        case noMedia
    }

    struct ParsedNote {
        let noteID: String
        let title: String
        let author: String?
        var authorAvatarURL: URL?
        var authorID: String?
        let media: [MediaItem]
    }

    // MARK: - 初始状态赋值提取

    /// 在 HTML 中定位 `window.__SETUP_SERVER_STATE__ = {...}` / `__INITIAL_STATE__ = {...}`，
    /// 用括号扫描器提取 JSON 边界（正确处理字符串、转义、嵌套、分号与 `</script>`）。
    static func extractStateAssignments(from html: String) -> [String] {
        let pattern = #"<script\b[^>]*>(.*?)</script\s*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(html.startIndex..., in: html)
        return regex.matches(in: html, range: range).flatMap { match in
            guard let contentRange = Range(match.range(at: 1), in: html) else { return [String]() }
            return assignments(inScript: String(html[contentRange]))
        }
    }

    private static func assignments(inScript script: String) -> [String] {
        let markers = [
            "window.__SETUP_SERVER_STATE__", "window.__INITIAL_STATE__",
            "__SETUP_SERVER_STATE__", "__INITIAL_STATE__"
        ]
        var results: [String] = []
        var idx = script.startIndex
        while idx < script.endIndex {
            let ch = script[idx]
            if ch == "\"" || ch == "'" || ch == "`" {
                let quote = ch
                idx = script.index(after: idx)
                while idx < script.endIndex {
                    let current = script[idx]
                    idx = script.index(after: idx)
                    if current == "\\", idx < script.endIndex {
                        idx = script.index(after: idx)
                    } else if current == quote { break }
                }
                continue
            }
            if script[idx...].hasPrefix("//") {
                idx = script[idx...].firstIndex(of: "\n") ?? script.endIndex
                continue
            }
            if script[idx...].hasPrefix("/*") {
                idx = script.range(of: "*/", range: idx..<script.endIndex)?.upperBound ?? script.endIndex
                continue
            }
            let previous = idx == script.startIndex ? nil : script[script.index(before: idx)]
            let startsIdentifier = previous.map { !$0.isLetter && !$0.isNumber && !"_$.".contains($0) } ?? true
            if startsIdentifier, let marker = markers.first(where: { script[idx...].hasPrefix($0) }) {
                var valueStart = script.index(idx, offsetBy: marker.count)
                while valueStart < script.endIndex, script[valueStart].isWhitespace {
                    valueStart = script.index(after: valueStart)
                }
                guard valueStart < script.endIndex, script[valueStart] == "=" else {
                    idx = script.index(after: idx)
                    continue
                }
                valueStart = script.index(after: valueStart)
                while valueStart < script.endIndex, script[valueStart].isWhitespace {
                    valueStart = script.index(after: valueStart)
                }
                if valueStart < script.endIndex, script[valueStart] == "{",
                   let json = scanJSONObject(in: script, from: valueStart) {
                    results.append(json.text)
                    idx = json.endIndex
                    continue
                }
            }
            idx = script.index(after: idx)
        }
        return results
    }

    /// 从 "{" 开始扫描到匹配的 "}"，跳过字符串与转义。
    static func scanJSONObject(in text: String, from start: String.Index) -> (text: String, endIndex: String.Index)? {
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                switch ch {
                case "\"":
                    inString = true
                case "{":
                    depth += 1
                case "}":
                    depth -= 1
                    if depth == 0 {
                        let end = text.index(after: idx)
                        return (String(text[start..<end]), end)
                    }
                case "<":
                    if text[idx...].hasPrefix("</script") { return nil }
                default:
                    break
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    /// 将字符串外的 JavaScript `undefined` 替换为 JSON `null`；不改动字符串内容。
    static func replaceUndefinedOutsideStrings(_ json: String) -> String {
        var result = ""
        result.reserveCapacity(json.count)
        var inString = false
        var escaped = false
        var idx = json.startIndex
        let token = "undefined"
        while idx < json.endIndex {
            let ch = json[idx]
            if inString {
                result.append(ch)
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                idx = json.index(after: idx)
            } else if ch == "\"" {
                inString = true
                result.append(ch)
                idx = json.index(after: idx)
            } else if json[idx...].hasPrefix(token) {
                let after = json.index(idx, offsetBy: token.count, limitedBy: json.endIndex) ?? json.endIndex
                let prevOK = result.last.map { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "$" } ?? true
                let nextOK = after == json.endIndex || {
                    let c = json[after]
                    return !c.isLetter && !c.isNumber && c != "_" && c != "$"
                }()
                if prevOK && nextOK {
                    result.append("null")
                    idx = after
                } else {
                    result.append(ch)
                    idx = json.index(after: idx)
                }
            } else {
                result.append(ch)
                idx = json.index(after: idx)
            }
        }
        return result
    }

    // MARK: - 笔记定位

    /// 从 URL 路径提取笔记 ID：`/(item|explore)/{24位hex}`
    static func noteID(from url: URL) -> String? {
        let pattern = #"/(?:item|explore)/([a-f0-9]{24})(?:/|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let path = url.path
        let range = NSRange(path.startIndex..., in: path)
        guard let m = regex.firstMatch(in: path, range: range), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: path) else { return nil }
        return String(path[r]).lowercased()
    }

    /// 在已解析的状态对象中定位目标笔记。
    /// 优先移动端 `LAUNCHER_SSR_STORE_PAGE_DATA.noteData`，兼容桌面端 `note.noteDetailMap[id].note`。
    static func findNote(in state: [String: Any], targetID: String?) -> [String: Any]? {
        guard let targetID else { return nil }
        if let pageData = state["LAUNCHER_SSR_STORE_PAGE_DATA"] as? [String: Any],
           let noteData = pageData["noteData"] as? [String: Any],
           isNoteObject(noteData) {
            if noteMatches(noteData, id: targetID) { return noteData }
        }
        if let noteRoot = state["note"] as? [String: Any],
           let detailMap = noteRoot["noteDetailMap"] as? [String: Any] {
            for key in detailMap.keys.sorted() {
                guard let entry = detailMap[key] as? [String: Any],
                      let note = entry["note"] as? [String: Any],
                      isNoteObject(note) else { continue }
                if key.lowercased() == targetID, noteMatches(note, id: targetID) { return note }
            }
            return nil
        }
        return nil
    }

    private static func isNoteObject(_ obj: [String: Any]) -> Bool {
        let hasImages = obj["imageList"] is [Any]
        let hasVideo = obj["video"] is [String: Any]
        let hasID = obj["noteId"] is String || obj["id"] is String
        return hasID && (hasImages || hasVideo)
    }

    private static func noteMatches(_ note: [String: Any], id: String) -> Bool {
        let ids = [note["noteId"] as? String, note["id"] as? String].compactMap { $0?.lowercased() }
        return !ids.isEmpty && ids.allSatisfy { $0 == id.lowercased() }
    }

    // MARK: - 媒体候选构建

    /// 原图候选地址
    static func highQualityImageURL(fileId: String) -> URL? {
        guard let fileId = validatedResourceKey(fileId),
              let url = URL(string: "https://ci.xiaohongshu.com/\(fileId)?imageView2/2/w/0/format/jpg") else {
            return nil
        }
        return ShareLinkParser.validatedMediaURL(url)
    }

    private static func validatedResourceKey(_ value: String) -> String? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./")
        guard !value.isEmpty, value.utf8.count <= 2048,
              value.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              value.split(separator: "/", omittingEmptySubsequences: false)
                  .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return value
    }

    /// 从 urlDefault / url 中推断 fileId：`/\d+/[a-f0-9]+/{fileId}!参数`
    static func fileID(fromImageURL urlString: String) -> String? {
        guard let raw = URL(string: urlString), let url = ShareLinkParser.validatedMediaURL(raw) else { return nil }
        let pattern = #"/\d+/[a-f0-9]+/(.+?)!"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let path = url.path
        let range = NSRange(path.startIndex..., in: path)
        guard let m = regex.firstMatch(in: path, range: range), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: path) else { return nil }
        return validatedResourceKey(String(path[r]))
    }

    // MARK: - 主入口

    func parse(html: String, finalURL: URL, sourceURL: URL) throws -> (note: ParsedNote, noteID: String) {
        let finalID = XHSPageParser.noteID(from: finalURL)
        let sourceID = XHSPageParser.noteID(from: sourceURL)
        if let finalID, let sourceID, finalID != sourceID { throw ParseError.noteIDMismatch }
        guard let targetID = finalID ?? sourceID else { throw ParseError.noteNotFound }
        let assignments = XHSPageParser.extractStateAssignments(from: html)
        guard !assignments.isEmpty else { throw ParseError.stateNotFound }

        var noteObject: [String: Any]?
        var sawValidJSON = false
        for raw in assignments {
            let cleaned = XHSPageParser.replaceUndefinedOutsideStrings(raw)
            guard let data = cleaned.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let dict = obj as? [String: Any] else { continue }
            sawValidJSON = true
            if let found = XHSPageParser.findNote(in: dict, targetID: targetID) {
                noteObject = found
                break
            }
        }
        guard sawValidJSON else { throw ParseError.invalidJSON }
        guard let note = noteObject else { throw ParseError.noteIDMismatch }

        let title = (note["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "未命名笔记"
        let user = note["user"] as? [String: Any]
        let author = user?["nickName"] as? String

        let media = try buildMedia(from: note)
        guard !media.isEmpty else { throw ParseError.noMedia }
        return (ParsedNote(noteID: targetID, title: title, author: author,
                           authorAvatarURL: Self.avatarURL(from: user),
                           authorID: Self.authorID(from: user),
                           media: media), targetID)
    }

    static func avatarURL(from user: [String: Any]?) -> URL? {
        guard let user else { return nil }
        for key in ["avatar", "image", "avatarUrl", "avatar_url"] {
            guard let raw = user[key] as? String, !raw.isEmpty,
                  let url = URL(string: raw),
                  let valid = ShareLinkParser.validatedMediaURL(url) else { continue }
            return valid
        }
        return nil
    }

    static func authorID(from user: [String: Any]?) -> String? {
        guard let user else { return nil }
        for key in ["userId", "redId"] {
            guard let value = (user[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, value.utf8.count <= 64 else { continue }
            return value
        }
        return nil
    }

    private func buildMedia(from note: [String: Any]) throws -> [MediaItem] {
        var items: [MediaItem] = []
        var seenIDs: Set<String> = []

        let noteType = note["type"] as? String
        if noteType == "video" {
            guard let video = note["video"] as? [String: Any] else { throw ParseError.noMedia }
            var candidates: [MediaCandidate] = []

            // 候选 1：consumer.originVideoKey（小红书无水印原片直链）
            if let rawKey = (video["consumer"] as? [String: Any])?["originVideoKey"] as? String,
               let key = Self.validatedResourceKey(rawKey), !key.lowercased().hasSuffix(".m3u8") {
                let hosts = [
                    "sns-video-bd.xhscdn.com",
                    "sns-video-hw.xhscdn.com",
                    "sns-video-al.xhscdn.com"
                ]
                for (offset, host) in hosts.enumerated() {
                    if let url = URL(string: "https://\(host)/\(key)"),
                       let valid = ShareLinkParser.validatedMediaURL(url) {
                        candidates.append(MediaCandidate(url: valid, qualityRank: 1_000_000_000 - offset))
                    }
                }
            }

            // 候选 2：media.stream 变体，按分辨率优先、码率/体积次之降序排列
            if let stream = (video["media"] as? [String: Any])?["stream"] as? [String: Any] {
                candidates.append(contentsOf: Self.streamVideoCandidates(from: stream))
            }

            candidates.sort { $0.qualityRank > $1.qualityRank }
            var seenURLs: Set<URL> = []
            candidates = candidates.filter { seenURLs.insert($0.url).inserted }
            guard !candidates.isEmpty else { throw ParseError.noMedia }

            var coverCandidates: [MediaCandidate] = []
            if let imageList = note["imageList"] as? [Any],
               let firstImage = imageList.first as? [String: Any] {
                coverCandidates = Self.coverCandidates(from: firstImage)
            }

            if let first = candidates.first {
                let stableID = "video-" + ((note["noteId"] as? String) ?? (note["id"] as? String)
                    ?? stableHash(first.url.absoluteString)).lowercased()
                if seenIDs.insert(stableID).inserted {
                    items.append(MediaItem(id: stableID, kind: .video, candidates: candidates,
                                           declaredWidth: first.declaredWidth, declaredHeight: first.declaredHeight,
                                           coverCandidates: coverCandidates))
                }
            }
            if items.isEmpty { throw ParseError.noMedia }
            return items
        }

        // 图文笔记
        guard let imageList = note["imageList"] as? [Any] else { throw ParseError.noMedia }
        for case let image as [String: Any] in imageList {
            if let item = buildImageItem(from: image, seenIDs: &seenIDs) {
                items.append(item)
            }
        }
        return items
    }

    static func coverCandidates(from image: [String: Any]) -> [MediaCandidate] {
        let normal = normalImageURL(from: image)
        var fileID = (image["fileId"] as? String).flatMap(Self.validatedResourceKey)
        if fileID == nil, let normal {
            fileID = XHSPageParser.fileID(fromImageURL: normal)
        }
        let declaredW = Self.declaredDimension(image["width"])
        let declaredH = Self.declaredDimension(image["height"])
        var result: [MediaCandidate] = []
        if let fileID, let hq = XHSPageParser.highQualityImageURL(fileId: fileID) {
            result.append(MediaCandidate(url: hq, declaredWidth: declaredW,
                                         declaredHeight: declaredH, qualityRank: 100))
        }
        if let normal, let url = URL(string: normal),
           let valid = ShareLinkParser.validatedMediaURL(url),
           !result.contains(where: { $0.url == valid }) {
            result.append(MediaCandidate(url: valid, declaredWidth: declaredW,
                                         declaredHeight: declaredH, qualityRank: 10))
        }
        return result
    }

    private func buildImageItem(from image: [String: Any], seenIDs: inout Set<String>) -> MediaItem? {
        let normal = Self.normalImageURL(from: image)
        var fileID = (image["fileId"] as? String).flatMap(Self.validatedResourceKey)
        if fileID == nil, let normal {
            fileID = XHSPageParser.fileID(fromImageURL: normal)
        }

        let declaredW = Self.declaredDimension(image["width"])
        let declaredH = Self.declaredDimension(image["height"])
        var candidates: [MediaCandidate] = []
        if let fileID, let hq = XHSPageParser.highQualityImageURL(fileId: fileID) {
            candidates.append(MediaCandidate(url: hq, declaredWidth: declaredW, declaredHeight: declaredH, qualityRank: 100))
        }
        if let normal, let url = URL(string: normal), let valid = ShareLinkParser.validatedMediaURL(url),
           !candidates.contains(where: { $0.url == valid }) {
            candidates.append(MediaCandidate(url: valid, declaredWidth: declaredW, declaredHeight: declaredH, qualityRank: 10))
        }
        guard !candidates.isEmpty else { return nil }

        let stableID = fileID.map { "img-" + $0 } ?? ("img-" + stableHash(candidates[0].url.absoluteString))
        guard seenIDs.insert(stableID).inserted else { return nil }

        // 实况图（Live Photo）：提取 image.stream 或 image.media.stream 里的配对视频候选
        var liveCandidates: [MediaCandidate] = []
        if let stream = (image["stream"] as? [String: Any])
            ?? ((image["media"] as? [String: Any])?["stream"] as? [String: Any]) {
            liveCandidates = Self.streamVideoCandidates(from: stream)
        }

        return MediaItem(id: stableID, kind: .image, candidates: candidates,
                         declaredWidth: declaredW, declaredHeight: declaredH,
                         liveVideoCandidates: liveCandidates)
    }

    private static func streamVideoCandidates(from stream: [String: Any]) -> [MediaCandidate] {
        struct Variant {
            let url: URL
            let width: Int
            let height: Int
            let bitrate: Int
            let isBackup: Bool
        }
        var variants: [Variant] = []
        for key in stream.keys.sorted() {
            guard let list = stream[key] as? [Any] else { continue }
            for case let variant as [String: Any] in list {
                let w = declaredDimension(variant["width"])
                let h = declaredDimension(variant["height"])
                let bitrate = declaredInt(variant["videoBitrate"])
                    ?? declaredInt(variant["avgBitrate"])
                    ?? declaredInt(variant["size"])
                    ?? 0
                if let master = variant["masterUrl"] as? String,
                   let url = URL(string: master),
                   let valid = ShareLinkParser.validatedMediaURL(url),
                   !valid.path.lowercased().hasSuffix(".m3u8") {
                    variants.append(Variant(url: valid, width: w, height: h, bitrate: bitrate, isBackup: false))
                }
                if let backups = variant["backupUrls"] as? [String] {
                    for raw in backups {
                        guard let url = URL(string: raw),
                              let valid = ShareLinkParser.validatedMediaURL(url),
                              !valid.path.lowercased().hasSuffix(".m3u8") else { continue }
                        variants.append(Variant(url: valid, width: w, height: h, bitrate: bitrate, isBackup: true))
                    }
                }
            }
        }
        variants.sort {
            let lhsPixels = Int64($0.width) * Int64($0.height)
            let rhsPixels = Int64($1.width) * Int64($1.height)
            if lhsPixels != rhsPixels { return lhsPixels > rhsPixels }
            if $0.bitrate != $1.bitrate { return $0.bitrate > $1.bitrate }
            if $0.isBackup != $1.isBackup { return !$0.isBackup }
            return $0.url.absoluteString < $1.url.absoluteString
        }
        var seen: Set<URL> = []
        var result: [MediaCandidate] = []
        for (rank, v) in variants.enumerated() where seen.insert(v.url).inserted {
            result.append(MediaCandidate(url: v.url, declaredWidth: v.width, declaredHeight: v.height,
                                         qualityRank: 500_000_000 - rank))
        }
        return result
    }

    private static func normalImageURL(from image: [String: Any]) -> String? {
        if let direct = (image["urlDefault"] as? String) ?? (image["url"] as? String), !direct.isEmpty {
            return direct
        }
        if let infoList = image["infoList"] as? [[String: Any]] {
            if let dft = infoList.first(where: { ($0["imageScene"] as? String) == "WB_DFT" }),
               let url = dft["url"] as? String, !url.isEmpty {
                return url
            }
            if let first = infoList.compactMap({ $0["url"] as? String }).first(where: { !$0.isEmpty }) {
                return first
            }
        }
        return nil
    }

    private static func declaredDimension(_ value: Any?) -> Int {
        guard let value = declaredInt(value), (1...100_000).contains(value) else { return 0 }
        return value
    }

    private static func declaredInt(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let num = value as? NSNumber { return num.intValue }
        if let str = value as? String, let int = Int(str) { return int }
        return nil
    }

    func stableHash(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
