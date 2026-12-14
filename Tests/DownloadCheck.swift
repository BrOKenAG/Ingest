import Foundation

// Compile separately from HDGet.app. Only isolated engine and output directories are accepted.
@main
struct DownloadCheck {
    @MainActor static func main() async throws {
        let arguments = CommandLine.arguments
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let output = root.appendingPathComponent("output")
        let manager = EngineManager(root: root.appendingPathComponent("Engines"))
        let settings = AppSettings.shared
        precondition(settings.downloadDirectory.path == output.path)
        precondition(settings.douyinCookie.isEmpty && settings.xhsCookie.isEmpty)
        let queue = DownloadCoordinator(engines: manager, settings: settings)
        let source = arguments[2]
        precondition(LinkParser.extractURLs(from: "[\(source)](\(source))") == [source])
        queue.enqueue(text: source, quality: .highest)
        guard let id = queue.tasks.first?.id else { throw EngineError("未创建任务") }
        try await Task.sleep(nanoseconds: 500_000_000)
        queue.cancel(id)
        while queue.busy { try await Task.sleep(nanoseconds: 100_000_000) }
        precondition(queue.tasks.first?.state == .failed("已取消"))
        let contents = try FileManager.default.contentsOfDirectory(atPath: output.path)
        precondition(contents.isEmpty)
        queue.retry(id, quality: .highest)
        while queue.tasks.first?.state == .queued || queue.busy {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard queue.tasks.first?.state == .done, let file = queue.tasks.first?.fileURL else {
            throw EngineError(queue.lastMessage)
        }
        print(file.path)
    }
}
