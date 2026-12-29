import SwiftUI

@main
struct FileBoxApp: App {
    // nanoMuse lifecycle: shortcuts, notification delegate, scene URL routing.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("shuAppearanceMode") private var appearanceMode = "system"

    init() {
        // Shu 1.0.6 stored a String under "appearanceMode"; nanoMuse stores
        // an Int under the same key. Migrate Shu's value before nanoMuse
        // bootstrap reads/writes that key.
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "shuAppearanceMode") == nil,
           let legacy = defaults.string(forKey: "appearanceMode") {
            defaults.set(legacy, forKey: "shuAppearanceMode")
            defaults.removeObject(forKey: "appearanceMode")
        }
        FileStore.migrateLegacyDocumentsIfNeeded()
        // Run nanoMuse launch registration (background task, language,
        // hub/scheduler hooks) even before the workspace tab is opened.
        _ = MinisApp()
    }

    var body: some Scene {
        WindowGroup {
            ShuContentView()
                .preferredColorScheme(
                    appearanceMode == "light" ? .light :
                    appearanceMode == "dark" ? .dark : nil)
                .onOpenURL { url in
                    // Route nanoMuse deep links / backups / provider files
                    // even when Shu's file tab is frontmost. Ordinary files
                    // opened into Shu stay with Shu unless they are a
                    // nanoMuse backup.
                    let schemes: Set<String> = ["nanomuse", "nanomuse-mcp", "minis", "io.github.nanomuse.app"]
                    if BackupOpenRouter.handle(url) {
                        return
                    }
                    if let scheme = url.scheme, schemes.contains(scheme) {
                        DeepLinkRouter.handle(url: url, shareCoordinator: ShareCoordinator.shared)
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") {
                    NotificationCenter.default.post(name: .newChatRequested, object: "menu")
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }
    }
}
