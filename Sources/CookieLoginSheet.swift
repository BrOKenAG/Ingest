import AppKit
import Network
import SwiftUI
import WebKit

/// 隔离的内置登录窗口：使用非持久化 WKWebsiteDataStore，支持显式继承 macOS 系统代理与提取包含 HttpOnly 在内的完整 Cookie。
struct CookieLoginSheet: View {
    let platform: Platform
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session: LoginWebSession
    @State private var saveError: String?

    init(platform: Platform) {
        self.platform = platform
        _session = StateObject(wrappedValue: LoginWebSession(platform: platform))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PlatformIcon(platform: platform, size: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                VStack(alignment: .leading, spacing: 1) {
                    Text("登录 \(platform.label)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(IngestTheme.ink)
                    if let host = session.currentHost {
                        Text(host)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(IngestTheme.inkMuted)
                            .lineLimit(1)
                    }
                }
                if session.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.leading, 2)
                }
                Spacer()
                if session.cookieCount > 0 {
                    Text("已读取 \(session.cookieCount) 项")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(IngestTheme.inkSecondary)
                        .monospacedDigit()
                }
                Button {
                    saveError = nil
                    session.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(IngestButtonStyle(subtle: true, height: 26, horizontalPadding: 8, fontSize: 11))
                .help("刷新")

                Button("取消") { dismiss() }
                    .buttonStyle(IngestButtonStyle(subtle: true, height: 26, horizontalPadding: 10, fontSize: 11))

                Button(platform == .alipan ? "授权本次会话" : "保存 Cookie") { save() }
                    .buttonStyle(IngestButtonStyle(prominent: true, height: 26, horizontalPadding: 10, fontSize: 11))
                    .disabled(platform != .alipan && session.cookieCount == 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(IngestTheme.canvas)

            IngestRule()

            if let message = saveError ?? session.loadError {
                HStack(spacing: 6) {
                    IngestDot(color: IngestTheme.signalError, size: 6)
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(IngestTheme.signalError)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(IngestTheme.signalError.opacity(0.08))
                IngestRule()
            }

            LoginWebView(webView: session.webView)
        }
        .frame(width: 860, height: 640)
        .onAppear { session.start() }
        .onDisappear { session.teardown() }
    }

    private func save() {
        Task {
            if platform == .alipan {
                do {
                    let script = """
                    (() => {
                      if (!['https://www.alipan.com', 'https://www.aliyundrive.com'].includes(location.origin)) return '';
                      return JSON.parse(localStorage.getItem('token') || '{}').access_token || '';
                    })()
                    """
                    guard let token = try await session.webView.evaluateJavaScript(script) as? String,
                          !token.isEmpty else { throw EngineError("请先完成阿里云盘登录") }
                    settings.aliAccessToken = token
                    settings.cookieNotice = "阿里云盘已授权，退出应用后失效"
                    dismiss()
                } catch { saveError = error.localizedDescription }
                return
            }
            let formatted = await session.exportFormattedCookies()
            guard !formatted.isEmpty else {
                saveError = "未读取到有效 Cookie"
                return
            }
            settings.setCookie(formatted, for: platform)
            if settings.cookieError == nil {
                settings.cookieNotice = "已保存 \(platform.label) 的本地 Cookie"
                dismiss()
            } else {
                saveError = settings.cookieError
            }
        }
    }
}

@MainActor
private final class LoginWebSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    private static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    let platform: Platform
    let webView: WKWebView
    @Published var isLoading = false
    @Published var cookieCount = 0
    @Published var currentHost: String?
    @Published var loadError: String?

    private let dataStore: WKWebsiteDataStore
    private var started = false
    private var tornDown = false

    init(platform: Platform) {
        self.platform = platform
        let store = WKWebsiteDataStore.nonPersistent()
        Self.applySystemProxy(to: store)
        self.dataStore = store
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = Self.safariUserAgent
        view.allowsBackForwardNavigationGestures = true
        self.webView = view
        self.currentHost = platform.loginURL?.host
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        store.httpCookieStore.add(self)
    }

    /// 显式读取 macOS 系统代理设置（HTTP/HTTPS/SOCKS5）写入非持久化 WKWebsiteDataStore，
    /// 避免部分系统版本上隔离 WebKit 进程忽略本地代理（如 127.0.0.1）。
    private static func applySystemProxy(to store: WKWebsiteDataStore) {
        guard #available(macOS 14.0, *) else { return }
        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else { return }
        let exceptions = raw[kCFNetworkProxiesExceptionsList as String] as? [String] ?? []
        var configs: [ProxyConfiguration] = []

        if let enabled = raw[kCFNetworkProxiesHTTPSEnable as String] as? NSNumber, enabled.boolValue,
           let host = raw[kCFNetworkProxiesHTTPSProxy as String] as? String, !host.isEmpty,
           let portNum = raw[kCFNetworkProxiesHTTPSPort as String] as? NSNumber,
           let port = NWEndpoint.Port(rawValue: portNum.uint16Value) {
            var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: NWEndpoint.Host(host), port: port))
            if !exceptions.isEmpty { proxy.excludedDomains = exceptions }
            configs.append(proxy)
        } else if let enabled = raw[kCFNetworkProxiesHTTPEnable as String] as? NSNumber, enabled.boolValue,
                  let host = raw[kCFNetworkProxiesHTTPProxy as String] as? String, !host.isEmpty,
                  let portNum = raw[kCFNetworkProxiesHTTPPort as String] as? NSNumber,
                  let port = NWEndpoint.Port(rawValue: portNum.uint16Value) {
            var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: NWEndpoint.Host(host), port: port))
            if !exceptions.isEmpty { proxy.excludedDomains = exceptions }
            configs.append(proxy)
        }

        if let enabled = raw[kCFNetworkProxiesSOCKSEnable as String] as? NSNumber, enabled.boolValue,
           let host = raw[kCFNetworkProxiesSOCKSProxy as String] as? String, !host.isEmpty,
           let portNum = raw[kCFNetworkProxiesSOCKSPort as String] as? NSNumber,
           let port = NWEndpoint.Port(rawValue: portNum.uint16Value) {
            var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(host: NWEndpoint.Host(host), port: port))
            if !exceptions.isEmpty { proxy.excludedDomains = exceptions }
            configs.append(proxy)
        }

        if !configs.isEmpty {
            store.proxyConfigurations = configs
        }
    }

    func start() {
        guard !started, !tornDown, let url = platform.loginURL else { return }
        started = true
        isLoading = true
        loadError = nil
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        webView.load(request)
    }

    func reload() {
        guard !tornDown else { return }
        loadError = nil
        if webView.url != nil {
            webView.reload()
        } else if let url = platform.loginURL {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            webView.load(request)
        }
    }

    func teardown() {
        guard !tornDown else { return }
        tornDown = true
        dataStore.httpCookieStore.remove(self)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    func exportFormattedCookies() async -> String {
        let all = await dataStore.httpCookieStore.allCookies()
        return AppSettings.formatCookies(all, domains: platform.cookieDomains, asHeader: platform.usesHeaderCookie)
    }

    private func refreshCookieCount() {
        guard !tornDown else { return }
        dataStore.httpCookieStore.getAllCookies { [weak self] all in
            guard let self else { return }
            let count = AppSettings.matchingCookies(all, domains: self.platform.cookieDomains).count
            DispatchQueue.main.async {
                if !self.tornDown { self.cookieCount = count }
            }
        }
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        refreshCookieCount()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        loadError = nil
        if let host = webView.url?.host { currentHost = host }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let host = webView.url?.host { currentHost = host }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        if let host = webView.url?.host { currentHost = host }
        refreshCookieCount()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        report(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        report(error)
    }

    private func report(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
        loadError = "页面加载失败：\(error.localizedDescription)"
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

private struct LoginWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
