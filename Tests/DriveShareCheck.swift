import Foundation

private final class Fixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let value: String
        var status = 200
        let scenario = request.value(forHTTPHeaderField: "TestScenario")
        let refreshed = request.value(forHTTPHeaderField: "Cookie")?.contains("refresh=1") == true
        var fields = [String: String]()
        switch url.path {
        case "/1/clouddrive/share/sharepage/token":
            if scenario != nil, refreshed { value = #"{"data":{"stoken":"fresh"}}"#; break }
            value = #"{"data":{"stoken":"test"}}"#
        case "/1/clouddrive/share/sharepage/detail":
            if scenario == "folder" {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let pdir = query.first { $0.name == "pdir_fid" }?.value ?? ""
                if pdir == "dir-root" {
                    value = #"{"data":{"list":[{"fid":"f1","share_fid_token":"t1","file_name":"one.txt","size":3,"dir":false},{"fid":"dir-sub","file_name":"sub","dir":true,"file_type":0}]}}"#
                } else if pdir == "dir-sub" {
                    value = #"{"data":{"list":[{"fid":"f2","share_fid_token":"t2","file_name":"two.txt","size":3,"dir":false}]}}"#
                } else {
                    value = #"{"data":{"list":[]}}"#
                }
                break
            }
            if scenario == "folder-bad-name" {
                value = #"{"data":{"list":[{"fid":"dir-evil","file_name":"../evil","dir":true}]}}"#
                break
            }
            if scenario == "folder-empty" {
                value = #"{"data":{"list":[]}}"#
                break
            }
            if scenario != nil, refreshed {
                precondition(url.query!.contains("stoken=fresh"))
                value = scenario == "removed" ? #"{"data":{"list":[{"fid":"other"}]}}"#
                    : #"{"data":{"list":[{"fid":"other"},{"fid":"f","share_fid_token":"new","file_name":"a.zip","size":3}]}}"#
                break
            }
            precondition(url.query!.contains("stoken=test"))
            value = #"{"data":{"list":[{"fid":"f","share_fid_token":"t","file_name":"a.zip","size":3}]}}"#
        case "/1/clouddrive/file/download":
            if scenario != nil && !scenario!.hasPrefix("folder") && (!refreshed || scenario == "persistent") {
                status = 400
                fields["Set-Cookie"] = "refresh=1; Domain=.quark.cn; Path=/; Secure"
                value = #"{"code":23018}"#
                break
            }
            value = #"{"data":[{"download_url":"http://dl-pc-sz.pds.quark.cn:80/file?sig=a%2Bb"}]}"#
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
        fields["Content-Length"] = String(data.count)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: fields)!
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
        for scenario in ["recovered", "removed", "persistent"] {
            let isolated = URLSessionConfiguration.ephemeral
            isolated.protocolClasses = [Fixture.self]
            isolated.httpAdditionalHeaders = ["TestScenario": scenario]
            let job = DownloadTask(source: links[0], platform: .quark)
            let drive = try DriveShare(job, cookie: "", configuration: isolated)
            Diagnostics.shared.clear()
            do {
                let selected = try await drive.resolve()
                precondition(scenario == "recovered" && selected.name == "a.zip")
            } catch {
                let expected = scenario == "removed" ? "文件列表已变化" : "23018"
                precondition(scenario != "recovered" && error.localizedDescription.contains(expected))
            }
            precondition(Diagnostics.shared.lines.filter { $0.contains("retry 23018") }.count == 1)
        }
        // 夸克整文件夹递归下载、目录层级保留与重名文件夹编号
        let folderConfig = URLSessionConfiguration.ephemeral
        folderConfig.protocolClasses = [Fixture.self]
        folderConfig.httpAdditionalHeaders = ["TestScenario": "folder"]
        let folderJob = DownloadTask(source: links[0], platform: .quark)
        let folderDrive = try DriveShare(folderJob, cookie: "BDUSS=test", configuration: folderConfig)
        let folderStage = root.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folderStage, withIntermediateDirectories: false)
        var folderTitle = ""
        let firstBatch = try await folderDrive.downloadQuarkFolder(
            fid: "dir-root", name: "album", stage: folderStage, directory: root,
            onTitle: { folderTitle = $0 }
        ) { _, _, _ in }
        precondition(folderTitle == "album" && firstBatch.count == 2)
        precondition(fm.fileExists(atPath: root.appendingPathComponent("album/one.txt").path))
        precondition(fm.fileExists(atPath: root.appendingPathComponent("album/sub/two.txt").path))
        let secondBatch = try await folderDrive.downloadQuarkFolder(
            fid: "dir-root", name: "album", stage: folderStage, directory: root,
            onTitle: { folderTitle = $0 }
        ) { _, _, _ in }
        precondition(folderTitle == "album-1" && secondBatch.count == 2)
        precondition(fm.fileExists(atPath: root.appendingPathComponent("album-1/sub/two.txt").path))

        for badScenario in ["folder-bad-name", "folder-empty"] {
            let badConfig = URLSessionConfiguration.ephemeral
            badConfig.protocolClasses = [Fixture.self]
            badConfig.httpAdditionalHeaders = ["TestScenario": badScenario]
            let badDrive = try DriveShare(folderJob, cookie: "BDUSS=test", configuration: badConfig)
            do {
                _ = try await badDrive.downloadQuarkFolder(fid: "dir-root", name: "bad", stage: folderStage, directory: root) { _, _, _ in }
                fatalError("expected failure for \(badScenario)")
            } catch is EngineError {}
        }

        print("网盘分享解析、提取码、下载、重名、文件夹递归及错误处理测试通过")
    }
}
