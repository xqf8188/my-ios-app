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
// 列表/图标、文件夹置顶、显示隐藏文件、挂载文件夹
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
            Label("挂载文件夹", systemImage: "folder.badge.gearshape")
        }
    }
}

// MARK: - 挂载文件夹（文件 App 里选文件夹，书签保存，重启还在）

struct MountedFolder: Identifiable, Codable {
    let name: String
    let bookmark: Data
    var id: String { name + "\(bookmark.count)" }
    var url: URL? {
        // 复制式挂载存在 Shu 自己的挂载目录，重装后容器路径会变，
        // 书签解析失败时按名字到挂载目录里找
        let local = FileStore.documents
            .appendingPathComponent("挂载文件夹", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        var stale = false
        if let resolved = try? URL(resolvingBookmarkData: bookmark,
                                   options: [.withoutUI],
                                   relativeTo: nil,
                                   bookmarkDataIsStale: &stale),
           FileManager.default.fileExists(atPath: resolved.path) {
            MountedFolders.keepScope(resolved)
            return resolved
        }
        if FileManager.default.fileExists(atPath: local.path) { return local }
        return nil
    }
}

enum MountedFolders {
    private static let key = "mountedFolders"

    static func load() -> [MountedFolder] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([MountedFolder].self, from: data) else { return [] }
        return list
    }

    // 参考 LocalMount：挂载期间保持安全作用域开启，不立刻 stop
    static var activeScopes: [String: URL] = [:]

    static func keepScope(_ url: URL) {
        if activeScopes[url.path] == nil,
           url.startAccessingSecurityScopedResource() {
            activeScopes[url.path] = url
        }
    }

    static func add(_ url: URL) -> Bool {
        keepScope(url)
        guard let bookmark = try? url.bookmarkData(options: [],
                                                   includingResourceValuesForKeys: nil,
                                                   relativeTo: nil) else { return false }
        var list = load().filter { $0.name != url.lastPathComponent }
        list.append(MountedFolder(name: url.lastPathComponent, bookmark: bookmark))
        save(list)
        return true
    }

    // 复制式挂载：系统选择器把文件夹复制进来，存到 Shu 的挂载目录再登记。
    // 原地挂载在侧载签名下点开选择器就闪退，复制式不依赖安全作用域权限。
    static func addCopy(_ url: URL) -> Bool {
        let fm = FileManager.default
        let root = FileStore.documents.appendingPathComponent("挂载文件夹", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let dest = FileStore.uniqueURL(in: root, name: url.lastPathComponent)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // iCloud 文件夹先触发全部文件下载，再协调复制
        if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.isUbiquitousItemKey]) {
            for case let item as URL in en {
                try? fm.startDownloadingUbiquitousItem(at: item)
            }
        }
        var coordError: NSError?
        var copyOK = false
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { readURL in
            copyOK = (try? fm.copyItem(at: readURL, to: dest)) != nil
        }
        if !copyOK {
            // 协调复制失败时逐个文件复制，能拷多少是多少
            try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
            if let en = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey]) {
                for case let item as URL in en {
                    let rel = item.path.replacingOccurrences(of: url.path + "/", with: "")
                    let target = dest.appendingPathComponent(rel)
                    let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                    if isDir {
                        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
                    } else {
                        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? fm.copyItem(at: item, to: target)
                    }
                }
            }
            copyOK = fm.fileExists(atPath: dest.path)
        }
        if !copyOK { return false }
        guard let bookmark = try? dest.bookmarkData(options: [],
                                                    includingResourceValuesForKeys: nil,
                                                    relativeTo: nil) else { return false }
        var list = load().filter { $0.name != dest.lastPathComponent }
        list.append(MountedFolder(name: dest.lastPathComponent, bookmark: bookmark))
        save(list)
        return true
    }

    // 挂载一组文件：企业证书下选文件夹类型会闪退，改选文件多选，
    // 复制进挂载目录下以 name 命名的文件夹并登记。
    static func addCopyFiles(_ urls: [URL], name: String) -> Bool {
        let fm = FileManager.default
        let root = FileStore.documents.appendingPathComponent("挂载文件夹", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let dest = FileStore.uniqueURL(in: root, name: name.isEmpty ? "挂载文件夹" : name)
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        var ok = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let target = FileStore.uniqueURL(in: dest, name: url.lastPathComponent)
            if (try? fm.copyItem(at: url, to: target)) != nil { ok += 1 }
        }
        guard ok > 0,
              let bookmark = try? dest.bookmarkData(options: [],
                                                    includingResourceValuesForKeys: nil,
                                                    relativeTo: nil) else { return false }
        var list = load().filter { $0.name != dest.lastPathComponent }
        list.append(MountedFolder(name: dest.lastPathComponent, bookmark: bookmark))
        save(list)
        return true
    }

    static func remove(at offsets: IndexSet) {
        var list = load()
        list.remove(atOffsets: offsets)
        save(list)
    }

    private static func save(_ list: [MountedFolder]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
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
                FileThumbnail(entry: entry, size: 64)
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


// 系统文件夹选择器：直接用 UIKit 从最上层页面弹出，不走 SwiftUI sheet，
// 避免菜单还没收起就呈现选择器导致的闪退/无反应。失败回调 nil 并说明。
enum FolderPickerPresenter {
    static func present(onPick: @escaping (URL?) -> Void) {
        DocPicker.present(types: [.item], multiple: true) { urls in
            onPick(urls.first)
        }
    }
}

// 直接用系统文档选择器（复制模式），和导入文件同一条路。
// 企业证书签名下 SwiftUI fileImporter 选完不回结果，改走这里。
enum DocPicker {
    private static var delegate: PickerDelegate?

    static func present(types: [UTType], multiple: Bool, asCopy: Bool = true, directory: URL? = nil, onPick: @escaping ([URL]) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let top = topViewController(), top.view.window != nil else {
                onPick([])
                return
            }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
            picker.allowsMultipleSelection = multiple
            if let directory { picker.directoryURL = directory }
            let handler = PickerDelegate { urls in
                delegate = nil
                onPick(urls)
            }
            delegate = handler
            picker.delegate = handler
            top.present(picker, animated: true)
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
            ?? scenes.flatMap { $0.windows }.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        let completion: ([URL]) -> Void
        init(completion: @escaping ([URL]) -> Void) { self.completion = completion }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completion(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            completion([])
        }
    }
}
