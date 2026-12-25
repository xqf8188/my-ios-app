import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 文件视图设置（编辑菜单：排序/列表图标/文件夹置顶/显示隐藏文件）

final class FileViewSettingsStore: ObservableObject {
    static let shared = FileViewSettingsStore()
    @Published var sortField: String {
        didSet { UserDefaults.standard.set(sortField, forKey: "sortField") }
    }
    @Published var sortAscending: Bool {
        didSet { UserDefaults.standard.set(sortAscending, forKey: "sortAscending") }
    }
    @Published var foldersFirst: Bool {
        didSet { UserDefaults.standard.set(foldersFirst, forKey: "foldersFirst") }
    }
    @Published var showHidden: Bool {
        didSet { UserDefaults.standard.set(showHidden, forKey: "showHidden") }
    }
    @Published var viewMode: String {
        didSet { UserDefaults.standard.set(viewMode, forKey: "viewMode") }
    }
    private init() {
        sortField = UserDefaults.standard.string(forKey: "sortField") ?? "name"
        sortAscending = (UserDefaults.standard.object(forKey: "sortAscending") as? Bool) ?? true
        foldersFirst = (UserDefaults.standard.object(forKey: "foldersFirst") as? Bool) ?? true
        showHidden = (UserDefaults.standard.object(forKey: "showHidden") as? Bool) ?? false
        viewMode = UserDefaults.standard.string(forKey: "viewMode") ?? "list"
    }
}

enum FileViewSettings {
    static var sortField: String { FileViewSettingsStore.shared.sortField }
    static var sortAscending: Bool { FileViewSettingsStore.shared.sortAscending }
    static var foldersFirst: Bool { FileViewSettingsStore.shared.foldersFirst }
    static var showHidden: Bool { FileViewSettingsStore.shared.showHidden }
    static var gridMode: Bool { FileViewSettingsStore.shared.viewMode == "grid" }

