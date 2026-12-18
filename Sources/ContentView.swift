import AppKit
import SwiftUI

// MARK: - Main Window

struct ContentView: View {
    @EnvironmentObject private var coordinator: DownloadCoordinator
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var updater: AppUpdater
    @EnvironmentObject private var engines: EngineManager
    @EnvironmentObject private var router: SettingsRouter
    @State private var input = ""
    @State private var showLog = false
    @FocusState private var inputFocused: Bool

    private var canSubmit: Bool {
        (coordinator.busy || engines.busy == nil)
            && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var enginesReady: Bool {
        engines.versions.count >= EngineKind.allCases.count
    }

    private var hasCompleted: Bool {
        coordinator.tasks.contains { $0.state == .done }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleBar
            IngestRule()
            instrumentBody
        }
        .background(IngestTheme.canvas)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowChromeConfigurator(title: "Ingest"))
        .background(SettingsOpenerBridge(router: router))
        .onAppear { inputFocused = true }
        .sheet(isPresented: $showLog) { DiagnosticSheet() }
    }

    // MARK: Title Bar (Traffic-light aligned, 42pt)

    private var titleBar: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    openDownloadDirectory()
                } label: {
                    Label("在访达中打开", systemImage: "arrow.up.forward.square")
                }
                Button {
                    settings.chooseDownloadDirectory()
                } label: {
                    Label("更改下载位置…", systemImage: "folder.badge.gearshape")
                }
                .disabled(coordinator.busy)
                Divider()
                Text((settings.downloadDirectory.path as NSString).abbreviatingWithTildeInPath)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(IngestTheme.inkSecondary)
                    Text(settings.downloadDirectory.lastPathComponent)
                        .font(.system(size: 12))
                        .foregroundStyle(IngestTheme.ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(IngestTheme.inkMuted)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(IngestTheme.surface, in: RoundedRectangle(cornerRadius: IngestTheme.radius))
                .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(IngestTheme.line, lineWidth: 1))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(settings.downloadDirectory.path)

            Spacer(minLength: 12)

            Button { showLog = true } label: {
                Text("v\(updater.version) (\(updater.build))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(IngestTheme.inkSecondary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .help("查看诊断日志")
            engineIndicator

            Menu {
                SettingsMenuItem()
                Button("诊断日志…") { showLog = true }
                Button("检查更新…") { updater.check(coordinator, engines: engines) }
                    .disabled(updater.busy)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IngestTheme.inkSecondary)
                    .frame(width: 26, height: 26)
                    .background(IngestTheme.surface, in: RoundedRectangle(cornerRadius: IngestTheme.radius))
                    .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(IngestTheme.line, lineWidth: 1))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("应用菜单")
        }
        .padding(.leading, 80)
        .padding(.trailing, 16)
        .frame(height: 40)
    }

    private var engineIndicator: some View {
        let installed = engines.versions.count
        let total = EngineKind.allCases.count
        return Button {
            router.open(.engines)
        } label: {
            if enginesReady {
                HStack(spacing: 5) {
                    IngestDot(color: IngestTheme.signalOk, size: 5)
                    Text("\(installed)/\(total)")
                        .font(.system(size: 11, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(IngestTheme.inkMuted)
                }
                .padding(.horizontal, 6)
                .frame(height: 26)
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                    Text("引擎 \(installed)/\(total)")
                        .font(.system(size: 11, design: .monospaced))
                        .monospacedDigit()
                }
                .foregroundStyle(IngestTheme.signalWarn)
                .padding(.horizontal, 7)
                .frame(height: 24)
                .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(IngestTheme.signalWarn, lineWidth: 1))
            }
        }
        .buttonStyle(.plain)
        .help(enginesReady ? "下载引擎已就绪（点击查看）" : "缺少下载引擎（点击安装）")
    }

    // MARK: Instrument Body

    private var instrumentBody: some View {
        let readout = currentReadout
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(readout.value)
                    .font(.system(size: 48, weight: .regular))
                    .tracking(-1.2)
                    .monospacedDigit()
                    .foregroundStyle(readout.valueColor)
                    .lineLimit(1)
                    .offset(y: readout.value == "—" ? 4 : 0)

                HStack(spacing: 6) {
                    IngestDot(color: readout.dotColor, size: 6)
                    Text(readout.label)
                        .font(.system(size: 13))
                        .foregroundStyle(readout.labelColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .alignmentGuide(.firstTextBaseline) { d in d[.firstTextBaseline] }

                Spacer(minLength: 8)

                if !readout.trailing.isEmpty {
                    Text(readout.trailing)
                        .font(.system(size: 11, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(IngestTheme.inkMuted)
                        .lineLimit(1)
                }
            }

            IngestMatrix(
                mode: readout.matrixMode,
                fraction: readout.fraction,
                failedFraction: readout.failedFraction,
                barHeight: 42,
                showRuler: true
            )
            .padding(.top, 14)

            if let activity = activityLine {
                Text(activity)
                    .font(.system(size: 11))
                    .foregroundStyle(IngestTheme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(activity)
                    .padding(.top, 10)
            }

            inputBar
                .padding(.top, activityLine == nil ? 16 : 12)

            if !coordinator.tasks.isEmpty {
                queueSection
                    .padding(.top, 16)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 20)
    }

    // MARK: Readout State

    private struct Readout {
        let value: String
        let valueColor: Color
        let dotColor: Color
        let label: String
        let labelColor: Color
        let trailing: String
        let matrixMode: IngestMatrix.Mode
        let fraction: Double
        let failedFraction: Double
    }

    private var currentReadout: Readout {
        let tasks = coordinator.tasks
        if tasks.isEmpty {
            if let busyEngine = engines.busy {
                return Readout(
                    value: "—",
                    valueColor: IngestTheme.inkSecondary,
                    dotColor: IngestTheme.signalActive,
                    label: "正在安装 \(busyEngine.label)",
                    labelColor: IngestTheme.inkSecondary,
                    trailing: "\(engines.versions.count)/\(EngineKind.allCases.count)",
                    matrixMode: .parsing,
                    fraction: 0,
                    failedFraction: 0
                )
            }
            if !enginesReady {
                let missing = EngineKind.allCases.first { engines.versions[$0] == nil }
                return Readout(
                    value: "0",
                    valueColor: IngestTheme.inkSecondary,
                    dotColor: IngestTheme.signalWarn,
                    label: missing.map { "缺少 \($0.shortLabel)" } ?? "缺少引擎",
                    labelColor: IngestTheme.signalWarn,
                    trailing: "需先安装引擎",
                    matrixMode: .engineMissing(
                        installed: engines.versions.count,
                        total: EngineKind.allCases.count
                    ),
                    fraction: 0,
                    failedFraction: 0
                )
            }
            return Readout(
                value: "0",
                valueColor: IngestTheme.ink,
                dotColor: IngestTheme.inkMuted,
                label: "队列空闲",
                labelColor: IngestTheme.inkSecondary,
                trailing: "粘贴链接开始",
                matrixMode: .idle,
                fraction: 0,
                failedFraction: 0
            )
        }

        let total = tasks.count
        let done = tasks.filter { $0.state == .done }.count
        let failed = tasks.filter { if case .failed = $0.state { return true }; return false }.count
        let fraction = coordinator.progressFraction
        let failedFraction = Double(failed) / Double(total)
        let pct = Int((fraction * 100).rounded())
        let runningValues: [Double] = tasks.compactMap {
            if case .running(let v) = $0.state { return v }
            return nil
        }

        if coordinator.busy {
            let isParsing = !runningValues.isEmpty
                && runningValues.allSatisfy { $0 <= 0 }
                && done == 0
                && failed == 0
            if isParsing {
                return Readout(
                    value: "—",
                    valueColor: IngestTheme.inkSecondary,
                    dotColor: IngestTheme.signalActive,
                    label: coordinator.activity.isEmpty ? "解析链接" : coordinator.activity,
                    labelColor: IngestTheme.inkSecondary,
                    trailing: "\(done) / \(total)",
                    matrixMode: .parsing,
                    fraction: 0,
                    failedFraction: 0
                )
            }
            return Readout(
                value: "\(pct)%",
                valueColor: IngestTheme.ink,
                dotColor: IngestTheme.signalActive,
                label: coordinator.activity.isEmpty ? "下载中" : coordinator.activity,
                labelColor: IngestTheme.inkSecondary,
                trailing: "\(done) / \(total)",
                matrixMode: .downloading,
                fraction: fraction,
                failedFraction: 0
            )
        }

        if failed > 0 {
            return Readout(
                value: "\(pct)%",
                valueColor: IngestTheme.ink,
                dotColor: IngestTheme.signalError,
                label: "\(failed) 项失败",
                labelColor: IngestTheme.signalError,
                trailing: "\(done) / \(total)",
                matrixMode: .failed,
                fraction: fraction,
                failedFraction: failedFraction
            )
        }

        return Readout(
            value: "100%",
            valueColor: IngestTheme.ink,
            dotColor: IngestTheme.signalOk,
            label: "已完成",
            labelColor: IngestTheme.inkSecondary,
            trailing: "\(done) / \(total)",
            matrixMode: .done,
            fraction: 1,
            failedFraction: 0
        )
    }

    private var activityLine: String? {
        if engines.busy != nil && !engines.status.isEmpty { return engines.status }
        if coordinator.busy,
           let task = coordinator.tasks.first(where: { if case .running = $0.state { return true }; return false }) {
            let prefix = coordinator.activity.isEmpty ? "正在下载" : coordinator.activity
            return "\(prefix) \(task.title)"
        }
        if updater.busy && !updater.status.isEmpty { return updater.status }
        return coordinator.lastMessage.isEmpty ? nil : coordinator.lastMessage
    }

    // MARK: Input Bar

    private var inputBar: some View {
        let isMissingAction = coordinator.tasks.isEmpty && !enginesReady && engines.busy == nil
        let hasText = !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(
                "",
                text: $input,
                prompt: Text("粘贴链接、BV 号或分享文案").foregroundColor(IngestTheme.inkMuted),
                axis: .vertical
            )
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(IngestTheme.ink)
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit(submit)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 40)
                .background(IngestTheme.surface, in: RoundedRectangle(cornerRadius: IngestTheme.radius))
                .overlay(
                    RoundedRectangle(cornerRadius: IngestTheme.radius)
                        .strokeBorder(inputFocused || hasText ? IngestTheme.lineStrong : IngestTheme.line, lineWidth: 1)
                )

            if isMissingAction {
                Button("安装引擎") { router.open(.engines) }
                    .buttonStyle(IngestButtonStyle(prominent: true, height: 40, horizontalPadding: 18))
            } else {
                Button(coordinator.busy ? "加入队列" : "下载", action: submit)
                    .buttonStyle(IngestButtonStyle(prominent: true, height: 40, horizontalPadding: 18))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
    }

    // MARK: Queue Section

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("队列 · \(coordinator.tasks.count)")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(IngestTheme.inkSecondary)

                Spacer()

                Button("清除已完成") { coordinator.clearCompleted() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(hasCompleted ? IngestTheme.inkSecondary : IngestTheme.inkMuted)
                    .disabled(!hasCompleted)

                Rectangle()
                    .fill(IngestTheme.line)
                    .frame(width: 1, height: 10)

                Button("清空队列") { coordinator.clearAll() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(IngestTheme.inkSecondary)
            }
            .padding(.horizontal, 2)

            ScrollView {
                LazyVStack(spacing: 0) {
                    let tasks = coordinator.tasks
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                        TaskRow(task: task, quality: .highest)
                        if index < tasks.count - 1 {
                            IngestRule()
                        }
                    }
                }
            }
            .frame(height: min(CGFloat(coordinator.tasks.count) * 39 - 1, 194))
            .background(IngestTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: IngestTheme.radius))
            .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(IngestTheme.line, lineWidth: 1))
        }
    }

    // MARK: Actions

    private func submit() {
        guard canSubmit else { return }
        coordinator.enqueue(text: input, quality: .highest)
        input = ""
        inputFocused = true
    }

    private func openDownloadDirectory() {
        try? FileManager.default.createDirectory(at: settings.downloadDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(settings.downloadDirectory)
    }
}

