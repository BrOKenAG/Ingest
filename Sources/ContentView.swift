import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var coordinator: DownloadCoordinator
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var engines: EngineManager
    @State private var input = ""
    @FocusState private var inputFocused: Bool

    private var canSubmit: Bool {
        (coordinator.busy || engines.busy == nil)
            && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rule().padding(.top, 14)
            summary.padding(.top, 16)
            inputBar.padding(.top, 20)
            if !coordinator.tasks.isEmpty {
                taskList.padding(.top, 16)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 24)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .onAppear { inputFocused = true }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Menu {
                Picker("画质", selection: $settings.quality) {
                    ForEach(Quality.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(settings.quality.label).chip()
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("画质")

            Button {
                try? FileManager.default.createDirectory(at: settings.downloadDirectory, withIntermediateDirectories: true)
                NSWorkspace.shared.open(settings.downloadDirectory)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                    Text(settings.downloadDirectory.lastPathComponent).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .chip()
            .help(settings.downloadDirectory.path)

            if engines.versions.count < EngineKind.allCases.count {
                Text("引擎 \(engines.versions.count) / \(EngineKind.allCases.count)")
                    .monospacedDigit()
                    .chip()
            }

            Spacer()

            Menu {
                SettingsMenuItem()
                Divider()
                Button("在访达中打开下载位置") {
                    try? FileManager.default.createDirectory(at: settings.downloadDirectory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(settings.downloadDirectory)
                }
                Button("更改下载位置…") { settings.chooseDownloadDirectory() }
                    .disabled(coordinator.busy)
                Divider()
                Button("清除已完成") { coordinator.clearCompleted() }
                    .disabled(!coordinator.tasks.contains(where: { $0.state == .done }))
                Button("清空队列") { coordinator.clearAll() }
                    .disabled(coordinator.tasks.isEmpty)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多")
        }
    }

    // MARK: Summary

    private var progress: (value: String, chip: String?, label: String, fraction: Double) {
        let tasks = coordinator.tasks
        guard !tasks.isEmpty else {
            let installed = engines.versions.count
            let total = EngineKind.allCases.count
            return ("\(installed)/\(total)", nil, installed == total ? "引擎就绪" : "已安装引擎",
                    Double(installed) / Double(total))
        }
        let done = tasks.filter { $0.state == .done }.count
        let fraction = coordinator.progressFraction
        let label = coordinator.busy ? "下载中" : "已完成"
        return ("\(Int((fraction * 100).rounded()))%", "↓ \(done) / \(tasks.count)", label, fraction)
    }

    private var sentence: String? {
        if engines.busy != nil { return engines.status }
        if coordinator.busy,
           let task = coordinator.tasks.first(where: { if case .running = $0.state { return true }; return false }) {
            return "正在下载 \(task.title)"
        }
        return coordinator.lastMessage.isEmpty ? nil : coordinator.lastMessage
    }

    private var summary: some View {
        let status = progress
        return VStack(alignment: .leading, spacing: 10) {
            if let sentence {
                Text(sentence)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(sentence)
            }
            HStack(alignment: .center, spacing: 14) {
                Text(status.value)
                    .font(.system(size: 54, weight: .regular))
                    .monospacedDigit()
                    .lineLimit(1)
                if let chip = status.chip {
                    Text(chip).monospacedDigit().chip(size: 13)
                }
                Text(status.label)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            SegmentBar(fraction: status.fraction)
                .frame(height: 64)
                .padding(.top, 4)
                .accessibilityHidden(true)
        }
    }

    // MARK: Input

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("粘贴链接或分享文案", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit(submit)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(minHeight: 34)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.35)))
            Button(coordinator.busy ? "加入队列" : "下载", action: submit)
                .buttonStyle(InkButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
        }
    }

    private var taskList: some View {
        VStack(spacing: 0) {
            Rule(opacity: 0.18)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(coordinator.tasks) { task in
                        TaskRow(task: task, quality: settings.quality)
                        Rule(opacity: 0.1)
                    }
                }
            }
            .frame(height: min(CGFloat(coordinator.tasks.count) * 45, 225))
        }
    }

    private func submit() {
        guard canSubmit else { return }
        coordinator.enqueue(text: input, quality: settings.quality)
        input = ""
        inputFocused = true
    }
}

// MARK: - Components

private struct Rule: View {
    var opacity = 0.55

    var body: some View {
        Rectangle().fill(Color.primary.opacity(opacity)).frame(height: 1)
    }
}

private struct ChipModifier: ViewModifier {
    let size: CGFloat

    func body(content: Content) -> some View {
        content
            .font(.system(size: size))
            .padding(.horizontal, size * 0.7)
            .padding(.vertical, size * 0.3)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.45)))
            .contentShape(Rectangle())
    }
}

private extension View {
    func chip(size: CGFloat = 12) -> some View { modifier(ChipModifier(size: size)) }
}

private struct InkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            .padding(.horizontal, 18)
            .frame(height: 34)
            .background(Color.primary.opacity(isEnabled ? (configuration.isPressed ? 0.6 : 0.82) : 0.22),
                        in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct SegmentBar: View {
    let fraction: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let gap: CGFloat = 4
            let count = max(12, Int((size.width + gap) / 26))
            let width = (size.width - gap * CGFloat(count - 1)) / CGFloat(count)
            let filled = Int((fraction * Double(count)).rounded())
            let ink: Color = scheme == .dark ? .white : .black
            for index in 0..<count {
                let rect = CGRect(x: CGFloat(index) * (width + gap), y: 0, width: width, height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                             with: .color(ink.opacity(index < filled ? 0.74 : 0.13)))
            }
        }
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

private struct TaskRow: View {
    @EnvironmentObject private var coordinator: DownloadCoordinator
    let task: DownloadTask
    let quality: Quality

    var body: some View {
        HStack(spacing: 10) {
            Text(task.platform.label).chip(size: 11)
            Text(task.title)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            status
            action
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .frame(height: 44)
        .contentShape(Rectangle())
        .contextMenu { menu }
    }

    @ViewBuilder
    private var status: some View {
        Group {
            switch task.state {
            case .queued: Text("等待中").foregroundStyle(.secondary)
            case .running(let value):
                Text(value > 0 ? "\(Int(value * 100))%" : "准备中").monospacedDigit()
            case .done: Text("完成").foregroundStyle(.secondary)
            case .failed(let message):
                Text(message).foregroundStyle(.red).lineLimit(1).help(message)
                    .frame(maxWidth: 220, alignment: .trailing)
            }
        }
        .font(.system(size: 12))
    }

    @ViewBuilder
    private var action: some View {
        HStack(spacing: 8) {
            switch task.state {
            case .done:
                if let url = task.fileURL {
                    Button { reveal(url) } label: { Image(systemName: "arrow.up.forward") }
                        .help("在访达中显示")
                }
                Button { coordinator.remove(task.id) } label: { Image(systemName: "xmark") }
                    .help("删除")
            case .failed:
                Button { coordinator.retry(task.id, quality: quality) } label: { Image(systemName: "arrow.clockwise") }
                    .help("重试")
                Button { coordinator.remove(task.id) } label: { Image(systemName: "xmark") }
                    .help("删除")
            case .queued:
                Button { coordinator.remove(task.id) } label: { Image(systemName: "xmark") }
                    .help("从队列删除")
            case .running:
                Button { coordinator.cancel(task.id) } label: { Image(systemName: "xmark") }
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
