import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var engines: EngineManager
    @EnvironmentObject private var coordinator: DownloadCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("设置").font(.headline)

            Text("下载位置").font(.caption).foregroundColor(.secondary)
            HStack {
                Text(settings.downloadDirectory.path)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("更改") { settings.chooseDownloadDirectory() }
            }

            Text("抖音 Cookie（可选）").font(.caption).foregroundColor(.secondary)
            SecureField("按需填写", text: $settings.douyinCookie)
                .textFieldStyle(.roundedBorder)

            Text("小红书 Cookie（可选）").font(.caption).foregroundColor(.secondary)
            SecureField("按需填写", text: $settings.xhsCookie)
                .textFieldStyle(.roundedBorder)

            Divider()

            Text("引擎").font(.headline)
            ForEach(EngineKind.allCases, id: \.self) { kind in
                HStack {
                    Text(kind.label).font(.system(size: 13))
                    Spacer()
                    Text(engines.versions[kind] ?? "未安装")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button(actionTitle(kind)) {
                        Task {
                            do { try await engines.update(kind) }
                            catch { engines.status = error.localizedDescription }
                        }
                    }
                    .disabled(engines.busy != nil || coordinator.busy)
                }
            }
            if !engines.status.isEmpty {
                Text(engines.status).font(.caption).foregroundColor(.secondary)
            }

            Divider()

            Text("引擎由各发布方独立提供，首次使用时下载，不随应用分发。")
                .font(.caption2)
                .foregroundColor(.secondary)

            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 480)
        .background(Color(white: 0.095))
    }

    private func actionTitle(_ kind: EngineKind) -> String {
        if engines.busy == kind { return "安装中" }
        return engines.versions[kind] == nil ? "安装" : "更新"
    }
}
