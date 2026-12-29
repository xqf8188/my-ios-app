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
    static func linkShuDocumentsIntoNanoMuseShared() {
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

/// Send any Shu file/folder into the nanoMuse (Muse) workspace chat.
/// Files are copied into the shared transfer directory and buffered as a
/// PendingShare attachment (same pipeline as the Share Extension), plus a
/// text note with the ShuFiles path so the agent can also reach the
/// original through the shared ShuFiles link. Folders go as the path note.
enum ShuMuseBridge {
    static func sendToMuse(_ url: URL) {
        NanoMuseWorkspaceView.linkShuDocumentsIntoNanoMuseShared()
        let fm = FileManager.default
        let root = FileStore.documents.path
        let relative = url.path.hasPrefix(root)
            ? String(url.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            : url.lastPathComponent
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        var items: [PendingShare.Item] = []
        if !isDir, let dir = SharedContainerStore.sharedFileDirectory {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = "\(UUID().uuidString)-\(url.lastPathComponent)"
            let dest = dir.appendingPathComponent(name)
            if (try? fm.copyItem(at: url, to: dest)) != nil {
                items.append(PendingShare.Item(kind: .attachment, value: name))
            }
        }
        items.append(PendingShare.Item(
            kind: .inlineText,
            value: "这是 Shu 里的文件，路径 minis://shared/ShuFiles/\(relative)（沙盒里 /var/minis/shared/ShuFiles/\(relative)）。请读取它并和我互动处理。"))
        ShareCoordinator.shared.storeBuffer(PendingShare(items: items, timestamp: Date()))
        NotificationCenter.default.post(name: .shuOpenWorkspace, object: nil)
    }
}
