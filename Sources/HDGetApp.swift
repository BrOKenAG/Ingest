import SwiftUI

@main
struct HDGetApp: App {
    @StateObject private var coordinator = DownloadCoordinator(engines: .shared, settings: .shared)
    @StateObject private var settings = AppSettings.shared
    @StateObject private var engines = EngineManager.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(coordinator)
                .environmentObject(settings)
                .environmentObject(engines)
                .frame(minWidth: 460, idealWidth: 560, maxWidth: 880)
        }
        .defaultSize(width: 560, height: 320)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}
