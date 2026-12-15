import Foundation
import WebKit
import AppKit

/// 抖音页面级解析：用非持久化 WKWebView 执行公开作品页，再从页面自身的
/// 网络活动里取出真正可下载的 `douyinvod.com` 直链。
///
/// 为什么必须走浏览器：
/// - 作品详情接口 `aweme/v1/web/aweme/detail/` 带 `a_bogus` / `x-secsdk-web-signature` 签名，
///   缺少签名一律被 `ArgusSecurityPlugin` 403 拦截，原生 HTTP 无法复现。
/// - 但接口响应的 `video.play_addr.url_list[0]` **本身就是** `douyinvod.com` 直链，
///   所以只要在页面里把这次响应截下来，就能拿到可直接下载的地址。
/// - 页面里 `<video>` 的 `currentSrc` 同样是该直链；`aweme/v1/play` 只是页面内中转，
///   App 单独请求会 404，因此只作兜底。
///
/// 两条策略：先桌面页（能拿到直链），再移动分享页（拿不到直链时兜底）。
@MainActor
final class DouyinWebResolver: NSObject, WKNavigationDelegate {
    enum ResolveError: Error, Equatable { case busy, failed, timeout, cancelled }

    struct Capture {
        let payload: String
        let finalURL: URL
    }

    private struct Strategy {
        let url: URL
        let userAgent: String
        /// WKWebView 在 iPhone 上默认 `navigator.platform == "iPhone"`、`maxTouchPoints == 5`，
        /// 与桌面 UA 自相矛盾，抖音据此降级页面。桌面策略需要补齐一致字段。
        let desktopFingerprint: Bool
        let pollSeconds: Double
        /// 图文作品：以「作品图取全」为完成条件，而不是等视频直链。
        let isNote: Bool
    }

    nonisolated static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    nonisolated static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1"

    /// 可直接下载的 CDN（页面内部的实际视频流）
    nonisolated static let directCDNHosts = ["douyinvod.com", "zjcdn.com", "bytecdn.cn"]

    /// 图文作品的图片模板标记。抖音图文页把作品图放在 `...~tplv-dy-aweme-images:...`
    /// 模板下，并附带 `biz_tag=aweme_images`；页面自身素材（图标、推广位、头像）不带这两个标记。
    /// 这是区分「作品图」与「页面素材」的唯一可靠信号。
    nonisolated static let noteImageMarkers = ["dy-aweme-images", "aweme_images"]

    /// 页面自身的 UI / 推广素材：即使落在图片 CDN 上也不是作品内容。
    /// 之前只按域名收集，导致 `.js`、`emblem-new.png`、推广位图片被当成作品图抓下来。
    nonisolated static let uiAssetPatterns = [
        "aweme-avatar", "/100x100/", "emblem", "favicon", "logo",
        "/obj/douyin-pc-web/", "tos-cn-i-9r5gewecjs", "tos-cn-i-tsj2vxp0zn",
        "-x2-q75-r:", "jxWeakBtn", "twemoji", "bdms_"
    ]

    /// 页面素材与非媒体资源后缀
    nonisolated static let nonMediaSuffixes = [".js", ".css", ".json", ".html", ".woff", ".woff2", ".ttf", ".svg"]

    /// 该地址是否是图文作品的作品图（而非页面素材）。
    nonisolated static func isNoteImageURL(_ raw: String) -> Bool {
        guard noteImageMarkers.contains(where: { raw.contains($0) }) else { return false }
        let lowered = raw.lowercased()
        return !uiAssetPatterns.contains { lowered.contains($0) }
    }

    /// 该地址是否是应被排除的页面素材（UI 图标、推广位、脚本样式等）。
    nonisolated static func isPageChromeAsset(_ raw: String) -> Bool {
        let lowered = raw.lowercased()
        if nonMediaSuffixes.contains(where: { lowered.contains($0) }) { return true }
        return uiAssetPatterns.contains { lowered.contains($0) }
    }

    /// 页面自身运行所需的静态资源域名。
    /// 抖音的 JS/CSS/字体不在 douyin.com 上，若在导航策略里拦掉，
    /// 页面脚本不会执行，详情接口也就不会被触发——表现为「页面一直加载不完」。
    static let webAssetHosts = [
        "douyinstatic.com", "douyinpic.com", "byteimg.com", "bytedance.com",
        "ibytedtos.com", "snssdk.com", "bytecdn.cn", "zjcdn.com", "douyinvod.com"
    ]

