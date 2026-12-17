import CryptoKit
import Foundation

@main
struct AppUpdateCheck {
    private static func fixture(version: String = "1.10.0", digest: String = "sha256:" + String(repeating: "a", count: 64),
                                size: Int = 4, uploader: Int = 43163310, pre: Bool = false, ext: String = "dmg") -> Data {
        Data("""
        {"tag_name":"v\(version)","author":{"id":43163310},"prerelease":\(pre),"draft":false,
         "assets":[{"id":12345,"name":"Ingest-\(version).\(ext)","size":\(size),"digest":"\(digest)","uploader":{"id":\(uploader)}}]}
        """.utf8)
    }

    private static func reject(_ operation: () throws -> Void) {
        do { try operation(); fatalError("未拒绝异常更新") } catch {}
    }

    @MainActor static func main() async throws {
        let same = try AppUpdate.available(in: fixture(ext: "zip"), current: "1.10.0")
        let older = try AppUpdate.available(in: fixture(), current: "2.0.0")
        let newer = try AppUpdate.available(in: fixture(), current: "1.9.9")
        precondition(same == nil && older == nil && newer?.filename == "Ingest-1.10.0.dmg")
        for bad in [fixture(version: "../../"), fixture(version: "2.0.0-beta"), fixture(pre: true),
                    fixture(uploader: 12), fixture(digest: "sha256:bad"), fixture(ext: "zip")] {
            reject { _ = try AppUpdate.available(in: bad, current: "1.0.0") }
        }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = root.appendingPathComponent("Ingest.app")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let previous = try AppUpdate.identity(of: target)
        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        let badImage = root.appendingPathComponent("mismatch")
        try Data().write(to: badImage)
        let output = try FileHandle(forWritingTo: badImage)
        let binary = try await runProcess(executable: URL(fileURLWithPath: "/usr/bin/printf"),
                                          arguments: [#"\377\000AB"#], outputFile: output)
        try output.close()
        let content = try Data(contentsOf: badImage)
        precondition(binary.code == 0 && binary.stdout.isEmpty && content == Data([255, 0, 65, 66]))
        reject { try newer!.verify(badImage) }

        let candidate: URL
        if CommandLine.arguments.count > 1 {
            let image = URL(fileURLWithPath: CommandLine.arguments[1])
            let data = try Data(contentsOf: image)
            let digest = "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let version = image.deletingPathExtension().lastPathComponent.dropFirst("Ingest-".count)
            let release = fixture(version: String(version), digest: digest, size: data.count)
            let update = try AppUpdate.available(in: release, current: "0.0.0")!
            candidate = try await update.prepare(image: image, in: stage, currentBuild: 0)
            reject { try update.validate(candidate, currentBuild: Int.max) }
            reject { try newer!.validate(candidate, currentBuild: 0) }
            print("DMG 摘要、只读挂载、版本、Build 和应用校验通过")
        } else {
            candidate = stage.appendingPathComponent("Ingest.app")
            try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
        }
        let next = try AppUpdate.identity(of: candidate)
        do {
            try await AppUpdate.replace(target, expected: next, with: candidate) { _ in fatalError("目标已更换") }
            fatalError("未阻止覆盖其他应用")
        } catch let error as EngineError { precondition(error.localizedDescription.contains("位置")) }
        do {
            try await AppUpdate.replace(target, expected: previous, with: candidate) { url in
                let installed = try AppUpdate.identity(of: url)
                precondition(installed == next)
                throw CocoaError(.executableLoad)
            }
            fatalError("启动失败未还原")
        } catch let error as EngineError { precondition(error.localizedDescription.contains("已恢复")) }
        let restored = try AppUpdate.identity(of: target)
        precondition(restored == previous)
        try await AppUpdate.replace(target, expected: previous, with: candidate) { _ in }
        let installed = try AppUpdate.identity(of: target)
        precondition(installed == next)
        try fm.removeItem(at: stage)
        try fm.removeItem(at: root)
        print("更新版本比较、来源、校验失败、目标保护、交换和启动失败还原通过")
    }
}
