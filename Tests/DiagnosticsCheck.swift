import Foundation

private final class Relay: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        precondition(request.httpMethod == "POST" && request.url?.absoluteString == "https://logs.bka0313.ccwu.cc/v1/report")
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        let status = Int(request.value(forHTTPHeaderField: "TestStatus") ?? "") ?? 202
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("accepted".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct DiagnosticsCheck {
    @MainActor static func main() async {
        let log = Diagnostics()
        var task = DownloadTask(source: "https://example.invalid/?pwd=private", platform: .quark)
        task.title = "private.zip"
        log.record(.launch)
        for _ in 0..<200 { log.record(.loginRequired, task: task, code: 31001) }
        let report = log.report(version: "1.2.3", build: "8")
        precondition(log.lines.count == 200 && !report.contains("private") && !report.contains("launch"))
        precondition(report.contains("Ingest 1.2.3 (8)") && report.contains("loginRequired 31001"))
        for (status, expected) in [(202, "已提交，未确认送达"), (429, "过于频繁"), (502, "失败")] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [Relay.self]
            config.httpAdditionalHeaders = ["TestStatus": String(status)]
            await log.send(report, configuration: config)
            precondition(log.status.contains(expected) && !log.sending)
        }
        log.clear()
        precondition(log.lines.isEmpty && log.status.isEmpty)
        print("诊断日志隐私、容量和投递状态测试通过")
    }
}
