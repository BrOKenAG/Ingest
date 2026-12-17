import Foundation

/// 解析抖音公开视频与图文作品。数据只来自分享页已经公开的结构化内容，
/// 同时兼容 snake_case（移动分享页 / 详情接口）与 camelCase（新版网页/RSC）字段。
///
/// 视频候选按「可下载性」分层排序，而不是只看页面标注的尺寸：
/// 1. `douyinvod.com` / `zjcdn.com` / `bytecdn.cn` 直链（H.264） —— 可直接下载
/// 2. 同上但为 H.265（部分设备可解码，排在 H.264 之后）
/// 3. 其他允许域名
/// 4. `aweme/v1/play` 中转地址 —— 页面内可用于播放，App 单独请求会 404，只作兜底
///
/// 同一个作品在页面里可能出现在多个数据节点（详情接口、播放器状态、`<video>` 的 currentSrc、
/// 网络资源列表），这里全部合并去重，避免只取到旧的中转地址。
struct DouyinPageParser {
    enum ParseError: Error { case missingID, noMedia }

    struct ParsedNote {
        let noteID: String
        let title: String
        let author: String?
        let authorAvatarURL: URL?
        let authorID: String?
        let media: [MediaItem]
    }

    // MARK: - 分层排序

    private enum VideoTier: Int {
        case playAPI = 0
        case other = 1
        case direct = 2
    }

    /// 层与层之间留出的量级，保证直链永远排在中转地址之前，且同层内严格按分辨率优先、码率次之排序
    private static let tierScale = 1_000_000_000_000_000
    private static let pixelScale = 10_000_000

    /// 图文图片的两个层级：带 CDN 签名（页面已实际加载过）的候选优先，
    /// 结构化 JSON 里的候选作为兜底。层间同样留出量级差。
    private static let signedImageTier = 1_000_000_000

    private struct VideoAccumulator {
        var candidates: [MediaCandidate] = []
        var covers: [MediaCandidate] = []
        var width = 0
        var height = 0
    }