    private var webView: WKWebView?
    private var hostWindow: NSWindow?
    private var continuation: CheckedContinuation<Capture, Error>?
    private var pollTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var expectedWorkID = ""
    private var latestPayload: String?
    private var didRequestDetailRefetch = false
    /// 当前策略的轮询窗口（秒）；由 `capture(strategy:workID:)` 设置
    private var activePollSeconds: Double = 20
    /// 当前策略是否为图文作品
    private var activeIsNote = false
    private var fallbackURL = URL(string: "https://www.douyin.com/")!

    // MARK: - 入口

    /// 依次尝试桌面页与移动分享页，返回「含可下载媒体」优先的捕获结果。
    func resolve(workID: String, sourceURL: URL, isNote: Bool, cookie: String = "") async throws -> Capture {
        var best: Capture?
        var lastError: Error?

        for strategy in strategies(workID: workID, isNote: isNote) {
            do {
                let capture = try await capture(strategy: strategy, workID: workID, cookie: cookie)
                if !isUsable(capture.payload, isNote: isNote) {
                    if best == nil { best = capture }
                    continue
                }
                return capture
            } catch {
                lastError = error
                // 取消要立刻向上抛，不能继续下一个策略
                if let resolveError = error as? ResolveError, resolveError == .cancelled || resolveError == .busy {
                    throw error
                }
            }
        }

        if let best { return best }
        throw lastError ?? ResolveError.failed
    }

    /// 捕获结果是否已可直接交付：
    /// - 视频作品必须有 `douyinvod.com` 这类直链，否则保存会失败；
    /// - 图文作品只需要拿到作品图（`dy-aweme-images`），图片本身可直接下载。
    private func isUsable(_ payload: String, isNote: Bool) -> Bool {
        if containsDirectCDN(payload) { return true }
        return isNote && containsNoteImages(payload)
    }

    private func strategies(workID: String, isNote: Bool) -> [Strategy] {
        var list: [Strategy] = []
        let desktopPath = isNote ? "note" : "video"
        if let desktop = URL(string: "https://www.douyin.com/\(desktopPath)/\(workID)") {
            list.append(Strategy(url: desktop, userAgent: Self.desktopUserAgent,
                                 desktopFingerprint: true, pollSeconds: isNote ? 18 : 25,
                                 isNote: isNote))
        }
        // 图文不再走移动分享页：该页在当前环境退化成「打开抖音」落地页，
        // 既拿不到作品图，又额外引入一次广告落地页加载。
        if !isNote, let mobile = DouyinPageParser.mobileShareURL(workID: workID) {
            list.append(Strategy(url: mobile, userAgent: Self.mobileUserAgent,
                                 desktopFingerprint: false, pollSeconds: 15, isNote: false))
        }
        return list
    }

    // MARK: - 单次捕获

