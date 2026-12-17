import AppKit
import CryptoKit
import Foundation

// The project publishes stable vX.Y.Z tags to a private GitHub repository.
// gh handles authentication. No token enters the app or the downloaded bundle.
struct AppUpdate {
    static let repository = "BrOKenAG/Ingest"
    static let releasesURL = URL(string: "https://github.com/\(repository)/releases/latest")!
    private static let publisherID = 43163310
    let version: String
    let assetID: Int
    let digest: String
    let size: Int
    var filename: String { "Ingest-\(version).dmg" }

    private struct Release: Decodable {
        struct Account: Decodable { let id: Int }
        struct Asset: Decodable {
            let id: Int
            let name: String
            let size: Int
            let digest: String?
            let uploader: Account
        }
        let author: Account
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private static func components(_ version: String) throws -> [Int] {
        let numbers = version.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == version else {
            throw EngineError("版本号格式异常")
        }
        return numbers
    }

    static func available(in data: Data, current: String) throws -> AppUpdate? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, release.author.id == publisherID,
              release.tag_name.first == "v" else { throw EngineError("无法确认正式版发布者或标签") }
        let latest = String(release.tag_name.dropFirst())
        guard try components(current).lexicographicallyPrecedes(components(latest)) else { return nil }
        guard let asset = release.assets.first(where: { $0.name == "Ingest-\(latest).dmg" }),
              asset.id > 0, asset.size > 0, asset.uploader.id == publisherID,
              let digest = asset.digest, digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
            throw EngineError("未找到可校验的 Ingest \(latest) 安装包")
        }
        return AppUpdate(version: latest, assetID: asset.id, digest: digest, size: asset.size)
    }

    private static func github(_ endpoint: String, output: FileHandle? = nil) async throws -> String {
        guard let path = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile) else {
            throw EngineError("私有更新需要 GitHub CLI。请安装 gh 并登录有仓库访问权限的账号。")
        }
        var arguments = ["api", "--hostname", "github.com", "repos/\(repository)/releases/" + endpoint]
        if output != nil { arguments += ["-H", "Accept: application/octet-stream"] }
        for attempt in 0...2 {
            if attempt > 0 {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                try output?.truncate(atOffset: 0)
                try output?.seek(toOffset: 0)
            }
            let result = try await runProcess(executable: URL(fileURLWithPath: path), arguments: arguments, outputFile: output)
            if result.code == 0 { return result.stdout }
            if result.stderr.contains("timeout") || result.stderr.contains("connection reset") { continue }
            if result.code == 4 || ["gh auth login", "HTTP 401", "HTTP 403", "HTTP 404"].contains(where: result.stderr.contains) {
                throw EngineError("无法访问私有发布页。请用 gh auth login 登录有 Ingest 仓库权限的账号。")
            }
            throw EngineError("获取 GitHub 更新失败，请检查网络后重试。")
        }
        throw EngineError("连接 GitHub 超时，请稍后重试。")
    }

    static func check(current: String) async throws -> AppUpdate? {
        let json = try await github("latest")
        return try available(in: Data(json.utf8), current: current)
    }

    func download(in folder: URL) async throws -> URL {
        let image = folder.appendingPathComponent(filename)
        try Data().write(to: image, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: image)
        defer { try? output.close() }
        _ = try await Self.github("assets/\(assetID)", output: output)
        return image
    }

    func verify(_ image: URL) throws {
        let data = try Data(contentsOf: image, options: .mappedIfSafe)
        guard data.count == size, "sha256:" + SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
        else { throw EngineError("安装包 SHA-256 校验失败") }
    }

    func prepare(image: URL, in folder: URL, currentBuild: Int) async throws -> URL {
        try verify(image)
        let fm = FileManager.default
        let mount = folder.appendingPathComponent("Volume")
        let candidate = folder.resolvingSymlinksInPath().appendingPathComponent("Ingest.app")
        try fm.createDirectory(at: mount, withIntermediateDirectories: false)
        let tool = URL(fileURLWithPath: "/usr/bin/hdiutil")
        let attach = try await runProcess(executable: tool, arguments: [
            "attach", "-readonly", "-nobrowse", "-mountpoint", mount.path, image.path
        ])
        guard attach.code == 0 else { throw EngineError("无法打开更新磁盘映像") }
        let copy = Result { try fm.copyItem(at: mount.appendingPathComponent("Ingest.app"), to: candidate) }
        let detach = try await runProcess(executable: tool, arguments: ["detach", mount.path])
        guard detach.code == 0 else { throw RetainedFiles(message: "无法卸载更新磁盘映像，请在访达中推出 " + mount.path) }
        try copy.get()
        try validate(candidate, currentBuild: currentBuild)
        return candidate
    }

    func validate(_ app: URL, currentBuild: Int) throws {
        let executable = app.appendingPathComponent("Contents/MacOS/Ingest")
        let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "dev.rickyo.HDGet",
              info["CFBundleExecutable"] as? String == "Ingest",
              info["CFBundleShortVersionString"] as? String == version,
              let value = info["CFBundleVersion"] as? String, let build = Int(value), build > currentBuild,
              FileManager.default.isExecutableFile(atPath: executable.path),
              executable.resolvingSymlinksInPath() == executable.standardizedFileURL,
              let minimum = info["LSMinimumSystemVersion"] as? String,
              try Self.supportsOS(minimum) else {
            throw EngineError("更新包与当前应用、系统或版本不匹配")
        }
    }

    private static func supportsOS(_ minimum: String) throws -> Bool {
        let numbers = try components(minimum.split(separator: ".").count == 2 ? minimum + ".0" : minimum)
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: numbers[0], minorVersion: numbers[1], patchVersion: numbers[2]))
    }

    struct RetainedFiles: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // URL resource values may remain cached after renamex_np.
    static func identity(of app: URL) throws -> UInt64 {
        var info = stat()
        guard lstat(app.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw EngineError("无法确认已安装的应用")
        }
        return info.st_ino
    }

    // Keep the old bundle in the staging directory until Launch Services has opened the new one.
    @MainActor static func replace(_ app: URL, expected: UInt64, with candidate: URL,
                                   launch: (URL) async throws -> Void) async throws {
        func swap() throws {
            guard renamex_np(candidate.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        guard try identity(of: app) == expected else { throw EngineError("安装位置已改变，请重新启动后检查更新。") }
        try swap()
        do { try await launch(app) }
        catch {
            do { try swap() }
            catch { throw RetainedFiles(message: "还原失败，上一版保留在 " + candidate.path) }
            throw EngineError("新版无法启动，已恢复原版本。")
        }
    }
}

@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published private(set) var restarting = false
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    private var checkedAtLaunch = false

    func check(_ queue: DownloadCoordinator, engines: EngineManager, automatic: Bool = false) {
        guard !busy else { return }
        if automatic {
            guard !checkedAtLaunch, UserDefaults.standard.bool(forKey: "checkUpdatesAtLaunch") else { return }
            checkedAtLaunch = true
        }
        busy = true
        status = "正在检查更新…"
        Task {
            defer { busy = false }
            var showErrors = !automatic
            do {
                guard let update = try await AppUpdate.check(current: version) else {
                    status = "已是最新版本"
                    if !automatic { alert("Ingest \(version) 已是最新版本") }
                    return
                }
                status = "发现新版本 \(update.version)"
                guard alert(status, "将从 \(AppUpdate.repository) 下载 DMG 并校验。此版本未使用开发者证书签名。", action: "下载更新") else { return }
                showErrors = true
                if try await install(update, queue: queue, engines: engines) { NSApp.terminate(nil) }
            } catch {
                status = error.localizedDescription
                if showErrors {
                    if alert("更新失败", status, action: "查看发布页") {
                        NSWorkspace.shared.open(AppUpdate.releasesURL)
                    }
                }
            }
        }
    }

    private func install(_ update: AppUpdate, queue: DownloadCoordinator, engines: EngineManager) async throws -> Bool {
        let target = Bundle.main.bundleURL
        let fm = FileManager.default
        guard let currentBuild = Int(build), target.lastPathComponent == "Ingest.app",
              fm.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            throw EngineError("当前位置无法替换应用，请从发布页下载并安装。")
        }
        let expected = try AppUpdate.identity(of: target)
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        var retainFiles = false
        defer {
            if !retainFiles {
                do { try fm.removeItem(at: work) }
                catch { NSLog("无法清理更新目录 %@", error.localizedDescription) }
            }
        }
        do {
            status = "正在下载 Ingest \(update.version)…"
            let image = try await update.download(in: work)
            status = "正在校验安装包…"
            let app = try await update.prepare(image: image, in: work, currentBuild: currentBuild)
            guard !queue.busy, engines.busy == nil, !queue.tasks.contains(where: { $0.state == .queued }) else {
                throw EngineError("下载或引擎安装正在进行，请结束后再更新。")
            }
            status = "Ingest \(update.version) 已通过校验"
            guard alert(status, "重新启动会清空当前任务列表，已保存的文件和设置将保留。", action: "安装并重新启动") else {
                status = "已取消安装"
                return false
            }
            restarting = true
            defer { restarting = false }
            try await AppUpdate.replace(target, expected: expected, with: app) { url in
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            return true
        } catch let failure as AppUpdate.RetainedFiles {
            retainFiles = true
            throw failure
        }
    }

    @discardableResult
    private func alert(_ title: String, _ detail: String = "", action: String? = nil) -> Bool {
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = detail
        dialog.addButton(withTitle: action ?? "好")
        if action != nil { dialog.addButton(withTitle: "取消") }
        return dialog.runModal() == .alertFirstButtonReturn
    }
}
