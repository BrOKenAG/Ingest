import Foundation

// Simulate GitHub's release endpoint and stop at the binary request. No network access.
private final class RateLimit: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        if url.host == "api.github.com" {
            let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil,
                                           headerFields: ["X-RateLimit-Remaining": "0"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
        } else {
            precondition(url.absoluteString.hasPrefix("https://github.com/yt-dlp/yt-dlp/releases/download/"))
            precondition(url.lastPathComponent == "yt-dlp_macos")
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
    }
    override func stopLoading() {}
}

@main struct RateLimitCheck {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RateLimit.self]
        let manager = EngineManager(root: root, session: URLSession(configuration: config))
        do {
            _ = try await manager.ensure(.ytDlp)
            fatalError("不应在未下载时安装成功")
        } catch URLError.notConnectedToInternet {}
        precondition(manager.versions.isEmpty)
        let existing = root.appendingPathComponent("ytDlp")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
        let marker = existing.appendingPathComponent(".version")
        try Data("existing".utf8).write(to: marker)
        do {
            try await manager.update(.ytDlp)
            fatalError("限流不可触发已安装引擎降级")
        } catch let error as EngineError {
            precondition(error.localizedDescription.contains("GitHub"))
        }
        let saved = try Data(contentsOf: marker)
        precondition(saved == Data("existing".utf8))
        try FileManager.default.removeItem(at: root)
        print("首次安装走官方直链，限流时保留已有安装")
    }
}
