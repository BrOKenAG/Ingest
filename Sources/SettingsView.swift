import AppKit
import SwiftUI

struct SettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general = "通用"
        case sites = "网站"
        case engines = "引擎"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .general

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            SettingsRule().padding(.top, 14)
            Group {
                switch tab {
                case .general: GeneralSettings()
                case .sites: SiteSettings()
                case .engines: EngineSettings()
                }
            }
            .padding(.top, 18)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 22)
        .frame(width: 500)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
    }

    private var header: some View {
        HStack(spacing: 8) {
            ForEach(Tab.allCases) { item in
                Button {
                    tab = item
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 12))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .foregroundStyle(tab == item ? Color(nsColor: .windowBackgroundColor) : Color.primary)
                        .background(
                            tab == item ? Color.primary.opacity(0.82) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 3)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(Color.primary.opacity(tab == item ? 0 : 0.45))
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var coordinator: DownloadCoordinator
    @EnvironmentObject private var engines: EngineManager
    @EnvironmentObject private var updater: AppUpdater
    @AppStorage("checkUpdatesAtLaunch") private var autoCheck = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("下载位置")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button {
                        try? FileManager.default.createDirectory(at: settings.downloadDirectory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(settings.downloadDirectory)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Text((settings.downloadDirectory.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 13))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.35)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(settings.downloadDirectory.path)

                    Button("更改…") { settings.chooseDownloadDirectory() }
                        .buttonStyle(OutlineActionButtonStyle())
                        .disabled(coordinator.busy)
                }
            }

            SettingsRule(opacity: 0.14)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Ingest \(updater.version) (\(updater.build))")
                        .font(.system(size: 13))
                    Spacer()
                    if updater.busy { ProgressView().controlSize(.small) }
                    Button("检查更新…") { updater.check(coordinator, engines: engines) }
                        .buttonStyle(OutlineActionButtonStyle(height: 26))
                        .disabled(updater.busy)
                }
                Toggle("启动时检查更新", isOn: $autoCheck)
                    .font(.system(size: 12))
                if !updater.status.isEmpty {
                    Text(updater.status)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct SiteSettings: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("网站 Cookie")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Platform.allCases.filter { !$0.cookieDomains.isEmpty }) { platform in
                        CookieRow(platform: platform)
                        SettingsRule(opacity: 0.1)
                    }
                }
                .padding(.trailing, 10)
            }
            .frame(height: 280)
            if let error = settings.cookieError {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
            }
        }
    }
}

private struct CookieRow: View {
    @EnvironmentObject private var settings: AppSettings
    let platform: Platform

    private var isConfigured: Bool { !settings.cookie(for: platform).isEmpty }

    var body: some View {
        HStack(spacing: 10) {
            Text(platform.label)
                .font(.system(size: 13))
            Spacer()
            if isConfigured {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                    Text("已配置")
                }
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            } else {
                Text("未配置")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Button("导入…") { settings.importCookieFile(for: platform) }
                .buttonStyle(OutlineActionButtonStyle(height: 26))
            if isConfigured {
                Button {
                    settings.setCookie("", for: platform)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("清除")
            }
        }
        .frame(height: 40)
    }
}

private struct EngineSettings: View {
    @EnvironmentObject private var engines: EngineManager
    @EnvironmentObject private var coordinator: DownloadCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(EngineKind.allCases, id: \.self) { kind in
                HStack(spacing: 10) {
                    Text(kind.label)
                        .font(.system(size: 13))
                    Spacer()
                    Text(engines.versions[kind] ?? "未安装")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if engines.busy == kind {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 52)
                    } else {
                        Button(engines.versions[kind] == nil ? "安装" : "更新") { update(kind) }
                            .buttonStyle(OutlineActionButtonStyle(height: 26))
                            .disabled(engines.busy != nil || coordinator.busy)
                    }
                }
                .frame(height: 44)
                SettingsRule(opacity: 0.1)
            }

            VStack(alignment: .leading, spacing: 6) {
                if !engines.status.isEmpty {
                    Text(engines.status)
                        .lineLimit(2)
                        .foregroundStyle(.primary.opacity(0.75))
                }
                Text("引擎由各发布方独立提供，首次使用时下载，不随应用分发。")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11))
            .padding(.top, 14)
        }
    }

    private func update(_ kind: EngineKind) {
        Task {
            do { try await engines.update(kind) }
            catch { engines.status = error.localizedDescription }
        }
    }
}

private struct SettingsRule: View {
    var opacity = 0.55

    var body: some View {
        Rectangle().fill(Color.primary.opacity(opacity)).frame(height: 1)
    }
}

private struct OutlineActionButtonStyle: ButtonStyle {
    var height: CGFloat = 32
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .foregroundStyle(Color.primary.opacity(isEnabled ? 1 : 0.35))
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.08 : 0),
                in: RoundedRectangle(cornerRadius: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.primary.opacity(isEnabled ? 0.45 : 0.2))
            )
            .contentShape(Rectangle())
    }
}
