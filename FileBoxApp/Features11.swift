import SwiftUI

// MARK: - 工作区自定义分组

struct FileGroup: Identifiable, Codable {
    var id = UUID()
    var name: String
    var paths: [String] = []   // 相对 Documents 的路径
}

enum FileGroups {
    private static let key = "fileGroups"
    static func load() -> [FileGroup] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([FileGroup].self, from: data) else { return [] }
        return list
    }
    static func save(_ list: [FileGroup]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
    static func relativePath(_ url: URL) -> String {
        let docs = FileStore.documents.path
        if url.path.hasPrefix(docs + "/") {
            return String(url.path.dropFirst(docs.count + 1))
        }
        return url.path
    }
    static func url(for path: String) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return FileStore.documents.appendingPathComponent(path)
    }
}

struct WorkspaceView: View {
    @State private var groups: [FileGroup] = FileGroups.load()
    @State private var showNew = false
    @State private var newName = ""
    @State private var renaming: FileGroup?
    @State private var renameText = ""

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if groups.isEmpty {
                    VStack(spacing: 14) {
                        ShuFolderIcon(symbol: "folder.badge.plus")
                        Text("还没有分组").foregroundStyle(.primary)
                        Text("建一个分组，把常用的文件放一起，重启和覆盖安装都保留。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("新建分组") { showNew = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 36)
                    .padding(.horizontal, 24)
                }
                ForEach(groups) { group in
                    NavigationLink {
                        GroupDetailView(groupID: group.id)
                    } label: {
                        HStack(spacing: 16) {
                            ShuFolderIcon(symbol: "folder")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.name).foregroundStyle(.primary)
                                Text("\(validCount(group)) 项")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("重命名") {
                            renaming = group
                            renameText = group.name
                        }
                        Button("删除分组", role: .destructive) {
                            groups.removeAll { $0.id == group.id }
                            FileGroups.save(groups)
                        }
                    }
                    Divider().padding(.leading, 80)
                }
                Button {
                    showNew = true
                } label: {
                    HStack(spacing: 16) {
                        ShuFolderIcon(symbol: "folder.badge.plus")
                        Text("新建分组").foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 80)
            }
            .padding(.horizontal, 14)
        }
        .onAppear { groups = FileGroups.load() }
        .alert("新建分组", isPresented: $showNew) {
            TextField("分组名", text: $newName)
            Button("创建") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                newName = ""
                guard !name.isEmpty else { return }
                groups.append(FileGroup(name: name))
                FileGroups.save(groups)
            }
            Button("取消", role: .cancel) { newName = "" }
        }
        .alert("重命名分组", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("分组名", text: $renameText)
            Button("保存") {
                let name = renameText.trimmingCharacters(in: .whitespaces)
                if let renaming, !name.isEmpty,
                   let idx = groups.firstIndex(where: { $0.id == renaming.id }) {
                    groups[idx].name = name
                    FileGroups.save(groups)
                }
                renaming = nil
            }
            Button("取消", role: .cancel) { renaming = nil }
        }
    }

    func validCount(_ group: FileGroup) -> Int {
        group.paths.filter { FileManager.default.fileExists(atPath: FileGroups.url(for: $0).path) }.count
    }
}

struct GroupDetailView: View {
    let groupID: UUID
    @State private var group: FileGroup?
    @State private var previewURL: URL?
    @State private var showPicker = false
    @State private var message: String?

