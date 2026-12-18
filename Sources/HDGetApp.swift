import AppKit
import SwiftUI

@main
struct HDGetApp: App {
    @StateObject private var coordinator = DownloadCoordinator(engines: .shared, settings: .shared)
    @StateObject private var settings = AppSettings.shared
    @StateObject private var updater = AppUpdater()
    @StateObject private var engines = EngineManager.shared
    @StateObject private var router = SettingsRouter()

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environmentObject(coordinator)
                .environmentObject(settings)
                .environmentObject(engines)
                .environmentObject(updater)
                .environmentObject(router)
                .disabled(updater.restarting)
                .onAppear { updater.check(coordinator, engines: engines, automatic: true) }
                .frame(minWidth: 520, idealWidth: 620, maxWidth: 900)
        }
        .defaultSize(width: 620, height: 400)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { updater.check(coordinator, engines: engines) }
                    .disabled(updater.busy)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(coordinator)
                .environmentObject(settings)
                .environmentObject(engines)
                .environmentObject(updater)
                .environmentObject(router)
                .disabled(updater.restarting)
        }

        MenuBarExtra {
            MenuBarPopover()
                .environmentObject(coordinator)
                .environmentObject(settings)
                .environmentObject(engines)
                .environmentObject(updater)
                .disabled(updater.restarting)
        } label: {
            MenuBarLabel()
                .environmentObject(coordinator)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarLabel: View {
    @EnvironmentObject private var coordinator: DownloadCoordinator

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: StatusBarIcon.shared)
            if coordinator.busy {
                Text("\(Int((coordinator.progressFraction * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
        }
    }
}

private enum StatusBarIcon {
    static let shared: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let leftEye = NSBezierPath(ovalIn: NSRect(x: 1.0, y: 4.5, width: 6.8, height: 6.2))
            leftEye.lineWidth = 1.45
            leftEye.stroke()
            NSBezierPath(ovalIn: NSRect(x: 2.9, y: 6.7, width: 2.0, height: 2.0)).fill()

            let rightEye = NSBezierPath(ovalIn: NSRect(x: 10.2, y: 4.5, width: 6.8, height: 6.2))
            rightEye.lineWidth = 1.45
            rightEye.stroke()
            NSBezierPath(ovalIn: NSRect(x: 13.1, y: 6.7, width: 2.0, height: 2.0)).fill()

            let mouth = NSBezierPath()
            mouth.move(to: NSPoint(x: 7.7, y: 13.0))
            mouth.curve(to: NSPoint(x: 10.3, y: 13.0),
                        controlPoint1: NSPoint(x: 8.5, y: 14.0),
                        controlPoint2: NSPoint(x: 9.5, y: 14.0))
            mouth.lineWidth = 1.35
            mouth.lineCapStyle = .round
            mouth.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

private struct MenuBarPopover: View {
    @EnvironmentObject private var coordinator: DownloadCoordinator
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var engines: EngineManager
    @Environment(\.openWindow) private var openWindow
    @State private var links: [String] = []

    private var newLinks: [String] {
        links.filter { !coordinator.hasActiveOrDoneTask(for: $0) }
    }

    private var alreadyQueued: Bool {
        !links.isEmpty && newLinks.isEmpty
    }

    private var canEnqueue: Bool {
        (coordinator.busy || engines.busy == nil) && !newLinks.isEmpty
    }

    private var actionTitle: String {
        if alreadyQueued { return "已在队列中" }
        return coordinator.busy ? "加入队列" : "快捷下载"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    openDownloadDirectory()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(IngestTheme.inkSecondary)
                        Text(settings.downloadDirectory.lastPathComponent)
                            .font(.system(size: 11))
                            .foregroundStyle(IngestTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("打开下载位置：\(settings.downloadDirectory.path)")

                Spacer(minLength: 8)

                Button {
                    showMainWindow()
                } label: {
                    HStack(spacing: 3) {
                        Text("打开主窗口")
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 9, weight: .medium))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(IngestTheme.inkSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            IngestRule()

            VStack(alignment: .leading, spacing: 10) {
                if let first = links.first {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            PlatformCodeBadge(platform: LinkParser.platform(for: first))
                            Text(links.count > 1 ? "共 \(links.count) 条链接" : "剪贴板")
                                .font(.system(size: 10))
                                .foregroundStyle(IngestTheme.inkMuted)
                        }
                        Text(LinkParser.platform(for: first).isDrive ? first.components(separatedBy: "?")[0] : first)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(IngestTheme.ink)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(IngestTheme.surface, in: RoundedRectangle(cornerRadius: IngestTheme.radius))
                    .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(IngestTheme.line, lineWidth: 1))
                } else {
                    Text("剪贴板中未检测到链接")
                        .font(.system(size: 12))
                        .foregroundStyle(IngestTheme.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }

                Button {
                    guard canEnqueue else { return }
                    coordinator.enqueue(text: newLinks.joined(separator: "\n"), quality: .highest)
                } label: {
                    Text(actionTitle)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(IngestButtonStyle(prominent: true, height: 34, horizontalPadding: 12, fontSize: 12))
                .disabled(!canEnqueue)

                if !coordinator.tasks.isEmpty {
                    IngestRule()
                    let done = coordinator.tasks.filter { $0.state == .done }.count
                    VStack(spacing: 6) {
                        HStack {
                            Text(coordinator.queueStatus)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(IngestTheme.inkSecondary)
                            Spacer()
                            Text("\(done) / \(coordinator.tasks.count) · \(Int((coordinator.progressFraction * 100).rounded()))%")
                                .font(.system(size: 10, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(IngestTheme.inkSecondary)
                        }
                        .font(.system(size: 10))
                        let hasFailed = coordinator.tasks.contains {
                            if case .failed = $0.state { return true }
                            return false
                        }
                        IngestMatrix(
                            mode: coordinator.busy ? .downloading : (hasFailed ? .failed : .done),
                            fraction: coordinator.progressFraction,
                            failedFraction: Double(coordinator.tasks.filter {
                                if case .failed = $0.state { return true }
                                return false
                            }.count) / Double(coordinator.tasks.count),
                            barHeight: 10,
                            count: 18,
                            showRuler: false
                        )
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 272)
        .background(IngestTheme.canvas)
        .onAppear(perform: refreshClipboard)
    }

    private func refreshClipboard() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        links = LinkParser.extractURLs(from: text)
    }

    private func openDownloadDirectory() {
        try? FileManager.default.createDirectory(at: settings.downloadDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(settings.downloadDirectory)
    }

    private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: {
            $0.canBecomeMain && !String(describing: type(of: $0)).contains("MenuBarExtra")
        }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}