    private func capture(strategy: Strategy, workID: String, cookie: String) async throws -> Capture {
        guard continuation == nil else { throw ResolveError.busy }
        let request = try validatedRequest(strategy.url)

        expectedWorkID = workID
        didRequestDetailRefetch = false
        latestPayload = nil
        activePollSeconds = strategy.pollSeconds
        activeIsNote = strategy.isNote
        fallbackURL = strategy.url

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // 保持与真实浏览器一致的默认行为：抖音的风控会探测弹窗能力，
        // 关掉它会显著提高触发人机验证的概率。
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.bootstrapScript(desktopFingerprint: strategy.desktopFingerprint,
                                                      workID: workID),
                         injectionTime: .atDocumentStart, forMainFrameOnly: true))

        if !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let store = configuration.websiteDataStore.httpCookieStore
            for pair in cookie.split(separator: ";") {
                let item = pair.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let eq = item.firstIndex(of: "=") else { continue }
                let name = String(item[..<eq]).trimmingCharacters(in: .whitespaces)
                let value = String(item[item.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty,
                      let httpCookie = HTTPCookie(properties: [
                        .domain: ".douyin.com",
                        .path: "/",
                        .name: name,
                        .value: value,
                        .secure: "TRUE",
                      ]) else { continue }
                await store.setCookie(httpCookie)
            }
        }

        let frame = NSRect(x: 0, y: 0, width: strategy.desktopFingerprint ? 1440 : 390,
                           height: strategy.desktopFingerprint ? 900 : 844)
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.customUserAgent = strategy.userAgent
        webView.navigationDelegate = self
        let host = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.alphaValue = 0.0
        host.ignoresMouseEvents = true
        host.contentView = webView
        host.orderBack(nil)
        self.hostWindow = host
        self.webView = webView

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                webView.load(request)
                timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(strategy.pollSeconds + 25))
                    guard !Task.isCancelled else { return }
                    guard let self, let payload = self.latestPayload else {
                        self?.finish(.failure(ResolveError.timeout))
                        return
                    }
                    self.finish(.success(Capture(payload: payload, finalURL: webView.url ?? strategy.url)))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(ResolveError.cancelled)) }
        }
    }

    private func validatedRequest(_ url: URL) throws -> URLRequest {
        guard let validated = ShareLinkParser.validatedShareURL(url) else { throw ResolveError.failed }
        var request = URLRequest(url: validated)
        request.timeoutInterval = 30
        request.setValue("https://www.douyin.com/", forHTTPHeaderField: "Referer")
        return request
    }

    // MARK: - 导航回调

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard pollTask == nil else { return }
        let deadline = Date().addingTimeInterval(activePollSeconds)
        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled, Date() < deadline {
                if let payload = try? await snapshot(webView: webView) {
                    // 图文页的图片是逐步渲染的，保留「图片最全」的那一帧，不能见一张就收工。
                    if Self.isBetterPayload(payload, than: latestPayload) {
                        latestPayload = payload
                    }
                    if let best = latestPayload,
                       containsDirectCDN(best) || containsCompleteNoteImages(best) {
                        finish(.success(Capture(payload: best, finalURL: webView.url ?? fallbackURL)))
                        return
                    }
                    // 详情响应可能是 arraybuffer，responseText 拿不到；
                    // 用页面自己发过的签名地址重放一次，就能取回完整 JSON。
                    if !didRequestDetailRefetch, let api = firstDetailAPI(in: payload) {
                        didRequestDetailRefetch = true
                        refetchDetail(webView: webView, apiURL: api)
                    }
                }
                try? await Task.sleep(for: .milliseconds(600))
            }
            if let best = latestPayload {
                finish(.success(Capture(payload: best, finalURL: webView.url ?? fallbackURL)))
            } else {
                finish(.failure(ResolveError.failed))
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failUnlessCaptured()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failUnlessCaptured()
    }

    private func failUnlessCaptured() {
        #if DEBUG
        print("[BlackBook] douyin didFail hadPayload=\(latestPayload != nil)")
        #endif
        if let payload = latestPayload, isUsable(payload, isNote: activeIsNote) {
            finish(.success(Capture(payload: payload, finalURL: webView?.url ?? fallbackURL)))
        } else {
            finish(.failure(ResolveError.failed))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let verdict = allowed(action: navigationAction)
        #if DEBUG
        print("[BlackBook] douyin nav type=\(navigationAction.navigationType.rawValue) allow=\(verdict) "
              + "\(navigationAction.request.url?.absoluteString.prefix(130) ?? "nil")")
        #endif
        decisionHandler(verdict ? .allow : .cancel)
    }

    /// 只放行「页面正常加载作品页及其静态资源」的导航。
    /// 后台解析不需要任何用户点击，所以点击类跳转一律拦掉——推广/广告落地页正是从这里进来的。
    private func allowed(action: WKNavigationAction) -> Bool {
        guard let target = action.request.url else { return false }
        let scheme = target.scheme?.lowercased()
        guard scheme == "http" || scheme == "https", let host = target.host else { return false }

        if action.navigationType == .linkActivated { return false }

        let lowered = target.absoluteString.lowercased()
        if Self.blockedLandingPatterns.contains(where: { lowered.contains($0) }) { return false }

        // 分享页域名 + 媒体域名 + 页面静态资源域名都放行：
        // 重定向会落在静态资源或 CDN 上，拦掉就等于页面加载失败。
        let allowedHosts = ShareLinkParser.allowedShareHosts + ShareLinkParser.allowedMediaHosts + Self.webAssetHosts
        guard ShareLinkParser.hostMatches(host, domains: allowedHosts) else { return false }

        // 跳到别的作品就是离开了目标页（推荐位、广告位都属于这种），一律拦掉。
        if let targetWorkID = DouyinPageParser.workID(from: target) {
            return targetWorkID == expectedWorkID
        }
        return true
    }
    /// 推广 / 下载 / 外链落地页路径特征。
    /// 只列真正的落地页形态：像 `ad.douyin` 这种宽泛片段会连带命中页面自身的静态资源域名。
    static let blockedLandingPatterns = [
        "/download", "/ug/", "/promotion", "apps.apple.com", "itunes.apple.com",
        "/login", "/advert", "/activity/", "/douyin-lite"
    ]

    // MARK: - 页面脚本

    /// 在 document start 注入：桌面指纹对齐 + 记录页面自身的媒体/接口请求。
    static func bootstrapScript(desktopFingerprint: Bool, workID: String) -> String {
        let fingerprint = desktopFingerprint ? """
          const define = (object, key, value) => { try { Object.defineProperty(object, key, { get: () => value, configurable: true }); } catch (_) {} };
          define(navigator, 'platform', 'MacIntel');
          define(navigator, 'vendor', 'Google Inc.');
          define(navigator, 'maxTouchPoints', 0);
          define(navigator, 'hardwareConcurrency', 10);
          define(navigator, 'deviceMemory', 16);
          define(navigator, 'webdriver', undefined);
          define(navigator, 'languages', ['zh-CN', 'zh', 'en']);
          try {
            Object.defineProperty(navigator, 'userAgentData', { get: () => ({
              brands: [{ brand: 'Chromium', version: '131' }, { brand: 'Google Chrome', version: '131' }, { brand: 'Not?A_Brand', version: '24' }],
              mobile: false, platform: 'macOS',
              getHighEntropyValues: () => Promise.resolve({ platform: 'macOS', platformVersion: '10.15.7', architecture: 'x86', bitness: '64', model: '', uaFullVersion: '131.0.0.0' })
            }), configurable: true });
          } catch (_) {}
          if (!window.chrome) { window.chrome = { runtime: {}, app: { isInstalled: false }, csi: () => {}, loadTimes: () => {} }; }
        """ : ""

        return """
        (() => {
          const state = window.__bb = window.__bb || { urls: [], api: [], detail: null, errors: [] };
          state.workID = "\(workID)";
        \(fingerprint)
          // 后台解析必须无声、无全屏：页面里的推广视频即使自动播放，也不能被用户看到或听到。
          // 只做「播放前静音」，不去改写 muted 的读取语义——那类自相矛盾的行为很容易被风控识别。
          try {
            const originalPlay = HTMLMediaElement.prototype.play;
            HTMLMediaElement.prototype.play = function () {
              try { this.muted = true; this.volume = 0; } catch (_) {}
              try { return originalPlay.apply(this, arguments); } catch (_) { return Promise.resolve(); }
            };
            if (HTMLMediaElement.prototype.webkitEnterFullscreen) {
              HTMLMediaElement.prototype.webkitEnterFullscreen = function () {};
            }
            if (HTMLMediaElement.prototype.webkitEnterFullScreen) {
              HTMLMediaElement.prototype.webkitEnterFullScreen = function () {};
            }
          } catch (_) {}
          const MEDIA_RE = /douyinvod\\.com|zjcdn\\.com|bytecdn\\.cn|aweme\\/v1\\/play/;
          const NOTE_IMG_RE = /dy-aweme-images|biz_tag=aweme_images/;
          const DETAIL_RE = /aweme\\/v1\\/web\\/aweme\\/detail|\\/aweme\\/detail/;
          const pushOnce = (list, value) => { try { if (value && list.indexOf(value) < 0 && list.length < 200) list.push(String(value)); } catch (_) {} };
          const record = (value) => { try { if (value) pushOnce(state.urls, value); } catch (_) {} };

          const originalOpen = XMLHttpRequest.prototype.open;
          const originalSend = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.open = function (method, url) {
            try { this.__bbUrl = url; } catch (_) {}
            return originalOpen.apply(this, arguments);
          };
          XMLHttpRequest.prototype.send = function () {
            try {
              this.addEventListener('load', () => {
                try {
                  const finalUrl = this.responseURL || this.__bbUrl || '';
                  if (MEDIA_RE.test(String(this.__bbUrl)) || MEDIA_RE.test(String(finalUrl))) record(finalUrl || this.__bbUrl);
                  if (DETAIL_RE.test(String(this.__bbUrl)) || DETAIL_RE.test(String(finalUrl))) {
                    pushOnce(state.api, finalUrl || this.__bbUrl);
                    if (typeof this.responseText === 'string' && this.responseText.length > 200) state.detail = this.responseText;
                  }
                } catch (_) {}
              });
            } catch (_) {}
            return originalSend.apply(this, arguments);
          };

          const originalFetch = window.fetch;
          if (originalFetch) {
            window.fetch = function (input) {
              const requested = (typeof input === 'string') ? input : ((input && input.url) || '');
              const promise = originalFetch.apply(this, arguments);
              try {
                promise.then((response) => {
                  try {
                    const finalUrl = response.url || requested;
                    if (MEDIA_RE.test(String(requested)) || MEDIA_RE.test(String(finalUrl))) record(finalUrl || requested);
                    if (DETAIL_RE.test(String(requested)) || DETAIL_RE.test(String(finalUrl))) {
                      pushOnce(state.api, requested || finalUrl);
                      response.clone().text().then((text) => {
                        try { if (text && text.length > 200) state.detail = text; } catch (_) {}
                      }).catch(() => {});
                    }
                  } catch (_) {}
                  return response;
                }).catch(() => {});
              } catch (_) {}
              return promise;
            };
          }

          const originalLoad = HTMLMediaElement.prototype.load;
          HTMLMediaElement.prototype.load = function () {
            try { record(this.currentSrc || this.src); } catch (_) {}
            return originalLoad.apply(this, arguments);
          };
          try {
            const descriptor = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
            if (descriptor && descriptor.set) {
              Object.defineProperty(HTMLMediaElement.prototype, 'src', {
                get: descriptor.get,
                set: function (value) { try { record(value); } catch (_) {} return descriptor.set.call(this, value); },
                configurable: true
              });
            }
          } catch (_) {}

          setInterval(() => {
            try {
              document.querySelectorAll('video').forEach((element) => { record(element.currentSrc || element.src); });
            } catch (_) {}
            try {
              (window.performance && window.performance.getEntriesByType ? window.performance.getEntriesByType('resource') : []).forEach((entry) => {
                try { if (MEDIA_RE.test(entry.name || '')) record(entry.name); } catch (_) {}
              });
            } catch (_) {}
          }, 400);

          window.addEventListener('error', (event) => {
            try { state.errors.push(String((event && event.message) || 'error')); } catch (_) {}
          });
        })();
        """
    }

    private func snapshot(webView: WKWebView) async throws -> String {
        let escapedID = expectedWorkID.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        // 脚本兜底抽取只在图文作品上开启：视频页面的 script 文本里也会出现
        // 推荐位的图文作品图，若一并收集，解析器会「有图就返回」而丢掉真正的视频。
        let noteMode = activeIsNote ? "true" : "false"
        let script = """
        (() => {
          const NOTE_MODE = \(noteMode);
          const state = window.__bb || {};
          const videos = [];
          const seen = Object.create(null);
          const addVideo = (src, width, height) => {
            if (!src || typeof src !== 'string' || seen[src]) return;
            seen[src] = 1;
            videos.push({ src: src, width: width || 0, height: height || 0 });
          };
          const elements = Array.from(document.querySelectorAll('video'));
          elements.forEach((element) => { try { element.muted = true; const p = element.play(); if (p && p.catch) p.catch(() => {}); } catch (_) {} });
          elements.forEach((element) => addVideo(element.currentSrc || element.src, element.videoWidth, element.videoHeight));
          try {
            (window.performance && window.performance.getEntriesByType ? window.performance.getEntriesByType('resource') : []).forEach((entry) => {
              try {
                const name = entry.name || '';
                if (/douyinvod\\.com|zjcdn\\.com|bytecdn\\.cn|aweme\\/v1\\/play/.test(name)) {
                  videos.push({ src: name, width: 0, height: 0 });
                }
              } catch (_) {}
            });
          } catch (_) {}
          (state.urls || []).forEach((url) => { if (typeof url === 'string' && seen[url] !== 1) { seen[url] = 1; videos.push({ src: url, width: 0, height: 0 }); } });

          // 图文作品：作品图带 `dy-aweme-images` 模板标记，页面素材（图标/头像/推广位）不带。
          // 只认这个标记，避免把页面广告素材当成作品图。
          // 注意：这里的正则必须自带字面量——bootstrap 脚本里的 const 在 IIFE 作用域内，快照访问不到。
          const images = [];
          const seenImage = Object.create(null);
          const isNoteImage = (src) => typeof src === 'string' && /dy-aweme-images|biz_tag=aweme_images/.test(src);
          const addImage = (src, width, height) => {
            if (!isNoteImage(src) || seenImage[src]) return;
            seenImage[src] = 1;
            images.push({ src: src, width: width || 0, height: height || 0 });
          };
          try {
            document.querySelectorAll('img').forEach((element) => {
              try {
                element.loading = 'eager';
                const lazy = element.getAttribute('data-src') || element.getAttribute('data-lazy-src');
                if (lazy && !isNoteImage(element.src || '')) element.src = lazy;
              } catch (_) {}
            });
            document.querySelectorAll('img').forEach((element) => {
              addImage(element.currentSrc || element.src, element.naturalWidth, element.naturalHeight);
            });
          } catch (_) {}
          try {
            (window.performance && window.performance.getEntriesByType ? window.performance.getEntriesByType('resource') : []).forEach((entry) => {
              try { addImage(entry.name, 0, 0); } catch (_) {}
            });
          } catch (_) {}
          // 兜底：反爬外壳（jsvm）有时会把 React 渲染卡住——DOM 里既没有 `<img>`，
          // 也没有「5/10」计数器（整页 title 都是空的），但 RSC flight payload
          // （`self.__pace_f.push`）已经写进 `<script>` 文本，作品图地址就在里面。
          // 直接从脚本文本里取地址，不依赖渲染是否完成。
          if (NOTE_MODE) {
            try {
              const BS = String.fromCharCode(92);
              let text = '';
              document.querySelectorAll('script').forEach((node) => { text += (node.textContent || '') + String.fromCharCode(10); });
              if (text.indexOf(BS) >= 0) {
                // flight payload 会把 & 与 / 转义（unicode 形式），先还原再取地址
                text = text.split(BS + 'u0026').join('&').split(BS + 'u0025').join('%').split(BS + '/').join('/');
              }
              // 终止字符：引号、尖括号、空白、反斜杠（用 charCode 比较，避免嵌套转义）
              const stops = { 34: 1, 39: 1, 60: 1, 62: 1, 92: 1, 10: 1, 13: 1, 32: 1, 9: 1 };
              const pieces = text.split('~tplv-dy-aweme-images');
              for (let index = 1; index < pieces.length; index += 1) {
                const head = pieces[index - 1];
                const tail = pieces[index];
                const start = Math.max(head.lastIndexOf('https://'), head.lastIndexOf('http://'));
                if (start < 0) continue;
                let end = tail.length;
                for (let cursor = 0; cursor < tail.length; cursor += 1) {
                  if (stops[tail.charCodeAt(cursor)] === 1) { end = cursor; break; }
                }
                addImage(head.slice(start) + '~tplv-dy-aweme-images' + tail.slice(0, end), 0, 0);
              }
            } catch (_) {}
          }
          // 图集总数：页面上的「5/10」计数器。
          let imageTotal = 0;
          try {
            const counterRe = /^\\s*(\\d{1,3})\\s*\\/\\s*(\\d{1,3})\\s*$/;
            const nodes = document.querySelectorAll('span,div,em,i');
            for (let index = 0; index < nodes.length; index += 1) {
              const text = (nodes[index].textContent || '').trim();
              const match = counterRe.exec(text);
              if (match) {
                const total = parseInt(match[2], 10);
                if (total > imageTotal) imageTotal = total;
              }
            }
          } catch (_) {}
          // 计数器是渲染产物，渲染没完成时取不到；用「作品图身份数」兜底：
          // 同一张图的多个镜像主机与格式共用同一存储路径，所以身份数就是图片张数。
          try {
            const identities = Object.create(null);
            images.forEach((item) => {
              try {
                const path = String(item.src).split('~tplv-dy-aweme-images')[0];
                const hostEnd = path.indexOf('//') >= 0 ? path.indexOf('/', path.indexOf('//') + 2) : -1;
                identities[hostEnd >= 0 ? path.slice(hostEnd) : path] = 1;
              } catch (_) {}
            });
            const distinct = Object.keys(identities).length;
            if (distinct > imageTotal) imageTotal = distinct;
          } catch (_) {}

          const meta = (property) => { try { const node = document.querySelector('meta[property="' + property + '"]'); return node ? (node.content || '') : ''; } catch (_) { return ''; } };
          const scripts = Array.from(document.scripts).map((node) => node.textContent || '')
            .filter((text) => /playAddr|play_addr|videoInfoRes|aweme_detail|imagePostInfo/.test(text)).slice(0, 6);
          return JSON.stringify({
            workID: "\(escapedID)",
            title: document.title || meta('og:title') || '',
            videos: videos,
            images: images,
            imageTotal: imageTotal,
            detail: (typeof state.detail === 'string' && state.detail.length > 200) ? state.detail : null,
            api: state.api || [],
            embedded: [state.detail, meta('og:video')].filter(Boolean),
            scripts: scripts
          });
        })()
        """
        guard let value = try await webView.evaluateJavaScript(script) as? String else { throw ResolveError.failed }
        #if DEBUG
        // 页面脚本一旦在快照里抛错，这里会立刻显形（之前被 try/catch 吞掉，排查了很久）。
        if let data = value.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let videos = (root["videos"] as? [Any])?.count ?? 0
            let images = (root["images"] as? [Any])?.count ?? 0
            let total = (root["imageTotal"] as? NSNumber)?.intValue ?? 0
            print("[BlackBook] douyin snapshot videos=\(videos) images=\(images) imageTotal=\(total)")
        }
        #endif
        return value
    }

    /// 把页面自己发过的签名详情地址重放一次，取回完整 JSON 写进 `__bb.detail`。
    private func refetchDetail(webView: WKWebView, apiURL: String) {
        let escaped = apiURL.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        (() => {
          fetch("\(escaped)", { credentials: 'include' })
            .then((response) => response.text())
            .then((text) => { try { if (text && text.length > 200) window.__bb.detail = text; } catch (_) {} })
            .catch(() => {});
        })()
        """
        webView.evaluateJavaScript(script) { _, _ in }
    }

    private func containsDirectCDN(_ payload: String) -> Bool {
        Self.directCDNHosts.contains { payload.contains($0) }
    }

    private func payloadObject(_ payload: String) -> [String: Any]? {
        guard let data = payload.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// 是否捕获到了图文作品的作品图（快照里的 images 已经按 `dy-aweme-images` 过滤过）。
    private func containsNoteImages(_ payload: String) -> Bool {
        guard let root = payloadObject(payload), let images = root["images"] as? [Any] else { return false }
        return !images.isEmpty
    }

    /// 图片是否已经取全：数量达到页面上的图集总数（例如 `5/10` 里的 10）。
    private func containsCompleteNoteImages(_ payload: String) -> Bool {
        guard let root = payloadObject(payload), let images = root["images"] as? [Any], !images.isEmpty else {
            return false
        }
        let total = (root["imageTotal"] as? NSNumber)?.intValue ?? 0
        return total > 0 && images.count >= total
    }

    /// 保留「信息最全」的那一帧：先比作品图数量，再比视频数量。
    /// 图文页的图片是逐步渲染的，见一张就收工会只抓到第一张；
    /// 而视频页的后几帧才带播放地址，所以同分时必须取较新的一帧，不能把后面的丢掉。
    private static func isBetterPayload(_ candidate: String, than current: String?) -> Bool {
        guard let current else { return true }
        let fresh = payloadMediaCounts(candidate)
        let existing = payloadMediaCounts(current)
        if fresh.images != existing.images { return fresh.images > existing.images }
        if fresh.videos != existing.videos { return fresh.videos > existing.videos }
        return true
    }

    private static func payloadMediaCounts(_ payload: String) -> (images: Int, videos: Int) {
        guard let data = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (0, 0)
        }
        return ((root["images"] as? [Any])?.count ?? 0, (root["videos"] as? [Any])?.count ?? 0)
    }

    private func firstDetailAPI(in payload: String) -> String? {
        guard let data = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let api = root["api"] as? [String], let first = api.first,
              !first.isEmpty, first.count < 4096 else { return nil }
        return first
    }

    private func finish(_ result: Result<Capture, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        pollTask?.cancel()
        timeoutTask?.cancel()
        pollTask = nil
        timeoutTask = nil
        latestPayload = nil
        didRequestDetailRefetch = false
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        hostWindow?.orderOut(nil)
        hostWindow?.contentView = nil
        hostWindow = nil
        continuation.resume(with: result)
    }
}
