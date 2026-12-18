import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var router: SettingsRouter

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleBar
            IngestRule()

            Group {
                switch router.tab {
                case .general:
                    GeneralSettings()
                case .sites:
                    SiteSettings()
                case .engines:
                    EngineSettings()
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(width: 520)
        .background(IngestTheme.canvas)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowChromeConfigurator(title: "设置"))
    }

    private var titleBar: some View {
        HStack(spacing: 0) {
            Text("设置")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IngestTheme.inkSecondary)

            Spacer(minLength: 12)

            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { tab in
                    let active = router.tab == tab
                    Button {
                        router.tab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 12, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? IngestTheme.ink : IngestTheme.inkSecondary)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .overlay(alignment: .bottom) {
                                if active {
                                    Rectangle()
                                        .fill(IngestTheme.ink)
                                        .frame(height: 2)
                                        .padding(.horizontal, 8)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.leading, 80)
        .padding(.trailing, 16)
        .frame(height: 40)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var coordinator: DownloadCoordinator
    @EnvironmentObject private var engines: EngineManager
    @EnvironmentObject private var updater: AppUpdater
    @AppStorage("checkUpdatesAtLaunch") private var autoCheck = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("下载位置")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(IngestTheme.ink)
                        Button {
                            openDownloadDirectory()
                        } label: {
                            Text((settings.downloadDirectory.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(IngestTheme.inkMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .help(settings.downloadDirectory.path)
                    }
                    Spacer(minLength: 12)
                    HStack(spacing: 6) {
                        Button("打开") { openDownloadDirectory() }
                            .buttonStyle(IngestButtonStyle(subtle: true, height: 26, horizontalPadding: 9, fontSize: 11))
                        Button("更改…") { settings.chooseDownloadDirectory() }
                            .buttonStyle(IngestButtonStyle(height: 26, horizontalPadding: 9, fontSize: 11))
                            .disabled(coordinator.busy)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                IngestRule()

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("版本")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(IngestTheme.ink)
                        Text("Ingest \(updater.version) (\(updater.build))")
                            .font(.system(size: 11, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(IngestTheme.inkMuted)
                        if !updater.status.isEmpty {
                            Text(updater.status)
                                .font(.system(size: 11))
                                .foregroundStyle(IngestTheme.inkSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 12)
                    if updater.busy {
                        ProgressView().controlSize(.small)
                    }
                    Button("检查更新…") { updater.check(coordinator, engines: engines) }
                        .buttonStyle(IngestButtonStyle(height: 26, horizontalPadding: 9, fontSize: 11))
                        .disabled(updater.busy)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                IngestRule()

                HStack {
                    Text("启动时检查更新")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(IngestTheme.ink)
                    Spacer()
                    Toggle("", isOn: $autoCheck)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
            }
            .background(IngestTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: IngestTheme.radius))
            .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(IngestTheme.line, lineWidth: 1))
        }
        .padding(16)
    }

    private func openDownloadDirectory() {
        try? FileManager.default.createDirectory(at: settings.downloadDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(settings.downloadDirectory)
    }
}

// MARK: - Sites (2-column 1px precision grid, no scroll)

private struct SiteSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var loginPlatform: Platform?
    @State private var isDropTargeted = false
    @State private var toast: ToastFeedback?
    @State private var toastTask: Task<Void, Never>?

    private var platforms: [Platform] {
        let supported = Platform.allCases.filter { $0.loginURL != nil }
        let connected = supported.filter { settings.isConnected($0) }
        let disconnected = supported.filter { !settings.isConnected($0) }
        return connected + disconnected
    }

    private var connectedCount: Int {
        Platform.allCases.filter { $0.loginURL != nil && settings.isConnected($0) }.count
    }

    private var rows: [(Platform, Platform?)] {
        let list = platforms
        return stride(from: 0, to: list.count, by: 2).map { index in
            (list[index], index + 1 < list.count ? list[index + 1] : nil)
        }
    }

    var body: some View {
        let rowList = rows
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text("网站授权")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IngestTheme.ink)
                Text("已连接 \(connectedCount) / \(platforms.count)")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(IngestTheme.inkMuted)

                Spacer(minLength: 8)

                Button {
                    settings.importAllCookieFile()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 10, weight: .medium))
                        Text("批量导入…")
                    }
                }
                .buttonStyle(IngestButtonStyle(subtle: true, height: 26, horizontalPadding: 9, fontSize: 11))
                .help("导入包含多个网站的 cookies.txt，也可直接拖入列表")
            }

            VStack(spacing: 0) {
                ForEach(Array(rowList.enumerated()), id: \.offset) { rowIndex, pair in
                    HStack(spacing: 0) {
                        SiteGridCell(platform: pair.0) {
                            loginPlatform = pair.0
                        }
                        .frame(maxWidth: .infinity)

                        Rectangle()
                            .fill(IngestTheme.line)
                            .frame(width: 1)

                        if let second = pair.1 {
                            SiteGridCell(platform: second) {
                                loginPlatform = second
                            }
                            .frame(maxWidth: .infinity)
                        } else {
                            Text("拖入 cookies.txt 可批量导入")
                                .font(.system(size: 11))
                                .foregroundStyle(IngestTheme.inkMuted)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(IngestTheme.canvas)
                        }
                    }
                    .frame(height: 38)

                    if rowIndex < rowList.count - 1 {
                        IngestRule()
                    }
                }
            }
            .background(IngestTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: IngestTheme.radius))
            .overlay(
                RoundedRectangle(cornerRadius: IngestTheme.radius)
                    .strokeBorder(isDropTargeted ? IngestTheme.lineStrong : IngestTheme.line, lineWidth: isDropTargeted ? 1.5 : 1)
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .overlay(alignment: .bottom) {
            if let toast {
                ToastBanner(feedback: toast) {
                    dismissToast()
                }
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: toast)
        .onChange(of: settings.cookieNotice) { value in
            guard let value, !value.isEmpty else { return }
            showToast(.info(value), duration: 3.0)
        }
        .onChange(of: settings.cookieError) { value in
            guard let value, !value.isEmpty else { return }
            showToast(.error(value), duration: 4.5)
        }
        .onAppear {
            if let error = settings.cookieError, !error.isEmpty {
                showToast(.error(error), duration: 4.5)
            }
        }
        .onDisappear {
            toastTask?.cancel()
            settings.cookieNotice = nil
        }
        .sheet(item: $loginPlatform) { platform in
            CookieLoginSheet(platform: platform)
                .environmentObject(settings)
        }
    }

    private func showToast(_ feedback: ToastFeedback, duration: Double) {
        toastTask?.cancel()
        toast = feedback
        toastTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissToast() }
        }
    }

    private func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        toast = nil
        settings.cookieNotice = nil
        settings.cookieError = nil
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = item as? URL
            }
            guard let url else { return }
            DispatchQueue.main.async {
                settings.importAllCookieFile(at: url)
            }
        }
        return true
    }
}

