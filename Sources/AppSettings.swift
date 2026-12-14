import AppKit
import Foundation
import Security

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var downloadDirectory: URL {
        didSet { defaults.set(downloadDirectory.path, forKey: "downloadDirectory") }
    }
    @Published var douyinCookie: String {
        didSet { saveKey(douyinCookie, forKey: "douyinCookie") }
    }
    @Published var xhsCookie: String {
        didSet { saveKey(xhsCookie, forKey: "xhsCookie") }
    }

    private let defaults = UserDefaults.standard
    private static var keychainService: String {
        let id = Bundle.main.bundleIdentifier
        return id == "dev.rickyo.HDGet" ? "HDGet" : (id ?? "HDGet.Tests")
    }

    private init() {
        if let path = defaults.string(forKey: "downloadDirectory") {
            downloadDirectory = URL(fileURLWithPath: path)
        } else {
            let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            downloadDirectory = movies.appendingPathComponent("HDGet", isDirectory: true)
        }
        douyinCookie = Self.loadKey(forKey: "douyinCookie")
        xhsCookie = Self.loadKey(forKey: "xhsCookie")
    }

    func chooseDownloadDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            DispatchQueue.main.async { self?.downloadDirectory = url }
        }
    }

    private func saveKey(_ value: String, forKey key: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: Self.keychainService,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func loadKey(forKey key: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: Self.keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