    static func workID(from url: URL) -> String? {
        guard let host = url.host,
              ShareLinkParser.hostMatches(host, domains: ["douyin.com", "iesdouyin.com"]) else { return nil }
        let patterns = [
            #"/(?:video|note|slides|share/video)/([0-9]{15,22})(?:/|\?|$)"#,
            #"(?:^|[?&])(?:modal_id|aweme_id|item_id)=([0-9]{15,22})(?:&|$)"#
        ]
        let source = url.path + (url.query.map { "?" + $0 } ?? "")
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                  let range = Range(match.range(at: 1), in: source) else { continue }
            return String(source[range])
        }
        return nil
    }

    static func workID(fromHTML html: String) -> String? {
        let patterns = [
            #"[\"'](?:aweme_id|awemeId|itemId|groupId)[\"']\s*:\s*[\"']([0-9]{15,22})[\"']"#,
            #"/(?:video|note|slides)/([0-9]{15,22})(?:/|[?\"'])"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { continue }
            return String(html[range])
        }
        return nil
    }

    static func mobileShareURL(workID: String) -> URL? {
        guard workID.range(of: #"^[0-9]{15,22}$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://www.iesdouyin.com/share/video/\(workID)/")
    }

    // MARK: - 解析入口

    func parse(html: String, finalURL: URL, sourceURL: URL) throws -> ParsedNote {
        let objects = structuredObjects(in: html)
        let rootObjects = objects.compactMap { $0 as? [String: Any] }
        let expectedID = Self.workID(from: finalURL) ?? Self.workID(from: sourceURL) ?? Self.workID(fromHTML: html)

        var itemNodes: [[String: Any]] = []
        for object in objects { collectItemNodes(object, into: &itemNodes) }
        let items = selectItems(from: itemNodes, expectedID: expectedID)
        let captureCandidates = captureCandidates(in: rootObjects)
        let captureImages = captureImageCandidates(in: rootObjects)
        let captureRoot = rootObjects.first { $0["videos"] is [Any] || $0["images"] is [Any] }

        guard !items.isEmpty || !captureCandidates.isEmpty || !captureImages.isEmpty else {
            throw ParseError.noMedia
        }

        let representative = items.first ?? captureRoot.flatMap(synthesizedItem) ?? [:]
        let noteID = string(representative, keys: ["aweme_id", "awemeId", "item_id", "itemId", "groupId"])
            ?? expectedID ?? UUID().uuidString
        let title = string(representative, keys: ["desc", "caption", "title"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let authorNode = dictionary(representative, keys: ["author", "authorInfo"])
        let author = authorNode.flatMap { string($0, keys: ["nickname", "name"]) }
        // 抖音网页作者主页使用 sec_uid；普通 uid/抖音号仅作后备。
        let authorID = authorNode.flatMap { string($0, keys: ["sec_uid", "secUid", "uid", "unique_id", "uniqueId"]) }
        let avatar = authorNode.flatMap { node -> URL? in
            for key in ["avatar_thumb", "avatarThumb", "avatar_medium", "avatarMedium"] {
                if let address = node[key] { return urls(from: address).first }
            }
            return nil
        }

        var media = mergedImageItems(structured: firstNonEmptyImages(in: items, noteID: noteID),
                                     captured: captureImages, noteID: noteID)
        if media.isEmpty {
            media = mergedVideoItems(in: items, captureCandidates: captureCandidates, noteID: noteID)
        }
        guard !media.isEmpty else { throw ParseError.noMedia }
        return ParsedNote(noteID: noteID, title: title?.isEmpty == false ? title! : "抖音作品",
                          author: author, authorAvatarURL: avatar, authorID: authorID, media: media)
    }

    // MARK: - 节点选择与合并

    /// 与作品 ID 一致的全部节点都要合并：详情接口、播放器状态、内嵌脚本可能各有一部分字段。
    private func selectItems(from nodes: [[String: Any]], expectedID: String?) -> [[String: Any]] {
        let keys = ["aweme_id", "awemeId", "item_id", "itemId", "groupId"]
        if let expectedID {
            let exact = nodes.filter { string($0, keys: keys) == expectedID }
            if !exact.isEmpty { return exact }
        }
        return nodes.first.map { [$0] } ?? []
    }

    private func synthesizedItem(from capture: [String: Any]) -> [String: Any]? {
        let id = string(capture, keys: ["workID", "itemId"])
        var item: [String: Any] = [:]
        if let id { item["awemeId"] = id }
        if let title = string(capture, keys: ["title"]) { item["desc"] = title }
        return item.isEmpty ? nil : item
    }

    private func firstNonEmptyImages(in items: [[String: Any]], noteID: String) -> [MediaItem] {
        for item in items {
            let media = imageMedia(from: item, noteID: noteID)
            if !media.isEmpty { return media }
        }
        return []
    }

    /// 合并所有数据节点里的视频候选：详情接口的 `bit_rate` 档位、`play_addr` 系列，
    /// 以及浏览器捕获到的 currentSrc / 网络资源地址。
    private func mergedVideoItems(in items: [[String: Any]], captureCandidates: [MediaCandidate],
                                  noteID: String) -> [MediaItem] {
        var accumulator = VideoAccumulator()
        accumulator.candidates.append(contentsOf: captureCandidates)
        for item in items {
            guard let video = dictionary(item, keys: ["video"]) else { continue }
            collectVideo(from: video, into: &accumulator)
        }
        guard let item = videoItem(from: accumulator, noteID: noteID) else { return [] }
        return [item]
    }

    // MARK: - 媒体

    private func imageMedia(from item: [String: Any], noteID: String) -> [MediaItem] {
        var rawImages: [Any] = []
        if let images = item["images"] as? [Any] { rawImages = images }
        if rawImages.isEmpty,
           let post = dictionary(item, keys: ["image_post_info", "imagePostInfo"]),
           let images = post["images"] as? [Any] { rawImages = images }

        var result: [MediaItem] = []
        var seen = Set<String>()
        for (index, value) in rawImages.enumerated() {
            guard let node = value as? [String: Any] else { continue }
            let width = integer(node, keys: ["width", "display_width", "displayWidth"])
            let height = integer(node, keys: ["height", "display_height", "displayHeight"])
            var candidates: [MediaCandidate] = []
            for key in ["download_url_list", "downloadUrlList", "origin_url", "originUrl",
                        "display_image", "displayImage", "url_list", "urlList"] {
                guard let address = node[key] else { continue }
                for url in urls(from: address) where !DouyinWebResolver.isPageChromeAsset(url.absoluteString) {
                    let rank = max(100, width * height)
                    candidates.append(MediaCandidate(url: url, declaredWidth: width,
                                                     declaredHeight: height, qualityRank: rank))
                }
            }
            candidates = unique(candidates)
            guard let first = candidates.first else { continue }
            let key = stableKey(first.url)
            guard seen.insert(key).inserted else { continue }
            var liveCandidates: [MediaCandidate] = []
            if let liveVideo = dictionary(node, keys: ["video", "live_photo_video", "livePhotoVideo"]) {
                var acc = VideoAccumulator()
                collectVideo(from: liveVideo, into: &acc)
                liveCandidates = orderedVideoCandidates(acc.candidates)
            }
            result.append(MediaItem(id: "douyin-image-\(noteID)-\(index)-\(key)", kind: .image,
                                    candidates: candidates, declaredWidth: width, declaredHeight: height,
                                    liveVideoCandidates: liveCandidates))
        }
        return result
    }

    /// 浏览器捕获到的图文作品图（来自 `<img>` 与网络资源）。
    /// 这类地址带 CDN 签名、已在页面里验证可加载，因此比结构化 JSON 里的候选更可靠。
    private func captureImageCandidates(in roots: [[String: Any]]) -> [MediaCandidate] {
        for root in roots {
            guard let images = root["images"] as? [Any] else { continue }
            var result: [MediaCandidate] = []
            for value in images {
                guard let node = value as? [String: Any], let src = node["src"] as? String,
                      DouyinWebResolver.isNoteImageURL(src),
                      let url = URL(string: src), let valid = ShareLinkParser.validatedMediaURL(url) else { continue }
                let width = integer(node, keys: ["width"])
                let height = integer(node, keys: ["height"])
                // 签名直链优先：模板与签名成对，改写模板会破坏签名（实测 403），因此原样保留。
                let rank = Self.signedImageTier + max(0, width * height)
                result.append(MediaCandidate(url: valid, declaredWidth: width, declaredHeight: height,
                                             qualityRank: rank))
            }
            return result
        }
        return []
    }

    /// 合并两类图文来源，按「图片 ID」去重并保留页面顺序。
    /// 同一张图可能同时出现在页面 DOM 与结构化 JSON 里，签名候选排在前面。
    private func mergedImageItems(structured: [MediaItem], captured: [MediaCandidate],
                                  noteID: String) -> [MediaItem] {
        guard !captured.isEmpty else { return structured }

        var order: [String] = []
        var grouped: [String: [MediaCandidate]] = [:]
        var sizes: [String: (width: Int, height: Int)] = [:]
        var liveVideos: [String: [MediaCandidate]] = [:]

        func absorb(_ candidate: MediaCandidate) {
            let key = photoKey(candidate.url)
            if grouped[key] == nil { grouped[key] = []; order.append(key) }
            grouped[key]?.append(candidate)
            let current = sizes[key] ?? (0, 0)
            sizes[key] = (max(current.width, candidate.declaredWidth),
                          max(current.height, candidate.declaredHeight))
        }

        for candidate in captured { absorb(candidate) }
        for item in structured {
            for candidate in item.candidates {
                absorb(candidate)
                if !item.liveVideoCandidates.isEmpty {
                    let key = photoKey(candidate.url)
                    liveVideos[key, default: []].append(contentsOf: item.liveVideoCandidates)
                }
            }
        }

        return order.enumerated().compactMap { index, key in
            guard let candidates = grouped[key], !candidates.isEmpty else { return nil }
            let ordered = candidates.enumerated()
                .sorted { left, right in
                    if left.element.qualityRank != right.element.qualityRank {
                        return left.element.qualityRank > right.element.qualityRank
                    }
                    return left.offset < right.offset
                }
                .map(\.element)
            let size = sizes[key] ?? (0, 0)
            let live = orderedVideoCandidates(liveVideos[key] ?? [])
            return MediaItem(id: "douyin-image-\(noteID)-\(index)-\(hash(key))", kind: .image,
                             candidates: unique(ordered), declaredWidth: size.width, declaredHeight: size.height,
                             liveVideoCandidates: live)
        }
    }

    /// 图片身份：去掉 CDN 模板后缀（`~tplv-...`）、查询参数与存储桶前缀。
    /// 同一张图在不同主机/模板下会得到同一个 key，避免结果里出现重复图。
    private func photoKey(_ url: URL) -> String {
        var text = url.absoluteString
        if let range = text.range(of: "~tplv-") { text = String(text[text.startIndex..<range.lowerBound]) }
        if let query = text.firstIndex(of: "?") { text = String(text[text.startIndex..<query]) }
        if let slash = text.lastIndex(of: "/") { text = String(text[text.index(after: slash)...]) }
        return text
    }

    private func collectVideo(from video: [String: Any], into accumulator: inout VideoAccumulator) {
        let width = integer(video, keys: ["width"])
        let height = integer(video, keys: ["height"])
        accumulator.width = max(accumulator.width, width)
        accumulator.height = max(accumulator.height, height)

        // H.264 / 通用档位优先，HEVC 排在其后。
        for key in ["play_addr_h264", "playAddrH264", "play_addr", "playAddr"] {
            append(address: video[key], width: width, height: height, bitrate: 0,
                   hevc: false, into: &accumulator.candidates)
        }
        for key in ["bit_rate", "bitRateList", "bitrateInfo", "bitrate_info"] {
            guard let rates = video[key] as? [Any] else { continue }
            for rateValue in rates {
                guard let rate = rateValue as? [String: Any] else { continue }
                let rateWidth = integer(rate, keys: ["width"]) > 0 ? integer(rate, keys: ["width"]) : width
                let rateHeight = integer(rate, keys: ["height"]) > 0 ? integer(rate, keys: ["height"]) : height
                let bitrate = integer(rate, keys: ["bit_rate", "bitRate", "bitrate"])
                for key in ["play_addr", "playAddr"] {
                    append(address: rate[key], width: rateWidth, height: rateHeight, bitrate: bitrate,
                           hevc: false, into: &accumulator.candidates)
                }
            }
        }
        for key in ["play_addr_265", "playAddr265", "play_addr_hevc", "playAddrHevc"] {
            append(address: video[key], width: width, height: height, bitrate: 0,
                   hevc: true, into: &accumulator.candidates)
        }
        // 兜底：签名中转与带水印下载地址——只在没有直链时才可能被选中。
        for key in ["playApi", "play_api"] {
            append(address: video[key], width: width, height: height, bitrate: 0,
                   hevc: false, into: &accumulator.candidates)
        }
        for key in ["download_addr", "downloadAddr"] {
            append(address: video[key], width: width, height: height, bitrate: 0,
                   hevc: false, into: &accumulator.candidates)
        }

        for key in ["origin_cover", "originCover", "cover", "coverUrlList", "dynamic_cover",
                    "dynamicCover", "poster"] {
            guard let address = video[key] else { continue }
            accumulator.covers.append(contentsOf: urls(from: address).map {
                MediaCandidate(url: $0, declaredWidth: width, declaredHeight: height,
                               qualityRank: max(1, width * height))
            })
        }
    }

    private func videoItem(from accumulator: VideoAccumulator, noteID: String) -> MediaItem? {
        let candidates = orderedVideoCandidates(accumulator.candidates)
        guard let first = candidates.first else { return nil }
        return MediaItem(id: "douyin-video-\(noteID)-\(stableKey(first.url))", kind: .video,
                         candidates: candidates, declaredWidth: accumulator.width,
                         declaredHeight: accumulator.height,
                         coverCandidates: unique(accumulator.covers))
    }

    /// 按排序分降序，同分保持数据出现顺序。
    /// Swift 的 `sorted` 不保证稳定，若用 URL 当次要键会把「页面原始地址在前、
    /// 兜底主机变体在后」的既定顺序打乱，故用出现下标兜底。
    private func orderedVideoCandidates(_ values: [MediaCandidate]) -> [MediaCandidate] {
        uniqueBest(values).enumerated()
            .sorted { left, right in
                if left.element.qualityRank != right.element.qualityRank {
                    return left.element.qualityRank > right.element.qualityRank
                }
                return left.offset < right.offset
            }
            .map(\.element)
    }

    /// 浏览器捕获结果：`<video>` 的 currentSrc、performance 资源、XHR/fetch 记录到的地址。
    private func captureCandidates(in roots: [[String: Any]]) -> [MediaCandidate] {
        for root in roots {
            guard let videos = root["videos"] as? [Any] else { continue }
            var result: [MediaCandidate] = []
            for value in videos {
                guard let node = value as? [String: Any], let src = node["src"] as? String,
                      // 页面素材（脚本、图标、推广位图）即使落在允许域名上也不是作品媒体。
                      !DouyinWebResolver.isPageChromeAsset(src),
                      let url = URL(string: src), let valid = ShareLinkParser.validatedMediaURL(url) else { continue }
                result.append(videoCandidate(url: withoutWatermark(valid),
                                             width: integer(node, keys: ["width"]),
                                             height: integer(node, keys: ["height"]),
                                             bitrate: integer(node, keys: ["bitrate", "bit_rate"]),
                                             hevc: isHEVC(valid)))
            }
            for value in (root["embedded"] as? [Any]) ?? [] {
                guard let text = value as? String, text.hasPrefix("http"),
                      let url = URL(string: text), let valid = ShareLinkParser.validatedMediaURL(url),
                      isDirectCDNHost(valid) || isPlayAPI(valid) else { continue }
                result.append(videoCandidate(url: withoutWatermark(valid), width: 0, height: 0,
                                             bitrate: 0, hevc: isHEVC(valid)))
            }
            return result
        }
        return []
    }

    private func append(address: Any?, width: Int, height: Int, bitrate: Int, hevc: Bool,
                        into candidates: inout [MediaCandidate]) {
        guard let address else { return }
        for url in urls(from: address).map(withoutWatermark) {
            candidates.append(videoCandidate(url: url, width: width, height: height,
                                             bitrate: bitrate, hevc: hevc))
            // `aweme/v1/play` 中转地址在部分域名（如 m.douyin.com）已被下线，
            // 补上同路径的其他官方主机作为最后兜底。
            for variant in playAPIVariants(of: url) {
                candidates.append(videoCandidate(url: variant, width: width, height: height,
                                                 bitrate: bitrate, hevc: hevc))
            }
        }
    }

    private func videoCandidate(url: URL, width: Int, height: Int, bitrate: Int, hevc: Bool) -> MediaCandidate {
        let pixels = min(max(0, width * height), 99_999_999)
        let bitrateScore = min(max(0, bitrate / 10), Self.pixelScale - 1)
        let rank = tier(for: url).rawValue * Self.tierScale + pixels * Self.pixelScale + bitrateScore
        return MediaCandidate(url: url, declaredWidth: width, declaredHeight: height, qualityRank: rank)
    }

    private func tier(for url: URL) -> VideoTier {
        if isPlayAPI(url) { return .playAPI }
        if isDirectCDNHost(url) { return .direct }
        return .other
    }

    private func isDirectCDNHost(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        return ShareLinkParser.hostMatches(host, domains: ["douyinvod.com", "zjcdn.com", "bytecdn.cn"])
    }

    private func isPlayAPI(_ url: URL) -> Bool {
        url.path.contains("/aweme/v1/play") || url.absoluteString.contains("/aweme/v1/play")
    }

    private func isHEVC(_ url: URL) -> Bool {
        url.absoluteString.range(of: #"(?i)(hvc1|hevc)"#, options: .regularExpression) != nil
    }

    private func playAPIVariants(of url: URL) -> [URL] {
        guard isPlayAPI(url), let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host else { return [] }
        let alternates = ["www.iesdouyin.com", "aweme.snssdk.com", "www.douyin.com"]
        return alternates.compactMap { candidate in
            guard !ShareLinkParser.hostMatches(host, domains: [candidate]) else { return nil }
            var copy = components
            copy.host = candidate
            guard let rebuilt = copy.url else { return nil }
            return ShareLinkParser.validatedMediaURL(rebuilt)
        }
    }

    private func withoutWatermark(_ url: URL) -> URL {
        let replaced = url.absoluteString
            .replacingOccurrences(of: "/playwm/", with: "/play/")
            .replacingOccurrences(of: "/playwm?", with: "/play?")
        return URL(string: replaced).flatMap(ShareLinkParser.validatedMediaURL) ?? url
    }

    // MARK: - 结构化数据

    private func structuredObjects(in text: String) -> [Any] {
        var objects: [Any] = []
        if let direct = jsonObject(text) { objects.append(direct) }

        for marker in ["window._ROUTER_DATA", "window.__INITIAL_STATE__", "window.__NEXT_DATA__", "s.handle("] {
            var cursor = text.startIndex
            while let range = text.range(of: marker, range: cursor..<text.endIndex) {
                var start = range.upperBound
                while start < text.endIndex, !"{[".contains(text[start]) { start = text.index(after: start) }
                if start < text.endIndex, let end = balancedEnd(in: text, from: start),
                   let object = jsonObject(String(text[start..<end])) { objects.append(object); cursor = end }
                else { cursor = range.upperBound }
            }
        }

        // RENDER_DATA 通常是百分号编码 JSON。
        if let regex = try? NSRegularExpression(pattern: #"<script[^>]+id=[\"']RENDER_DATA[\"'][^>]*>(.*?)</script>"#,
                                                options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let value = String(text[range]).removingPercentEncoding ?? String(text[range])
                if let object = jsonObject(value) { objects.append(object) }
            }
        }
        return objects
    }

    private func jsonObject(_ text: String) -> Any? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "{" || first == "[" else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))
    }

    private func collectItemNodes(_ value: Any, into nodes: inout [[String: Any]]) {
        if let dictionary = value as? [String: Any] {
            let hasID = string(dictionary, keys: ["aweme_id", "awemeId", "item_id", "itemId", "groupId"]) != nil
            let hasMedia = dictionary["video"] is [String: Any] || dictionary["images"] is [Any]
                || dictionary["image_post_info"] is [String: Any] || dictionary["imagePostInfo"] is [String: Any]
            if hasID && hasMedia { nodes.append(dictionary) }
            for child in dictionary.values { collectItemNodes(child, into: &nodes) }
        } else if let array = value as? [Any] {
            for child in array { collectItemNodes(child, into: &nodes) }
        } else if let string = value as? String, string.count > 20 {
            let decoded = string.removingPercentEncoding ?? string
            if let object = jsonObject(decoded) { collectItemNodes(object, into: &nodes) }
        }
    }

    private func urls(from value: Any) -> [URL] {
        var raw: [String] = []
        if let string = value as? String { raw.append(string) }
        else if let array = value as? [Any] {
            for item in array { raw.append(contentsOf: urlsAsStrings(from: item)) }
        } else if let dictionary = value as? [String: Any] {
            for key in ["url_list", "urlList", "src", "url", "uri"] where dictionary[key] != nil {
                raw.append(contentsOf: urlsAsStrings(from: dictionary[key]!))
            }
        }
        var seen = Set<String>()
        return raw.compactMap { rawValue -> URL? in
            let decoded = rawValue.replacingOccurrences(of: "\\u002F", with: "/")
                .replacingOccurrences(of: "\\/", with: "/")
                .replacingOccurrences(of: "&amp;", with: "&")
            let absolute = decoded.hasPrefix("//") ? "https:" + decoded : decoded
            guard let url = URL(string: absolute), let valid = ShareLinkParser.validatedMediaURL(url),
                  seen.insert(valid.absoluteString).inserted else { return nil }
            return valid
        }
    }

    private func urlsAsStrings(from value: Any) -> [String] {
        if let string = value as? String { return [string] }
        if let array = value as? [Any] { return array.flatMap(urlsAsStrings) }
        if let dictionary = value as? [String: Any] {
            return ["url_list", "urlList", "src", "url"].compactMap { dictionary[$0] }.flatMap(urlsAsStrings)
        }
        return []
    }

    private func dictionary(_ value: [String: Any], keys: [String]) -> [String: Any]? {
        for key in keys { if let result = value[key] as? [String: Any] { return result } }
        return nil
    }

    private func string(_ value: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let result = value[key] as? String, !result.isEmpty { return result }
            if let number = value[key] as? NSNumber { return number.stringValue }
        }
        return nil
    }

    private func integer(_ value: [String: Any], keys: [String]) -> Int {
        for key in keys {
            if let result = value[key] as? Int { return result }
            if let number = value[key] as? NSNumber { return number.intValue }
            if let text = value[key] as? String, let result = Int(text) { return result }
        }
        return 0
    }

    private func unique(_ values: [MediaCandidate]) -> [MediaCandidate] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.url.absoluteString).inserted }
    }

    /// 同一 URL 只保留排序分最高的一份
    private func uniqueBest(_ values: [MediaCandidate]) -> [MediaCandidate] {
        var best: [String: MediaCandidate] = [:]
        var order: [String] = []
        for value in values {
            let key = value.url.absoluteString
            if let existing = best[key] {
                if value.qualityRank > existing.qualityRank { best[key] = value }
            } else {
                best[key] = value
                order.append(key)
            }
        }
        return order.compactMap { best[$0] }
    }

    private func stableKey(_ url: URL) -> String {
        hash((url.host ?? "") + url.path)
    }

    private func hash(_ value: String) -> String {
        String(value.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 16)
    }

    private func balancedEnd(in text: String, from start: String.Index) -> String.Index? {
        guard start < text.endIndex, text[start] == "{" || text[start] == "[" else { return nil }
        let opener = text[start], closer: Character = opener == "{" ? "}" : "]"
        var depth = 0, quoted = false, escaped = false, index = start
        while index < text.endIndex {
            let char = text[index]
            if quoted {
                if escaped { escaped = false }
                else if char == "\\" { escaped = true }
                else if char == "\"" { quoted = false }
            } else if char == "\"" { quoted = true }
            else if char == opener { depth += 1 }
            else if char == closer {
                depth -= 1
                if depth == 0 { return text.index(after: index) }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
