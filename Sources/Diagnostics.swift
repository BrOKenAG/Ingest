import Foundation

@MainActor
final class Diagnostics: ObservableObject {
    static let shared = Diagnostics()
    @Published private(set) var lines: [String] = []
    @Published private(set) var sending = false
    @Published var status = ""

    // No arbitrary messages: source URLs, filenames, error descriptions and credentials stay local.
    enum Event: String {
        case launch, queued, started, retry, cancelled, completed, failed
        case resolving, downloading, verifying, rejectedAddress, loginRequired, invalidSize
        case installing, installed, checking, current, available, api, transfer
    }

    func record(_ event: Event, task: DownloadTask? = nil, platform: Platform? = nil,
                engine: EngineKind? = nil, code: Int? = nil) {
        let component = engine?.rawValue ?? task?.platform.rawValue ?? platform?.rawValue ?? "app"
        let id = task.map { String($0.id.uuidString.prefix(8)) } ?? "-"
        let suffix = code.map { " \($0)" } ?? ""
        let time = ISO8601DateFormatter().string(from: Date())
        lines.append("\(time) \(component) \(id) \(event.rawValue)\(suffix)")
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
    }

    func clear() {
        lines.removeAll()
        status = ""
    }

    func report(version: String, build: String) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return (["Ingest \(version) (\(build)) / macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"] + lines)
            .joined(separator: "\n")
    }

    func send(_ report: String, configuration: URLSessionConfiguration = .ephemeral) async {
        guard !sending else { return }
        sending = true
        status = "正在发送…"
        defer { sending = false }
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://logs.bka0313.ccwu.cc/v1/report")!, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(report.utf8)
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode
            if code == 202 && data == Data("accepted".utf8) {
                status = "已提交，未确认送达"
            } else if code == 429 {
                status = "发送过于频繁，请稍后重试"
            } else {
                status = "投递失败（HTTP \(code ?? 0)），可复制日志"
            }
        } catch {
            status = "无法确认投递结果，请检查网络或复制日志"
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
