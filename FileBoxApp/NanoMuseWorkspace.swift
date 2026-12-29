import SwiftUI

/// Shu workspace host for the embedded nanoMuse root view.
/// The nanoMuse UI itself is the upstream root (NanoMuseRoot via MinisApp),
/// not a reimplemented subset.
struct NanoMuseWorkspaceView: View {
    var body: some View {
        MinisApp()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { Self.linkShuDocumentsIntoNanoMuseShared() }
    }

    /// Expose Shu's Documents (imported files) inside nanoMuse's shared
    /// folder as `ShuFiles`, so the agent/file browser can reach them
    /// without moving or copying user data. Best-effort: if the App Group
    /// container is unavailable, SharedContainerStore falls back to a
    /// private Library directory and the link is created there.
    private static func linkShuDocumentsIntoNanoMuseShared() {
        let fm = FileManager.default
        let shared = AIChatViewModel.minisSharedPersistentDir
        try? fm.createDirectory(at: shared, withIntermediateDirectories: true)
        let link = shared.appendingPathComponent("ShuFiles", isDirectory: true)
        let documents = FileStore.documents
        if let dest = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            if dest == documents.path { return }
            try? fm.removeItem(at: link)
        } else if fm.fileExists(atPath: link.path) {
            // A real file/folder already occupies the name; do not delete user data.
            return
        }
        try? fm.createSymbolicLink(at: link, withDestinationURL: documents)
    }
}
