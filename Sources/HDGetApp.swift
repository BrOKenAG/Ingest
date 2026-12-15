import AppKit
import SwiftUI

@main
struct HDGetApp: App {
    @StateObject private var coordinator = DownloadCoordinator(engines: .shared, settings: .shared)
    @StateObject private var settings = AppSettings.shared
    @StateObject private var engines = EngineManager.shared

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environmentObject(coordinator)
                .environmentObject(settings)
                .environmentObject(engines)
                .frame(minWidth: 520, idealWidth: 620, maxWidth: 900)
        }
        .defaultSize(width: 620, height: 400)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }

        Settings {
            SettingsView()
                .environmentObject(coordinator)
                .environmentObject(settings)
                .environmentObject(engines)
        }

        MenuBarExtra {
            MenuBarPopover()
                .environmentObject(coordinator)
                .environmentObject(settings)
                .environmentObject(engines)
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
    @State private var clipboardText = ""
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Menu {
                    Picker("画质", selection: $settings.quality) {
                        ForEach(Quality.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(settings.quality.label)
                        .font(.system(size: 11))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.45)))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()

                Spacer()

                Button("打开主窗口") { showMainWindow() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Rectangle().fill(Color.primary.opacity(0.45)).frame(height: 1)

            if let first = links.first {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(LinkParser.platform(for: first).label)
                            .font(.system(size: 11))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.45)))
                        if links.count > 1 {
                            Text("共 \(links.count) 条链接")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(first)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            } else {
                Text("剪贴板中未检测到链接")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }

            Button {
                guard canEnqueue else { return }
                coordinator.enqueue(text: newLinks.joined(separator: "\n"), quality: settings.quality)
            } label: {
                Text(actionTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(
                        Color.primary.opacity(canEnqueue ? 0.82 : 0.22),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canEnqueue)

            if !coordinator.tasks.isEmpty {
                Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
                let done = coordinator.tasks.filter { $0.state == .done }.count
                HStack {
                    Text(coordinator.busy ? "下载中" : "已完成")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(done) / \(coordinator.tasks.count) · \(Int((coordinator.progressFraction * 100).rounded()))%")
                        .monospacedDigit()
                }
                .font(.system(size: 11))
            }
        }
        .padding(14)
        .frame(width: 270)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: refreshClipboard)
    }

    private func refreshClipboard() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        clipboardText = text
        links = LinkParser.extractURLs(from: text)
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