    var body: some View {
        List {
            if let group {
                if group.paths.isEmpty {
                    Text("分组里还没有文件。点右上角加号，从 Shu 文件里多选加入。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(group.paths, id: \.self) { path in
                    let url = FileGroups.url(for: path)
                    if FileManager.default.fileExists(atPath: url.path) {
                        let entry = FileEntry(url: url)
                        if entry.isDirectory {
                            NavigationLink {
                                FolderView(dir: url, title: entry.name)
                            } label: {
                                fileRow(entry)
                            }
                        } else {
                            Button { previewURL = url } label: { fileRow(entry) }
                                .buttonStyle(.plain)
                                .contextMenu { fileMenu(url) }
                        }
                    } else {
                        Label("\(url.lastPathComponent)（文件已不存在）", systemImage: "questionmark.folder")
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    removePaths(at: offsets)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .navigationTitle(group?.name ?? "分组")
        .toolbar {
            Button { showPicker = true } label: { Image(systemName: "plus") }
        }
        .sheet(isPresented: $showPicker) {
            GroupFilePicker { urls in
                addFiles(urls)
            }
        }
        .sheet(item: $previewURL) { url in
            PreviewSheet(url: url)
        }
        .alert("提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
        .onAppear { reload() }
    }

    func fileRow(_ entry: FileEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.icon)
                .font(.system(size: 26))
                .foregroundStyle(.blue)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).lineLimit(1).foregroundStyle(.primary)
                Text(entry.subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    func fileMenu(_ url: URL) -> some View {
        Button("预览") { previewURL = url }
        ShareLink(item: url) { Text("分享") }
        if ArchiveEngine.isArchive(url) {
            Button("解压到 Shu 文件") {
                Task.detached(priority: .userInitiated) {
                    let dest = FileStore.documents.appendingPathComponent(
                        url.deletingPathExtension().lastPathComponent + " 解压", isDirectory: true)
                    let (_, note) = ArchiveEngine.extract(file: url, password: nil, to: dest)
                    await MainActor.run {
                        message = note
                    }
                }
            }
        }
        Button("从分组移出", role: .destructive) {
            removePath(FileGroups.relativePath(url))
        }
    }

    func reload() {
        group = FileGroups.load().first { $0.id == groupID }
    }

    func saveGroup(_ updated: FileGroup) {
        var all = FileGroups.load()
        if let idx = all.firstIndex(where: { $0.id == updated.id }) {
            all[idx] = updated
            FileGroups.save(all)
        }
        group = updated
    }

    func addFiles(_ urls: [URL]) {
        guard var current = group else { return }
        for url in urls {
            let rel = FileGroups.relativePath(url)
            if !current.paths.contains(rel) {
                current.paths.append(rel)
            }
        }
        saveGroup(current)
        message = "已加入 \(urls.count) 项"
    }

    func removePaths(at offsets: IndexSet) {
        guard var current = group else { return }
        current.paths.remove(atOffsets: offsets)
        saveGroup(current)
    }

    func removePath(_ path: String) {
        guard var current = group else { return }
        current.paths.removeAll { $0 == path }
        saveGroup(current)
    }
}

// 从 Shu 文件多选加入分组
struct GroupFilePicker: View {
    @Environment(\.dismiss) private var dismiss
    var onPick: ([URL]) -> Void
    @State private var selected: Set<String> = []
    @State private var files: [URL] = []

    var body: some View {
        NavigationStack {
            List(files, id: \.path) { url in
                let entry = FileEntry(url: url)
                Button {
                    if selected.contains(url.path) {
                        selected.remove(url.path)
                    } else {
                        selected.insert(url.path)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected.contains(url.path) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(url.path) ? .blue : .secondary)
                        Image(systemName: entry.icon)
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).lineLimit(1).foregroundStyle(.primary)
                            Text(FileGroups.relativePath(url))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("加入分组")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加入 \(selected.count) 项") {
                        onPick(files.filter { selected.contains($0.path) })
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
            .onAppear {
                files = allShuFiles()
            }
        }
    }

    func allShuFiles() -> [URL] {
        var result: [URL] = []
        let docs = FileStore.documents
        if let en = FileManager.default.enumerator(
            at: docs,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) {
            for case let url as URL in en {
                if en.level > 3 { en.skipDescendants(); continue }
                result.append(url)
            }
        }
        return result.sorted {
            let aDir = FileEntry(url: $0).isDirectory
            let bDir = FileEntry(url: $1).isDirectory
            if aDir != bDir { return aDir }
            return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }
}