private struct SiteGridCell: View {
    @EnvironmentObject private var settings: AppSettings
    let platform: Platform
    let onLogin: () -> Void

    private var hasCookie: Bool { settings.isConnected(platform) }

    var body: some View {
        HStack(spacing: 8) {
            PlatformIcon(platform: platform, size: 18)
                .clipShape(RoundedRectangle(cornerRadius: 3))

            Text(platform.label)
                .font(.system(size: 12))
                .foregroundStyle(IngestTheme.ink)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if hasCookie {
                IngestDot(color: IngestTheme.signalOk, size: 5)
                    .help(platform == .alipan ? "本次会话已授权" : "已保存本地 Cookie")
            }

            Menu {
                if platform == .alipan {
                    Button("网页登录…", action: onLogin)
                    if hasCookie {
                        Button("移除授权", role: .destructive) { settings.aliAccessToken = nil }
                    }
                } else if hasCookie {
                    Button { onLogin() } label: {
                        Label("重新登录…", systemImage: "arrow.clockwise")
                    }
                    Button { settings.pasteCookie(for: platform) } label: {
                        Label("粘贴覆盖 Cookie / cURL", systemImage: "doc.on.clipboard")
                    }
                    Button { settings.importCookieFile(for: platform) } label: {
                        Label("导入 cookies.txt 覆盖…", systemImage: "doc.badge.plus")
                    }
                    Divider()
                    Button(role: .destructive) {
                        settings.setCookie("", for: platform)
                        if settings.cookieError == nil {
                            settings.cookieNotice = "已移除 \(platform.label) 的本地 Cookie"
                        }
                    } label: {
                        Label("移除授权", systemImage: "trash")
                    }
                } else {
                    Button { onLogin() } label: {
                        Label("网页登录…", systemImage: "globe")
                    }
                    Button { settings.pasteCookie(for: platform) } label: {
                        Label("粘贴 Cookie / cURL", systemImage: "doc.on.clipboard")
                    }
                    Button { settings.importCookieFile(for: platform) } label: {
                        Label("导入 cookies.txt…", systemImage: "doc.badge.plus")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(hasCookie ? "管理" : "连接")
                        .font(.system(size: 11))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(IngestTheme.inkMuted)
                }
                .foregroundStyle(hasCookie ? IngestTheme.inkSecondary : IngestTheme.ink)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(hasCookie ? Color.clear : IngestTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(IngestTheme.line, lineWidth: 1))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(IngestTheme.surface)
    }
}

// MARK: - Engines

private struct EngineSettings: View {
    @EnvironmentObject private var engines: EngineManager
    @EnvironmentObject private var coordinator: DownloadCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                let kinds = Array(EngineKind.allCases)
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    let installed = engines.versions[kind] != nil
                    HStack(spacing: 10) {
                        IngestDot(color: installed ? IngestTheme.signalOk : IngestTheme.signalWarn, size: 6)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.label)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(IngestTheme.ink)
                            Text(engines.versions[kind] ?? "未安装")
                                .font(.system(size: 11, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(installed ? IngestTheme.inkMuted : IngestTheme.signalWarn)
                        }

                        Spacer(minLength: 12)

                        if engines.busy == kind {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 50)
                        } else {
                            Button(installed ? "更新" : "安装") { update(kind) }
                                .buttonStyle(IngestButtonStyle(prominent: !installed, height: 26, horizontalPadding: 10, fontSize: 11))
                                .disabled(engines.busy != nil || coordinator.busy)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    if index < kinds.count - 1 {
                        IngestRule()
                    }
                }
            }
            .background(IngestTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: IngestTheme.radius))
            .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(IngestTheme.line, lineWidth: 1))