    static func sorted(_ entries: [FileEntry]) -> [FileEntry] {
        entries.sorted { a, b in
            if foldersFirst && a.isDirectory != b.isDirectory {
                return a.isDirectory
            }
            let result: Bool
            switch sortField {
            case "created":
                result = date(a, .creationDateKey) < date(b, .creationDateKey)
            case "modified":
                result = date(a, .contentModificationDateKey) < date(b, .contentModificationDateKey)
            case "size":
                result = size(a) < size(b)
            case "type":
                let ea = a.url.pathExtension.lowercased()
                let eb = b.url.pathExtension.lowercased()
                result = ea == eb
                    ? a.name.localizedStandardCompare(b.name) == .orderedAscending
                    : ea < eb
            default:
                result = a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return sortAscending ? result : !result
        }
    }

    static func sortedURLs(_ urls: [URL]) -> [URL] {
        sorted(urls.map { FileEntry(url: $0) }).map { $0.url }
    }

    private static func date(_ entry: FileEntry, _ key: URLResourceKey) -> Date {
        (try? entry.url.resourceValues(forKeys: [key]).allValues[key] as? Date) ?? .distantPast
    }
    private static func size(_ entry: FileEntry) -> Int {
        (try? entry.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}

// 编辑菜单下半部分：排序（名称/创建日期/修改日期/大小/类型，点已选切换升降序）、
// 列表/图标、文件夹置顶、显示隐藏文件、挂载系统文件夹
struct EditMenuExtras: View {
    @ObservedObject private var settings = FileViewSettingsStore.shared
    private var sortField: String { settings.sortField }
    private var sortAscending: Bool { settings.sortAscending }
    private var viewMode: String { settings.viewMode }
    private var foldersFirst: Bool { settings.foldersFirst }
    private var showHidden: Bool { settings.showHidden }
    var onMount: () -> Void

    let fields: [(String, String)] = [
        ("name", "名称"), ("created", "创建日期"), ("modified", "修改日期"),
        ("size", "大小"), ("type", "类型"),
    ]

    var body: some View {
        Divider()
        Menu {
            ForEach(fields, id: \.0) { field in
                Button {
                    if sortField == field.0 {
                        settings.sortAscending.toggle()
                    } else {
                        settings.sortField = field.0
                        settings.sortAscending = true
                    }
                } label: {
                    if sortField == field.0 {
                        Label("\(field.1) \(sortAscending ? "∨" : "∧")", systemImage: "checkmark")
                    } else {
                        Text(field.1)
                    }
                }
            }
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
        Button { settings.viewMode = "list" } label: {
            if viewMode == "list" {
                Label("列表", systemImage: "checkmark")
            } else {
                Label("列表", systemImage: "list.bullet")
            }
        }
        Button { settings.viewMode = "grid" } label: {
            if viewMode == "grid" {
                Label("图标", systemImage: "checkmark")
            } else {
                Label("图标", systemImage: "square.grid.2x2")
            }
        }
        Divider()
        Button { settings.foldersFirst.toggle() } label: {
            if foldersFirst {
                Label("文件夹置顶", systemImage: "checkmark")
            } else {
                Label("文件夹置顶", systemImage: "folder")
            }
        }
        Button { settings.showHidden.toggle() } label: {
            if showHidden {
                Label("显示隐藏文件", systemImage: "checkmark")
            } else {
                Label("显示隐藏文件", systemImage: "eye")
            }
        }
        Divider()
        Button { onMount() } label: {
            Label("挂载系统文件夹", systemImage: "folder.badge.gearshape")
        }
    }
}

// MARK: - 挂载系统文件夹（文件 App 里选文件夹，书签保存，重启还在）

struct MountedFolder: Identifiable {
    let name: String
    let bookmark: Data
    var id: String { name + "\(bookmark.count)" }
    var url: URL? {
        var stale = false
        guard let resolved = try? URL(resolvingBookmarkData: bookmark,
                                      options: [],
                                      relativeTo: nil,
                                      bookmarkDataIsStale: &stale) else { return nil }
        _ = resolved.startAccessingSecurityScopedResource()
        return resolved
    }
}

enum MountedFolders {
    private static let key = "mountedFolders"

    static func load() -> [MountedFolder] {
        guard let raw = UserDefaults.standard.array(forKey: key) as? [[String: Any]] else { return [] }
        return raw.compactMap { item in
            guard let name = item["name"] as? String,
                  let bookmark = item["bookmark"] as? Data else { return nil }
            return MountedFolder(name: name, bookmark: bookmark)
        }
    }

    static func add(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData(options: [],
                                                   includingResourceValuesForKeys: nil,
                                                   relativeTo: nil) else { return false }
        var list = load().filter { $0.name != url.lastPathComponent }
        list.append(MountedFolder(name: url.lastPathComponent, bookmark: bookmark))
        save(list)
        return true
    }

    static func remove(at offsets: IndexSet) {
        var list = load()
        list.remove(atOffsets: offsets)
        save(list)
    }

    private static func save(_ list: [MountedFolder]) {
        let raw: [[String: Any]] = list.map { ["name": $0.name, "bookmark": $0.bookmark] }
        UserDefaults.standard.set(raw, forKey: key)
    }
}

// 图标模式单元格
struct FileGridCell: View {
    let entry: FileEntry
    var body: some View {
        VStack(spacing: 6) {
            if entry.isDirectory {
                ShuFolderIcon(symbol: "folder")
            } else {
                Image(systemName: entry.icon)
                    .font(.system(size: 40))
                    .foregroundStyle(.blue)
                    .frame(width: 64, height: 49)
            }
            Text(entry.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(entry.subtitleText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}


// 系统文件夹选择器（UIKit，选文件夹挂载，比 SwiftUI fileImporter 稳定）
struct FolderPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: FolderPicker
        init(parent: FolderPicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                parent.onPick(url)
            }
            parent.dismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}
