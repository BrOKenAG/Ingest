import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var coordinator: DownloadCoordinator
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var engines: EngineManager
    @State private var input = ""
    @State private var quality: Quality = .highest
    @State private var showingSettings = false

    private var summary: (title: String, detail: String, fraction: Double) {
        let tasks = coordinator.tasks
        if tasks.isEmpty {
            let count = engines.versions.count
            let total = EngineKind.allCases.count
            return (count == total ? "引擎就绪" : "已安装引擎", "\(count) / \(total)", Double(count) / Double(total))
        }
        let completed = tasks.filter { $0.state == .done }.count
        if let active = tasks.first(where: { if case .running = $0.state { return true }; return false }),
           case .running(let value) = active.state {
            if value == 0 {
                return ("下载中", "\(completed) / \(tasks.count)", Double(completed) / Double(tasks.count))
            }
            return ("下载中", "\(Int(value * 100))%", value)
        }
        return (completed == tasks.count ? "下载完成" : "已完成", "\(completed) / \(tasks.count)",
                Double(completed) / Double(tasks.count))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text("HDGet").font(.system(size: 18, weight: .medium))
                Spacer()
                Picker("画质", selection: $quality) {
                    ForEach(Quality.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
                    .help("设置")
            }
            Divider()
            HStack(alignment: .bottom, spacing: 12) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $input)
                        .scrollContentBackground(.hidden)
                        .font(.system(size: 14))
                        .frame(height: 52)
                    if input.isEmpty {
                        Text("粘贴链接或分享文案，每行一条")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .allowsHitTesting(false)
                    }
                }
                Button("下载") {
                    coordinator.enqueue(text: input, quality: quality)
                    input = ""
                }
                .controlSize(.large)
                .disabled(engines.busy != nil || coordinator.busy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(11)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12)))

            let status = summary
            VStack(spacing: 11) {
                HStack {
                    Text(status.title)
                    Spacer()
                    Text(status.detail).monospacedDigit()
                }
                .font(.system(size: 16, weight: .semibold))
                SegmentBar(fraction: status.fraction)
                    .frame(height: 34)
                    .accessibilityHidden(true)
            }

            if !coordinator.tasks.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(coordinator.tasks) { task in
                            TaskRow(task: task, quality: quality)
                        }
                    }
                }
                .frame(height: min(CGFloat(coordinator.tasks.count) * 54, 216))
            }
            Divider()
            HStack {
                Text(engines.busy != nil ? engines.status :
                     coordinator.lastMessage.isEmpty || coordinator.busy ? settings.downloadDirectory.path : coordinator.lastMessage)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.white.opacity(0.68))
                Spacer()
                if coordinator.tasks.contains(where: { $0.state == .done }) {
                    Button("清除已完成") { coordinator.clearCompleted() }
                } else {
                    Button("更改位置") { settings.chooseDownloadDirectory() }
                        .disabled(coordinator.busy)
                }
            }
            .font(.system(size: 12))
            .buttonStyle(.plain)
            .foregroundStyle(Color(red: 0.79, green: 0.68, blue: 0.94))
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .background(Color(white: 0.095).ignoresSafeArea())
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .preferredColorScheme(.dark)
    }
}

private struct SegmentBar: View {
    let fraction: Double

    var body: some View {
        Canvas { context, size in
            let count = 48
            let step = size.width / CGFloat(count)
            let gradient = Gradient(colors: [Color(red: 0.32, green: 0.96, blue: 0.95),
                                             Color(red: 0.49, green: 0.82, blue: 0.44)])
            var bars = Path()
            for i in 0..<count {
                bars.addRoundedRect(in: CGRect(x: CGFloat(i) * step, y: 0, width: step * 0.65, height: size.height),
                                    cornerSize: CGSize(width: 3, height: 3))
            }
            context.fill(bars, with: .color(.white.opacity(0.17)))
            context.clip(to: Path(CGRect(x: 0, y: 0, width: size.width * fraction, height: size.height)))
            context.fill(bars, with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
        }
    }
}

private struct TaskRow: View {
    @EnvironmentObject private var coordinator: DownloadCoordinator
    let task: DownloadTask
    let quality: Quality

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title).lineLimit(1).truncationMode(.middle)
                HStack {
                    Text(task.platform.label)
                    switch task.state {
                    case .queued: Text("等待中")
                    case .running: ProgressView().controlSize(.mini)
                    case .done: Text("完成").foregroundStyle(.mint)
                    case .failed(let message): Text(message).lineLimit(1).help(message).foregroundStyle(.red)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            switch task.state {
            case .done:
                if let url = task.fileURL {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                        .help("在访达中显示")
                }
            case .failed:
                Button { coordinator.retry(task.id, quality: quality) } label: { Image(systemName: "arrow.clockwise") }
                    .help("重试")
            case .queued, .running:
                Button { coordinator.cancel(task.id) } label: { Image(systemName: "xmark") }
                    .help("取消")
            }
        }
        .buttonStyle(.borderless)
        .frame(height: 54)
    }
}
