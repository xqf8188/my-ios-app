import SwiftUI

@main
struct FileBoxApp: App {
    @AppStorage("appearanceMode") private var appearanceMode = "system"

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(
                    appearanceMode == "light" ? .light :
                    appearanceMode == "dark" ? .dark : nil)
        }
    }
}