            if !engines.status.isEmpty {
                Text(engines.status)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(IngestTheme.inkSecondary)
                    .lineLimit(2)
            }

            Text("引擎由各发布方独立提供，首次使用时下载，不随应用分发。")
                .font(.system(size: 11))
                .foregroundStyle(IngestTheme.inkMuted)
        }
        .padding(16)
    }

    private func update(_ kind: EngineKind) {
        Task {
            do { try await engines.update(kind) }
            catch { engines.status = error.localizedDescription }
        }
    }
}

// MARK: - Toast

private struct ToastFeedback: Equatable {
    enum Kind: Equatable { case info, error }
    let id = UUID()
    let kind: Kind
    let message: String

    static func info(_ message: String) -> ToastFeedback { ToastFeedback(kind: .info, message: message) }
    static func error(_ message: String) -> ToastFeedback { ToastFeedback(kind: .error, message: message) }
}

private struct ToastBanner: View {
    let feedback: ToastFeedback
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            IngestDot(color: feedback.kind == .error ? IngestTheme.signalError : IngestTheme.signalOk, size: 6)
            Text(feedback.message)
                .font(.system(size: 11))
                .foregroundStyle(IngestTheme.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(IngestTheme.surface, in: RoundedRectangle(cornerRadius: IngestTheme.radius))
        .overlay(RoundedRectangle(cornerRadius: IngestTheme.radius).strokeBorder(IngestTheme.lineStrong.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        .onTapGesture(perform: onDismiss)
    }
}
