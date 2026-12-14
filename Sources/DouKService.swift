import AppKit

@MainActor
enum DouKService {
    static func download(engine: URL, source: String, cookie: String, folder: URL) async throws {
        let fm = FileManager.default
        let base = engine.deletingLastPathComponent()
        let version = try String(contentsOf: base.appendingPathComponent(".version"), encoding: .utf8)
        let key = "DouKDisclaimer-" + version
        if !UserDefaults.standard.bool(forKey: key) {
            let alert = NSAlert()
            alert.messageText = "请先阅读 DouK-Downloader 免责声明"
            alert.informativeText = "仅下载获授权的内容。使用前需阅读并同意上游声明。"
            alert.addButton(withTitle: "查看声明")
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "已阅读并同意")
            let answer = alert.runModal()
            if answer == .alertFirstButtonReturn,
               let url = URL(string: "https://github.com/JoeanAmier/TikTokDownloader/blob/\(version)/src/custom/internal.py#L24-L45") {
                NSWorkspace.shared.open(url)
            }
            guard answer == .alertThirdButtonReturn else { throw CancellationError() }
            UserDefaults.standard.set(true, forKey: key)
        }
        // DouK stores its settings and download history next to the executable.
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let volume = work.appendingPathComponent("Volume")
        try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer {
            do { try fm.removeItem(at: work) }
            catch { NSLog("无法清理抖音临时配置 %@", error.localizedDescription) }
        }
        try fm.createDirectory(at: volume, withIntermediateDirectories: false)
        for item in try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
            where item.lastPathComponent != "Volume" {
            let target = work.appendingPathComponent(item.lastPathComponent)
            if item.lastPathComponent == engine.lastPathComponent {
                try fm.copyItem(at: item, to: target)
            } else {
                try fm.createSymbolicLink(at: target, withDestinationURL: item)
            }
        }
        let config: [String: Any] = [
            "root": folder.path, "folder_name": "HDGet", "cookie": cookie,
            "run_command": "5 2 1", "original_quality": true, "tiktok_platform": false, "max_retry": 1
        ]
        try JSONSerialization.data(withJSONObject: config).write(to: volume.appendingPathComponent("settings.json"))
        let result = try await runProcess(executable: work.appendingPathComponent(engine.lastPathComponent),
                                          arguments: [], currentDirectory: work, input: "1\nYES\n\(source)\nQ\nQ\n")
        if result.stdout.contains("请尝试更新 Cookie") { throw EngineError("抖音未返回作品详情，请更新 Cookie") }
        guard result.code == 0, !result.stdout.contains("下载失败") else { throw EngineError("抖音下载失败") }
    }
}