// MARK: - Task Row

private struct TaskRow: View {
    @EnvironmentObject private var coordinator: DownloadCoordinator
    let task: DownloadTask
    let quality: Quality

    var body: some View {
        HStack(spacing: 10) {
            PlatformCodeBadge(platform: task.platform)
            Text(task.title)
                .font(.system(size: 12))
                .foregroundStyle(IngestTheme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            status
            action
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(IngestTheme.surface)
        .contentShape(Rectangle())
        .contextMenu { menu }
    }

    @ViewBuilder
    private var status: some View {
        switch task.state {
        case .queued:
            Text("等待")
                .font(.system(size: 11))
                .foregroundStyle(IngestTheme.inkMuted)
        case .running(let value):
            if value > 0 {
                Text("\(Int(value * 100))%")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(IngestTheme.ink)
            } else {
                Text("解析中")
                    .font(.system(size: 11))
                    .foregroundStyle(IngestTheme.signalActive)
            }
        case .done:
            Text("完成")
                .font(.system(size: 11))
                .foregroundStyle(IngestTheme.signalOk)
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(IngestTheme.signalError)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(message)
                .frame(maxWidth: 200, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var action: some View {
        HStack(spacing: 8) {
            switch task.state {
            case .done:
                if let url = task.fileURL {
                    Button { reveal(url) } label: {
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(IngestTheme.inkSecondary)
                    }
                    .help("在访达中显示")
                }
                Button { coordinator.remove(task.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(IngestTheme.inkMuted)
                }
                .help("删除")
            case .failed:
                Button { coordinator.retry(task.id, quality: quality) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(IngestTheme.ink)
                }
                .help("重试")
                Button { coordinator.remove(task.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(IngestTheme.inkMuted)
                }
                .help("删除")
            case .queued:
                Button { coordinator.remove(task.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(IngestTheme.inkMuted)
                }
                .help("从队列删除")
            case .running:
                Button { coordinator.cancel(task.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(IngestTheme.inkMuted)
                }
                .help("取消")
            }
        }
    }

    @ViewBuilder
    private var menu: some View {
        switch task.state {
        case .done:
            if let url = task.fileURL { Button("在访达中显示") { reveal(url) } }
        case .failed:
            Button("重试") { coordinator.retry(task.id, quality: quality) }
        case .queued, .running:
            Button("取消") { coordinator.cancel(task.id) }
        }
        Divider()
        Button("删除", role: .destructive) { coordinator.remove(task.id) }
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

private struct SettingsMenuItem: View {
    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink { Text("设置…") }
                .keyboardShortcut(",")
        } else {
            Button("设置…") {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            .keyboardShortcut(",")
        }
    }
}

// MARK: - Design System (Minimal Industrial)

enum IngestTheme {
    static let radius: CGFloat = 4
    static let barRadius: CGFloat = 1

    static let nsCanvas = dynamic(light: 0xF4F4F1, dark: 0x161615)
    static let canvas = Color(nsColor: nsCanvas)
    static let surface = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x1F1F1D))
    static let surfaceMuted = Color(nsColor: dynamic(light: 0xE9E9E4, dark: 0x2A2A27))
    static let ink = Color(nsColor: dynamic(light: 0x141413, dark: 0xF2F2EE))
    static let inkSecondary = Color(nsColor: dynamic(light: 0x575752, dark: 0x9E9E96))
    static let inkMuted = Color(nsColor: dynamic(light: 0x8A8A83, dark: 0x64645E))
    static let line = Color(nsColor: dynamic(light: 0xD4D4CE, dark: 0x2E2E2A))
    static let lineStrong = Color(nsColor: dynamic(light: 0x141413, dark: 0xF2F2EE))

    // Low-saturation mineral/industrial signal palette
    static let signalActive = Color(nsColor: dynamic(light: 0xA85838, dark: 0xC47A5A))
    static let signalOk = Color(nsColor: dynamic(light: 0x3D7056, dark: 0x63947A))
    static let signalError = Color(nsColor: dynamic(light: 0x9E423E, dark: 0xBF6A66))
    static let signalWarn = Color(nsColor: dynamic(light: 0x8F6A32, dark: 0xB5935A))

    static let prominentText = Color(nsColor: dynamic(light: 0xFFFFFF, dark: 0x141413))

    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return hex(isDark ? dark : light)
        }
    }

    private static func hex(_ value: UInt32) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }
}

struct IngestRule: View {
    var body: some View {
        Rectangle()
            .fill(IngestTheme.line)
            .frame(height: 1)
    }
}

struct IngestDot: View {
    let color: Color
    var size: CGFloat = 6

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }
}

struct IngestButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var subtle: Bool = false
    var height: CGFloat = 28
    var horizontalPadding: CGFloat = 10
    var fontSize: CGFloat = 12
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let bg: Color
        let fg: Color
        let border: Color

        if prominent {
            if isEnabled {
                bg = configuration.isPressed ? IngestTheme.inkSecondary : IngestTheme.ink
                fg = IngestTheme.prominentText
                border = bg
            } else {
                bg = IngestTheme.surfaceMuted
                fg = IngestTheme.inkMuted
                border = IngestTheme.line
            }
        } else if subtle {
            bg = configuration.isPressed ? IngestTheme.surfaceMuted : IngestTheme.surface
            fg = isEnabled ? IngestTheme.inkSecondary : IngestTheme.inkMuted
            border = IngestTheme.line
        } else {
            bg = configuration.isPressed ? IngestTheme.line : IngestTheme.surfaceMuted
            fg = isEnabled ? IngestTheme.ink : IngestTheme.inkMuted
            border = IngestTheme.line
        }

        return configuration.label
            .font(.system(size: fontSize, weight: prominent ? .medium : .regular))
            .foregroundStyle(fg)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(bg, in: RoundedRectangle(cornerRadius: IngestTheme.radius))
            .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(border, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

struct PlatformCodeBadge: View {
    let platform: Platform

    var body: some View {
        Text(platform.shortCode)
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(IngestTheme.inkSecondary)
            .frame(width: 36, height: 18)
            .background(IngestTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 3))
    }
}

struct IngestMatrix: View {
    enum Mode: Equatable {
        case idle
        case parsing
        case downloading
        case done
        case failed
        case engineMissing(installed: Int, total: Int)

        var animates: Bool {
            self == .parsing || self == .downloading
        }
    }

    let mode: Mode
    let fraction: Double
    var failedFraction: Double = 0
    var barHeight: CGFloat = 42
    var count: Int = 24
    var showRuler: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 5) {
            if mode.animates && !reduceMotion {
                TimelineView(.periodic(from: .now, by: mode == .parsing ? 0.11 : 0.55)) { timeline in
                    bars(tick: Int(timeline.date.timeIntervalSinceReferenceDate / (mode == .parsing ? 0.11 : 0.55)))
                }
            } else {
                bars(tick: 0)
            }

            if showRuler {
                HStack {
                    ForEach(["0", "25", "50", "75", "100"], id: \.self) { mark in
                        HStack(spacing: 3) {
                            Rectangle()
                                .fill(IngestTheme.line)
                                .frame(width: 1, height: 4)
                            Text(mark)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(IngestTheme.inkMuted)
                        }
                        if mark != "100" { Spacer(minLength: 0) }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func bars(tick: Int) -> some View {
        Canvas { context, size in
            let gap: CGFloat = 3
            let width = max(2, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            let clamped = min(1, max(0, fraction))
            let clampedFail = min(1, max(0, failedFraction))

            for index in 0..<count {
                var color = IngestTheme.surfaceMuted
                var height = size.height

                switch mode {
                case .idle:
                    color = IngestTheme.surfaceMuted
                case .engineMissing(let installed, let total):
                    let ratio = total > 0 ? Double(installed) / Double(total) : 0
                    if index < Int((ratio * Double(count)).rounded()) {
                        color = IngestTheme.signalWarn
                        height = size.height * 0.28
                    }
                case .parsing:
                    if reduceMotion {
                        color = index % 4 == 0 ? IngestTheme.signalActive : IngestTheme.surfaceMuted
                    } else {
                        let head = abs(tick) % count
                        let dist = (head - index + count) % count
                        if dist == 0 { color = IngestTheme.signalActive }
                        else if dist == 1 { color = IngestTheme.ink }
                        else if dist == 2 { color = IngestTheme.inkSecondary }
                    }
                case .downloading:
                    let filled = Int((clamped * Double(count)).rounded())
                    if index < filled - 1 {
                        color = IngestTheme.ink
                    } else if index == filled - 1 && filled > 0 {
                        color = (reduceMotion || tick.isMultiple(of: 2))
                            ? IngestTheme.signalActive
                            : IngestTheme.signalActive.opacity(0.42)
                    }
                case .done:
                    color = IngestTheme.signalOk
                case .failed:
                    let doneCount = Int((clamped * Double(count)).rounded())
                    let failCount = max(2, Int((clampedFail * Double(count)).rounded()))
                    if index < doneCount {
                        color = IngestTheme.ink
                    } else if index < doneCount + failCount {
                        color = IngestTheme.signalError
                        height = size.height * 0.48
                    }
                }

                let rect = CGRect(
                    x: CGFloat(index) * (width + gap),
                    y: size.height - height,
                    width: width,
                    height: height
                )
                context.fill(Path(roundedRect: rect, cornerRadius: IngestTheme.barRadius), with: .color(color))
            }
        }
        .frame(height: barHeight)
    }
}

struct WindowChromeConfigurator: NSViewRepresentable {
    var title: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { configure(nsView.window) }
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.backgroundColor = IngestTheme.nsCanvas
        window.toolbar = nil
    }
}

@MainActor
final class SettingsRouter: ObservableObject {
    @Published var tab: SettingsTab = .general
    var openAction: (() -> Void)?

    func open(_ target: SettingsTab) {
        tab = target
        NSApp.activate(ignoringOtherApps: true)
        if let openAction {
            openAction()
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }
}

private struct SettingsOpenerBridge: View {
    let router: SettingsRouter

    var body: some View {
        if #available(macOS 14, *) {
            ModernSettingsOpener(router: router)
        } else {
            Color.clear
        }
    }
}

@available(macOS 14, *)
private struct ModernSettingsOpener: View {
    let router: SettingsRouter
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Color.clear
            .onAppear { router.openAction = { openSettings() } }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "通用"
    case sites = "网站"
    case engines = "引擎"

    var id: String { rawValue }
}

extension EngineKind {
    var shortLabel: String {
        switch self {
        case .ytDlp: return "yt-dlp"
        case .ffmpeg: return "FFmpeg"
        }
    }
}

extension Platform {
    var shortCode: String {
        switch self {
        case .douyin: return "DY"
        case .xiaohongshu: return "XHS"
        case .youtube: return "YT"
        case .bilibili: return "B站"
        case .instagram: return "IG"
        case .pinterest: return "PIN"
        case .vimeo: return "VM"
        case .tiktok: return "TT"
        case .twitter: return "X"
        case .twitch: return "TW"
        case .facebook: return "FB"
        case .dailymotion: return "DM"
        case .weibo: return "微博"
        case .xigua: return "西瓜"
        case .wikimedia: return "WIKI"
        case .quark: return "QUARK"
        case .baidu: return "BD"
        case .alipan: return "ALI"
        case .generic: return "WEB"
        }
    }
}

private struct DiagnosticSheet: View {
    @EnvironmentObject private var updater: AppUpdater
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var log = Diagnostics.shared

    var body: some View {
        let report = log.report(version: updater.version, build: updater.build)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("诊断日志").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(report)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(IngestTheme.surface, in: RoundedRectangle(cornerRadius: IngestTheme.radius))
            Text("仅保留本次运行的最近 200 条记录。发送会将上方内容交给 Ingest 开发者。")
                .font(.caption)
                .foregroundStyle(IngestTheme.inkSecondary)
            HStack {
                Button("清空") { log.clear() }.disabled(log.sending || log.lines.isEmpty)
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                }
                Spacer()
                Text(log.status).font(.caption)
                Button("发送日志") {
                    Task { await log.send(report) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(log.sending || log.lines.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 590, height: 400)
        .background(IngestTheme.canvas)
    }
}
