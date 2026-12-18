import Foundation

private final class Fixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let value: String
        switch url.path {
        case "/1/clouddrive/share/sharepage/token": value = #"{"data":{"stoken":"test"}}"#
        case "/1/clouddrive/share/sharepage/detail":
            precondition(url.query!.contains("stoken=test"))
            value = #"{"data":{"list":[{"fid":"f","share_fid_token":"t","file_name":"a.zip","size":3}]}}"#
        case "/1/clouddrive/file/download": value = #"{"data":[{"download_url":"http://dl-pc-sz.pds.quark.cn:80/file?sig=a%2Bb"}]}"#
        case "/share/verify": value = #"{"errno":0,"randsk":"encoded"}"#
        case "/share/list":
            precondition(request.value(forHTTPHeaderField: "Cookie")?.contains("BDCLND=encoded") == true)
            value = #"{"uk":10,"share_id":20,"list":[{"fs_id":30,"server_filename":"a.zip","size":"3"}]}"#
        case "/share/tplconfig": value = #"{"data":{"sign":"sign","timestamp":123}}"#
        case "/api/sharedownload": value = #"{"list":[{"dlink":"https://d.baidupcs.com/file"}]}"#
        case "/v2/share_link/get_share_token": value = #"{"share_token":"share"}"#
        case "/adrive/v2/file/list_by_share":
            precondition(request.value(forHTTPHeaderField: "X-Share-Token") == "share")
            value = #"{"items":[{"file_id":"a","name":"a.zip","size":3,"type":"file"}]}"#
        case "/v2/file/get_share_link_download_url": value = #"{"download_url":"https://a.aliyuncs.com/file"}"#
        case "/file":
            precondition(url.scheme == "https")
            if url.host == "dl-pc-sz.pds.quark.cn" {
                precondition(url.query == "sig=a%2Bb" && url.port == nil)
                precondition(request.value(forHTTPHeaderField: "Cookie") == "BDUSS=test")
            }
            precondition(request.value(forHTTPHeaderField: "X-Share-Token") == nil)
            if url.host == "a.aliyuncs.com" { precondition(request.value(forHTTPHeaderField: "Cookie") == nil) }
            value = "abc"
        default: fatalError(url.path)
        }
        let data = Data(value.utf8)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Length": String(data.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
struct DriveShareCheck {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        precondition(DriveShare.allowed(URL(string: "https://test.drive.quark.cn:443/file")!, .quark))
        precondition(!DriveShare.allowed(URL(string: "https://test.drive.quark.cn:8443/file")!, .quark))
        precondition(!DriveShare.allowed(URL(string: "http://test.drive.quark.cn/file")!, .quark))
        for rejected in ["https://dl-pc-sz.pds.quark.cn.example.org/file", "https://other.pds.quark.cn/file",
                         "https://dl-pc-sz.pds.quark.cn:8443/file", "http://dl-pc-sz.pds.quark.cn/file"] {
            precondition(!DriveShare.allowed(URL(string: rejected)!, .quark))
        }
        let input = "https://pan.quark.cn/s/abc 提取码：a123\nhttps://pan.baidu.com/s/1ab 提取码: b234\nhttps://www.alipan.com/s/xyz?pwd=c345"
        let links = LinkParser.extractURLs(from: input)
        precondition(links.count == 3 && links[0].hasSuffix("pwd=a123") && links[1].hasSuffix("pwd=b234"))
        for (i, platform) in [Platform.quark, .baidu, .alipan].enumerated() {
            precondition(LinkParser.platform(for: links[i]) == platform)
            let job = DownloadTask(source: links[i], platform: platform)
            let drive = try DriveShare(job, cookie: "BDUSS=test", configuration: config)
            let file = try await drive.resolve()
            let stage = root.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            let saved = try await drive.save(file, stage: stage, directory: root) { _ in }
            precondition(saved.lastPathComponent == ["a.zip","a-1.zip","a-2.zip"][i])
            let bytes = try Data(contentsOf: saved)
            precondition(bytes == Data("abc".utf8))
            for bad in [DriveShare.File(name: "../bad", size: 3, url: file.url),
                        DriveShare.File(name: "bad", size: 4, url: file.url)] {
                do {
                    _ = try await drive.save(bad, stage: stage, directory: root) { _ in }
                    fatalError("invalid file saved")
                } catch is EngineError {}
            }
            precondition(!DriveShare.allowed(URL(string: "https://test.drive.quark.cn.example.org/f")!, platform))
        }
        print("网盘分享解析、提取码、下载、重名及错误处理测试通过")
    }
}
