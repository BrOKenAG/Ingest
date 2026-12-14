import CryptoKit
import Foundation

struct EngineError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
final class EngineManager: ObservableObject {
    static let shared = EngineManager()
    @Published private(set) var versions: [EngineKind: String] = [:]
    @Published private(set) var busy: EngineKind?
    @Published var status = ""

    private let root: URL
    private let session: URLSession
    private let fm = FileManager.default

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            let digest: String?
        }
        let tag_name: String
        let assets: [Asset]
    }

    private func spec(_ kind: EngineKind) -> (repo: String, names: [String]) {
        switch kind {
        case .ytDlp: return ("yt-dlp/yt-dlp", ["yt-dlp"])
        case .ffmpeg: return ("@dfloresc/ffmpeg-macos-lgpl", ["bin/ffmpeg", "bin/ffprobe"])
        case .xhs: return ("JoeanAmier/XHS-Downloader", ["XHS-Downloader"])
        case .douk: return ("JoeanAmier/TikTokDownloader", ["DouK-Downloader"])
        }
    }

    // Used only for a missing engine when GitHub rate-limits release discovery.
    private func fallback(_ kind: EngineKind) -> (tag: String, digest: String)? {
        switch kind {
        case .ytDlp:
            return ("2026.12.12", "sha256:1f5896e8d8f6a29c97ce1b9831923284cbe852d086a52b9d7286065e5bbed619")
        case .xhs:
            #if arch(arm64)
            return ("2.9", "sha256:d3891168983d37c20fb9bbf75dd3bda499d3fff1ada02fc10ee8450d3af37b13")
            #else
            return ("2.9", "sha256:1e375cc23d1c154dd5792b8f738c12e4a8098f8e83b1df5357f11710ce528236")
            #endif
        case .douk:
            #if arch(arm64)
            return ("5.8", "sha256:e989a85dee260c606c5a048be0fb8d34dbbff38969cdf99c3bedd9764ec5a28c")
            #else
            return ("5.8", "sha256:6b48f99c013b9464506757241aa0ea1567d9dafd8bd4fd2a4beff376a0927616")
            #endif
        case .ffmpeg: return nil
        }
    }

    private func rateLimited(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 429 || (http.statusCode == 403 &&
            http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0")
    }

    private func directory(_ kind: EngineKind) -> URL {
        root.appendingPathComponent(kind.rawValue, isDirectory: true)
    }

    init(root: URL? = nil, session: URLSession = .shared) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HDGet/Engines")
        self.session = session
        for kind in EngineKind.allCases {
            let marker = directory(kind).appendingPathComponent(".version")
            if let version = try? String(contentsOf: marker, encoding: .utf8), !version.isEmpty,
               spec(kind).names.allSatisfy({ fm.isExecutableFile(atPath: directory(kind).appendingPathComponent($0).path) }) {
                versions[kind] = version
            }
        }
    }

    func ensure(_ kind: EngineKind) async throws -> URL {
        let names = spec(kind).names
        if versions[kind] == nil || !names.allSatisfy({ fm.isExecutableFile(atPath: directory(kind).appendingPathComponent($0).path) }) {
            try await update(kind)
        }
        return directory(kind).appendingPathComponent(names[0])
    }

    func update(_ kind: EngineKind) async throws {
        guard busy == nil else { throw EngineError("正在安装其他引擎") }
        busy = kind
        defer { busy = nil }
        do {
            try await install(kind)
        } catch {
            status = Task.isCancelled ? "已取消安装" : error.localizedDescription
            throw error
        }
    }

    private func install(_ kind: EngineKind) async throws {
        let (repo, names) = spec(kind)
        status = "正在获取 \(kind.label)…"
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x64"
        #endif
        let stage = root.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer {
            do { if fm.fileExists(atPath: stage.path) { try fm.removeItem(at: stage) } }
            catch { NSLog("HDGet 清理引擎临时目录失败 %@", error.localizedDescription) }
        }
        let tag: String
        if kind == .ffmpeg {
            tag = try await installFFmpeg(package: "\(repo)-\(arch)", in: stage)
        } else {
            let api = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
            var request = URLRequest(url: api)
            request.setValue("HDGet", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            let name = names[0]
            func filename(_ tag: String) -> String {
                kind == .ytDlp ? "yt-dlp_macos" : "\(name)_V\(tag)_macOS_\(arch.uppercased()).zip"
            }
            let base = "https://github.com/\(repo)/releases/download/"
            let asset: Release.Asset
            if rateLimited(response), !fm.fileExists(atPath: directory(kind).path),
               let pin = fallback(kind), let url = URL(string: base + pin.tag + "/" + filename(pin.tag)) {
                tag = pin.tag
                asset = Release.Asset(name: filename(tag), browser_download_url: url, digest: pin.digest)
            } else {
                try check(response)
                let release = try JSONDecoder().decode(Release.self, from: data)
                tag = release.tag_name
                guard let match = release.assets.first(where: { $0.name == filename(tag) }) else {
                    throw EngineError("缺少发布包 \(filename(tag))")
                }
                asset = match
            }
            guard asset.browser_download_url.absoluteString.hasPrefix(base),
                  let expected = asset.digest, expected.hasPrefix("sha256:") else {
                throw EngineError("发布地址或 SHA-256 校验值异常 \(asset.name)")
            }
            status = "正在下载 \(name) \(tag)…"
            let (file, download) = try await session.download(from: asset.browser_download_url)
            defer { if fm.fileExists(atPath: file.path) { try? fm.removeItem(at: file) } }
            try check(download)
            try await Self.verify(file, expected: expected)
            let binary = stage.appendingPathComponent(name)
            if asset.name.hasSuffix(".zip") {
                let result = try await runProcess(executable: URL(fileURLWithPath: "/usr/bin/unzip"),
                                                  arguments: ["-q", file.path, "-d", stage.path])
                guard result.code == 0 else { throw EngineError("解压失败 \(name)") }
            } else {
                try fm.moveItem(at: file, to: binary)
            }
        }
        let volume = stage.appendingPathComponent("Volume")
        for name in names {
            let binary = stage.appendingPathComponent(name)
            guard try binary.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw EngineError("无效的引擎文件 \(name)")
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            let args: [String]
            switch kind {
            case .ffmpeg: args = ["-version"]
            case .ytDlp: args = ["--ignore-config", "--version"]
            case .xhs: args = ["--help"]
            case .douk: args = []
            }
            let result = try await runProcess(executable: binary, arguments: args, currentDirectory: stage,
                                              input: kind == .douk ? "1\nNO\n" : nil)
            guard result.code == 0, !result.stdout.isEmpty,
                  !result.stdout.contains("--enable-nonfree") else { throw EngineError("\(name) 启动检查失败") }
        }
        if kind == .douk || kind == .xhs {
            // Keep existing user settings and history, never the smoke test's state.
            if fm.fileExists(atPath: volume.path) { try fm.removeItem(at: volume) }
            let previous = directory(kind).appendingPathComponent("Volume")
            if fm.fileExists(atPath: previous.path) { try fm.copyItem(at: previous, to: volume) }
        }
        try tag.write(to: stage.appendingPathComponent(".version"), atomically: true, encoding: .utf8)
        try Task.checkCancellation()
        let target = directory(kind)
        if fm.fileExists(atPath: target.path) {
            guard renamex_np(stage.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } else {
            try fm.moveItem(at: stage, to: target)
        }
        versions[kind] = tag
        status = "\(kind.label) \(tag) 就绪"
    }

    private func installFFmpeg(package: String, in stage: URL) async throws -> String {
        struct Package: Decodable {
            struct Dist: Decodable {
                let tarball: URL
                let integrity: String
            }
            let version: String
            let license: String
            let dist: Dist
        }
        let base = "https://registry.npmjs.org/\(package)/"
        let (data, response) = try await session.data(from: URL(string: base + "latest")!)
        try check(response)
        let info = try JSONDecoder().decode(Package.self, from: data)
        guard info.license == "LGPL-2.1-or-later", info.dist.tarball.absoluteString.hasPrefix(base + "-/"),
              info.dist.integrity.hasPrefix("sha512-") else { throw EngineError("FFmpeg 发布信息异常") }
        let (file, download) = try await session.download(from: info.dist.tarball)
        defer { try? fm.removeItem(at: file) }
        try check(download)
        try await Self.verify(file, expected: info.dist.integrity)
        let result = try await runProcess(executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-xzf", file.path, "-C", stage.path, "--strip-components", "1"])
        guard result.code == 0 else { throw EngineError("FFmpeg 解压失败") }
        return info.version
    }

    private func check(_ response: URLResponse) throws {
        if rateLimited(response) {
            throw EngineError("GitHub 请求已达上限，请稍后重试")
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw EngineError("引擎下载失败 \(response.url?.host ?? "") HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
    }

    nonisolated static func verify(_ file: URL, expected: String) async throws {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        if expected.hasPrefix("sha512-") {
            guard "sha512-" + Data(SHA512.hash(data: data)).base64EncodedString() == expected else {
                throw EngineError("FFmpeg SHA-512 校验失败")
            }
            return
        }
        let hash = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
        guard "sha256:" + hash == expected else { throw EngineError("引擎 SHA-256 校验失败") }
    }
}
