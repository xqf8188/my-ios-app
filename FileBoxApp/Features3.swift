import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI

// MARK: - 分类（照原版排版：指南页分类列表）

struct FileCategory: Identifiable {
    let name: String
    let icon: String
    let extensions: Set<String>
    var id: String { name }
}

enum Categories {
    static let all: [FileCategory] = [
        FileCategory(name: "最近导入", icon: "tray.and.arrow.down.fill", extensions: []),
        FileCategory(name: "下载", icon: "arrow.down.circle.fill", extensions: []),
        FileCategory(name: "图片", icon: "photo.fill",
                     extensions: ["jpg", "jpeg", "png", "gif", "heic", "heics", "webp", "bmp", "tiff", "svg", "ico", "psd"]),
        FileCategory(name: "音频", icon: "music.note",
                     extensions: ["mp3", "m4a", "wav", "flac", "aac", "ogg", "aiff"]),
        FileCategory(name: "视频", icon: "film.fill",
                     extensions: ["mp4", "mov", "mkv", "avi", "webm", "m4v"]),
        FileCategory(name: "文稿", icon: "doc.fill",
                     extensions: ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "rtf", "pages", "numbers", "key"]),
        FileCategory(name: "工具配置", icon: "wrench.and.screwdriver.fill",
                     extensions: ["conf", "cfg", "ini", "yaml", "yml", "toml", "plist"]),
        FileCategory(name: "电子书", icon: "book.fill",
                     extensions: ["epub", "mobi", "azw", "azw3", "fb2", "chm"]),
        FileCategory(name: "脚本配置", icon: "chevron.left.forwardslash.chevron.right",
                     extensions: ["js", "py", "sh", "lua", "json", "xml", "html", "css", "swift", "dart"]),
        FileCategory(name: "压缩文档", icon: "archivebox.fill",
                     extensions: ["zip","rar","7z","tar","tgz","gz","bz","bz2","tbz","xz","txz","xar","xip","lz4","tlz","cpio","cpgz","zst","br","iso","udf","nrg","cab","wim","dmg","vhd","vmdk","qcow","qcow2","deb","rpm","crx","xpi","ar","001","ipa","apk"]),
        FileCategory(name: "镜像文件", icon: "opticaldiscdrive.fill",
                     extensions: ["iso", "dmg", "img", "vmdk", "qcow2"]),
    ]

    static func allFiles() -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        if let enumerator = fm.enumerator(at: FileStore.documents,
                                          includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in enumerator {
                let isFile = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if isFile { result.append(file) }
            }
        }
        return result
    }

    static func files(for category: FileCategory) -> [URL] {
        let files = allFiles()
        switch category.name {
        case "最近导入":
            return files.sorted {
                let da = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let db = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return da > db
            }
        case "下载":
            let dir = FileStore.documents.appendingPathComponent("下载")
            return FileViewSettings.sortedURLs(files.filter { $0.path.hasPrefix(dir.path) })
        default:
            return FileViewSettings.sortedURLs(
                files.filter { category.extensions.contains($0.pathExtension.lowercased()) })
        }
    }
}

struct GuideView: View {
    @ObservedObject private var settings = FileViewSettingsStore.shared
    @State private var segment = 0
    @State private var searchText = ""
    @State private var counts: [String: Int] = [:]
    @State private var showImporter = false
    @State private var showMountPicker = false
    @State private var mountedFolders: [Data] = MountedFolders.all
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var importMessage: String?
    @State private var previewURL: URL?
    @State private var showDownload = false
    @State private var downloadURL = ""
    @State private var showScanner = false
    @State private var sortByName = (UserDefaults.standard.object(forKey: "sortByName") as? Bool) ?? true
    @State private var showReorder = false
    @AppStorage("shuAppearanceMode") private var appearanceMode = "system"
    @State private var categoryOrder: [String] =
        UserDefaults.standard.stringArray(forKey: "categoryOrder") ?? []

    // 原版分类符号（照图3：指南针/下载/相机/音符/胶片/文稿/扳手/电子书/Swift鸟/书脊/光盘）
    func symbol(for name: String) -> String {
        switch name {
        case "最近导入": return "safari"
        case "下载": return "arrow.down.circle"
        case "图片": return "camera"
        case "音频": return "music.note"
        case "视频": return "film"
        case "文稿": return "doc"
        case "工具配置": return "wrench.and.screwdriver"
        case "电子书": return "doc"
        case "脚本配置": return "swift"
        case "镜像文件": return "opticaldisc"
        default: return "folder"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if segment != 2 {
                searchBar
            }
            if segment == 2 {
                // Workspace (nanoMuse) owns its own NavigationStack; nesting it
                // inside Shu's stack crashes when a side chat is pushed.
                workspaceList
            } else {
                NavigationStack {
                    Group {
                        if !searchText.isEmpty {
                            searchResults
                        } else if segment == 0 {
                            categoryList
                        } else {
                            externalList
                        }
                    }
                    .navigationBarHidden(true)
                }
            }
        }
        .background { ShuGuideBackground() }
        .onChange(of: segment) { _, newValue in
            if newValue == 2 { searchText = "" }
            UserDefaults.standard.set(newValue == 2, forKey: "shuWorkspaceActive")
        }
        .onAppear {
            UserDefaults.standard.set(segment == 2, forKey: "shuWorkspaceActive")
        }
        .onDisappear {
            UserDefaults.standard.set(false, forKey: "shuWorkspaceActive")
        }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.item],
                          allowsMultipleSelection: true) { result in
                    importFiles(result)
            }
            .photosPicker(isPresented: $showPhotoPicker,
                          selection: $photoItems,
                          matching: .any(of: [.images, .videos]))
            .onChange(of: photoItems) { _, items in
                Task { await importPhotos(items) }
            }
            .sheet(item: $previewURL) { url in
                PreviewSheet(url: url)
            }
            .sheet(isPresented: $showScanner) {
                QRScannerView { code in
                    if code.hasPrefix("http") {
                        downloadURL = code
                        showDownload = true
                    } else {
                        importMessage = code
                    }
                }
            }
            .alert("从网址下载", isPresented: $showDownload) {
                TextField("https://…", text: $downloadURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) { downloadURL = "" }
                Button("下载") { Task { await downloadToDocuments() } }
            } message: {
                Text("文件会保存到 Shu 文件。")
            }
            .alert("新建文件夹", isPresented: $showNewFolder) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) { newFolderName = "" }
                Button("创建") { createFolder() }
            }
            .alert("导入", isPresented: Binding(
                get: { importMessage != nil },
                set: { if !$0 { importMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(importMessage ?? "")
            }
            .onAppear { refreshCounts() }
            .onReceive(NotificationCenter.default.publisher(for: .shuFilesChanged)) { _ in
                refreshCounts()
            }
            .onReceive(NotificationCenter.default.publisher(for: .shuOpenWorkspace)) { _ in
                segment = 2
            }
            .sheet(isPresented: $showReorder) {
                CategoryReorderView(order: $categoryOrder)
            }
    }

    // 顶栏照原版：指南 | Shu 文件/外部数据/工作区 分段 | + 编辑
    var header: some View {
        HStack(spacing: 10) {
            Text("指南")
                .font(.title3)
                .foregroundStyle(.primary)
            Menu {
                Button {
                    appearanceMode = "system"
                } label: {
                    Label("跟随系统", systemImage: appearanceMode == "system" ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                }
                Button {
                    appearanceMode = "light"
                } label: {
                    Label("日间", systemImage: appearanceMode == "light" ? "checkmark.sun.max.fill" : "sun.max")
                }
                Button {
                    appearanceMode = "dark"
                } label: {
                    Label("夜间", systemImage: appearanceMode == "dark" ? "checkmark.moon.fill" : "moon")
                }
            } label: {
                Image(systemName: appearanceMode == "dark" ? "moon" : "sun.max")
                    .font(.system(size: 17))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 0.7))
            }
            Picker("", selection: $segment) {
                Text("Shu 文件").tag(0)
                Text("外部数据").tag(1)
                Text("工作区").tag(2)
            }
            .pickerStyle(.segmented)
            .glassCard(cornerRadius: 10)
            Button {
                DocPicker.present(types: [.item], multiple: true) { urls in if !urls.isEmpty { importFiles(.success(urls)) } }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 0.7))
            }
            .accessibilityLabel("导入文件")
            Menu {
                Button { DocPicker.present(types: [.item], multiple: true) { urls in if !urls.isEmpty { importFiles(.success(urls)) } } } label: {
                    Label("导入文件", systemImage: "square.and.arrow.down")
                }
                Button { showNewFolder = true } label: {
                    Label("新建文件夹", systemImage: "folder.badge.plus")
                }
                Button { showDownload = true } label: {
                    Label("从网址下载", systemImage: "arrow.down.circle")
                }
                Button { showScanner = true } label: {
                    Label("扫二维码", systemImage: "qrcode.viewfinder")
                }
                Button { showPhotoPicker = true } label: {
                    Label("从相册导入", systemImage: "photo.on.rectangle")
                }
                Button {
                    importMessage = ConvertTools.mergePDFs(in: FileStore.documents)
                        ? "PDF 已合并" : "Shu 文件里 PDF 不足 2 个"
                    refreshCounts()
                } label: {
                    Label("合并本文件夹 PDF", systemImage: "doc.on.doc")
                }
                Button { showReorder = true } label: {
                    Label("调整文件夹位置", systemImage: "arrow.up.arrow.down")
                }
                EditMenuExtras()
            } label: {
                Text("编辑")
                    .font(.title3)
                    .foregroundStyle(.primary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, -8)
        .padding(.bottom, 10)
    }

    var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("文件名", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .glassCard(cornerRadius: 10)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // 首页文件夹固定顺序：导入文件不变动位置，手动调整后保存
    var sortedCategories: [FileCategory] {
        let list = Categories.all
        guard !categoryOrder.isEmpty else { return list }
        let ordered = categoryOrder.compactMap { name in list.first { $0.name == name } }
        let rest = list.filter { !categoryOrder.contains($0.name) }
        return ordered + rest
    }

    var categoryList: some View {
        ScrollView {
            if settings.viewMode == "grid" {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)], spacing: 16) {
                    ForEach(sortedCategories) { category in
                        NavigationLink {
                            CategoryListView(category: category)
                        } label: {
                            VStack(spacing: 6) {
                                ShuFolderIcon(symbol: symbol(for: category.name),
                                              books: category.name == "压缩文档")
                                Text(category.name)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("\(counts[category.name] ?? 0) 项")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(sortedCategories) { category in
                        NavigationLink {
                            CategoryListView(category: category)
                        } label: {
                            categoryRow(name: category.name, count: counts[category.name] ?? 0)
                        }
                        .buttonStyle(.plain)
                        rowDivider
                    }
                }
                .padding(.horizontal, 14)
            }
        }
    }

    var rowDivider: some View {
        Divider().padding(.leading, 80)
    }

    func categoryRow(name: String, count: Int) -> some View {
        HStack(spacing: 16) {
            ShuFolderIcon(symbol: symbol(for: name), books: name == "压缩文档")
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text("\(count) 项")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    var externalList: some View {
        List {
            Section("外部数据") {
                NavigationLink {
                    FolderView(dir: FileStore.documents, title: "本机文件")
                } label: {
                    Label("本机文件", systemImage: "iphone")
                }
                NavigationLink {
                    TransferView()
                } label: {
                    Label("局域网 Wi-Fi 传输", systemImage: "wifi")
                }
                NavigationLink {
                    WebDAVListView()
                } label: {
                    Label("WebDAV", systemImage: "server.rack")
                }
                ForEach(mountedFolders, id: \.self) { bookmark in
                    NavigationLink {
                        MountedFolderView(bookmark: bookmark)
                    } label: {
                        Label(MountedFolders.name(for: bookmark), systemImage: "folder.badge.gearshape")
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            MountedFolders.remove(bookmark)
                            mountedFolders = MountedFolders.all
                        } label: { Label("取消挂载", systemImage: "eject") }
                    }
                }
                Button {
                    DocPicker.present(types: [.folder], multiple: false, asCopy: false) { urls in
                        guard let url = urls.first else { return }
                        if MountedFolders.add(url) {
                            mountedFolders = MountedFolders.all
                        } else {
                            importMessage = "挂载失败：这个文件夹没法保存访问权限"
                        }
                    }
                } label: {
                    Label("挂载外部文件夹", systemImage: "folder.badge.plus")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    var workspaceList: some View {
        NanoMuseWorkspaceView()
    }

    var searchResults: some View {
        let matches = Categories.allFiles().filter {
            $0.lastPathComponent.localizedCaseInsensitiveContains(searchText)
        }
        return List(matches, id: \.path) { url in
            Button { previewURL = url } label: {
                HStack {
                    FileThumbnail(entry: FileEntry(url: url), size: 36)
                    VStack(alignment: .leading) {
                        Text(url.lastPathComponent).lineLimit(1)
                        Text(FileEntry(url: url).subtitleText)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .swipeActions {
                Button(role: .destructive) {
                    try? FileManager.default.removeItem(at: url)
                    notifyFilesChanged()
                } label: { Label("删除", systemImage: "trash") }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }







    func downloadToDocuments() async {
        let text = downloadURL.trimmingCharacters(in: .whitespaces)
        downloadURL = ""
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else {
            importMessage = "网址不对"
            return
        }
        do {
            let (temp, response) = try await URLSession.shared.download(from: url)
            var name = response.suggestedFilename ?? url.lastPathComponent
            if name.isEmpty { name = "download" }
            let dest = FileStore.uniqueURL(in: FileStore.documents, name: name)
            try FileManager.default.moveItem(at: temp, to: dest)
            refreshCounts()
            importMessage = "已下载「\(dest.lastPathComponent)」，在最近导入里"
        } catch {
            importMessage = "下载失败：\(error.localizedDescription)"
        }
    }

    func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            importMessage = "导入失败：\(error.localizedDescription)"
        case .success(let urls):
            var ok = 0
            var failed: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let dest = FileStore.uniqueURL(in: FileStore.documents, name: url.lastPathComponent)
                var coordError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
                    do { try FileManager.default.copyItem(at: readURL, to: dest) }
                    catch { copyError = error }
                }
                if copyError == nil && coordError == nil {
                    ok += 1
                } else {
                    failed.append(url.lastPathComponent)
                }
            }
            refreshCounts()
            importMessage = failed.isEmpty
                ? "已导入 \(ok) 个文件，在「最近导入」里"
                : "导入成功 \(ok) 个，失败：\(failed.joined(separator: "、"))"
        }
    }

    func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        var ok = 0
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let name = "相册导入-\(Int(Date().timeIntervalSince1970))-\(ok).\(ext)"
                let dest = FileStore.uniqueURL(in: FileStore.documents, name: name)
                if (try? data.write(to: dest)) != nil { ok += 1 }
            }
        }
        photoItems = []
        refreshCounts()
        importMessage = "已从相册导入 \(ok) 个文件，在「最近导入」里"
    }

    func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        newFolderName = ""
        guard !name.isEmpty else { return }
        let dest = FileStore.uniqueURL(in: FileStore.documents, name: name)
        try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        refreshCounts()
        importMessage = "已新建文件夹「\(dest.lastPathComponent)」"
    }

    func refreshCounts() {
        var result: [String: Int] = ["全部文件": Categories.allFiles().count]
        for category in Categories.all {
            result[category.name] = Categories.files(for: category).count
        }
        counts = result
    }
}

// 指南页背景：原版纯黑底 + 液态玻璃光晕保留
struct ShuGuideBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            (scheme == .dark ? Color.black : Color(white: 0.97))
            Circle().fill(Color.blue.opacity(scheme == .dark ? 0.22 : 0.18))
                .frame(width: 320, height: 320).blur(radius: 80)
                .offset(x: -130, y: -280)
            Circle().fill(Color.purple.opacity(scheme == .dark ? 0.18 : 0.14))
                .frame(width: 300, height: 300).blur(radius: 90)
                .offset(x: 150, y: 60)
        }
        .ignoresSafeArea()
    }
}


struct CategoryListView: View {
    let category: FileCategory
    @ObservedObject private var settings = FileViewSettingsStore.shared
    @State private var files: [URL] = []
    @State private var previewURL: URL?
    @State private var shareURL: URL?
    @State private var message = ""
    @State private var passwordURL: URL?
    @State private var archivePassword = ""
    @State private var busy = false
    @State private var showImporter = false
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var showDownload = false
    @State private var downloadURL = ""
    @State private var showScanner = false
    @State private var showMountPicker = false
    @State private var selecting = false
    @State private var selectedPaths: Set<String> = []
    @State private var showCompressSettings = false

    var body: some View {
        Group {
            if FileViewSettings.gridMode {
                gridBody
            } else {
                listBody
            }
        }
        .sheet(isPresented: $showCompressSettings) {
            NavigationStack { CompressSettingsView() }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack {
                    Button("取消") { selecting = false; selectedPaths = [] }
                    Spacer()
                    Text("已选 \(selectedPaths.count) 个")
                    Spacer()
                    Button("压缩所选") { Task { await compressSelected() } }
                        .disabled(selectedPaths.isEmpty)
                    Button("删除所选", role: .destructive) { deleteSelected() }
                        .disabled(selectedPaths.isEmpty)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { DocPicker.present(types: [.item], multiple: true) { urls in if !urls.isEmpty { importFiles(.success(urls)) } } } label: { Label("导入文件", systemImage: "square.and.arrow.down") }
                    Button { showNewFolder = true } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                    Button { showDownload = true } label: { Label("从网址下载", systemImage: "arrow.down.circle") }
                    Button { showScanner = true } label: { Label("扫二维码", systemImage: "qrcode.viewfinder") }
                    Button { showPhotoPicker = true } label: { Label("从相册导入", systemImage: "photo.on.rectangle") }
                    Button {
                        message = ConvertTools.mergePDFs(in: FileStore.documents)
                            ? "PDF 已合并" : "Shu 文件里 PDF 不足 2 个"
                        files = Categories.files(for: category)
                    } label: { Label("合并本文件夹 PDF", systemImage: "doc.on.doc") }
                    EditMenuExtras()
                } label: {
                    Image(systemName: "plus").font(.title3)
                }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item],
                      allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems,
                      matching: .any(of: [.images, .videos]))
        .onChange(of: photoItems) { _, items in
            Task { await importPhotos(items) }
        }
        .sheet(isPresented: $showScanner) {
            QRScannerView { code in
                if code.hasPrefix("http") {
                    downloadURL = code
                    showDownload = true
                } else {
                    message = code
                }
            }
        }
        .alert("新建文件夹", isPresented: $showNewFolder) {
            TextField("文件夹名称", text: $newFolderName)
            Button("取消", role: .cancel) { newFolderName = "" }
            Button("创建") {
                let name = newFolderName.trimmingCharacters(in: .whitespaces)
                newFolderName = ""
                if !name.isEmpty {
                    try? FileManager.default.createDirectory(
                        at: FileStore.uniqueURL(in: FileStore.documents, name: name),
                        withIntermediateDirectories: true)
                    message = "已新建文件夹「\(name)」"
                }
            }
        }
        .alert("从网址下载", isPresented: $showDownload) {
            TextField("https://…", text: $downloadURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { downloadURL = "" }
            Button("下载") { Task { await downloadToDocuments() } }
        } message: {
            Text("文件会保存到 Shu 文件。")
        }
    }

    func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            message = "导入失败：\(error.localizedDescription)"
        case .success(let urls):
            var ok = 0
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let dest = FileStore.uniqueURL(in: FileStore.documents, name: url.lastPathComponent)
                var coordError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
                    do { try FileManager.default.copyItem(at: readURL, to: dest) }
                    catch { copyError = error }
                }
                if copyError == nil && coordError == nil { ok += 1 }
            }
            files = Categories.files(for: category)
            message = "已导入 \(ok) 个文件"
        }
    }

    func importPhotos(_ items: [PhotosPickerItem]) async {
        var ok = 0
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let dest = FileStore.uniqueURL(in: FileStore.documents,
                                               name: "相册导入-\(Int(Date().timeIntervalSince1970))-\(ok).\(ext)")
                if (try? data.write(to: dest)) != nil { ok += 1 }
            }
        }
        photoItems = []
        files = Categories.files(for: category)
        message = "已从相册导入 \(ok) 个文件"
    }

    func downloadToDocuments() async {
        let text = downloadURL.trimmingCharacters(in: .whitespaces)
        downloadURL = ""
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else {
            message = "网址不对"
            return
        }
        do {
            let (temp, response) = try await URLSession.shared.download(from: url)
            var name = response.suggestedFilename ?? url.lastPathComponent
            if name.isEmpty { name = "download" }
            let dest = FileStore.uniqueURL(in: FileStore.documents, name: name)
            try FileManager.default.moveItem(at: temp, to: dest)
            files = Categories.files(for: category)
            message = "已下载「\(dest.lastPathComponent)」"
        } catch {
            message = "下载失败：\(error.localizedDescription)"
        }
    }

    var gridBody: some View {
        ScrollView {
            if files.isEmpty {
                Text("暂无文件").foregroundStyle(.secondary).padding()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)], spacing: 12) {
                ForEach(files, id: \.path) { url in
                    Button {
                        if selecting { toggleSelect(url) } else { previewURL = url }
                    } label: {
                        FileGridCell(entry: FileEntry(url: url), selecting: selecting,
                                     selected: selectedPaths.contains(url.path))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            selecting = true
                            selectedPaths.insert(url.path)
                        } label: { Label("选择", systemImage: "checkmark.circle") }
                        Button { previewURL = url } label: { Label("预览", systemImage: "eye") }
                        Button { shareURL = url } label: { Label("分享 / 导出", systemImage: "square.and.arrow.up") }
                        CompressMenuItems(onCompress: { Task { await compress(url) } },
                                          onSettings: { showCompressSettings = true })
                        if ArchiveEngine.isArchive(url) {
                            Button { Task { await extract(url, password: nil) } } label: { Label("解压到这里", systemImage: "doc.zipper") }
                            Button { passwordURL = url } label: { Label("输入密码解压", systemImage: "lock.open") }
                        }
                        Button(role: .destructive) {
                            try? FileManager.default.removeItem(at: url)
                            files = Categories.files(for: category)
                        } label: { Label("删除", systemImage: "trash") }
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .liquidGlassBackground()
        .navigationTitle(category.name)
        .sheet(item: $previewURL) { url in PreviewSheet(url: url) }
        .sheet(item: $shareURL) { url in ShuShareSheet(url: url) }
        .alert("输入解压密码", isPresented: Binding(
            get: { passwordURL != nil },
            set: { if !$0 { passwordURL = nil } })) {
            SecureField("密码（支持中文）", text: $archivePassword)
            Button("取消", role: .cancel) { passwordURL = nil; archivePassword = "" }
            Button("解压") {
                if let url = passwordURL {
                    let pw = archivePassword
                    passwordURL = nil; archivePassword = ""
                    Task { await extract(url, password: pw) }
                }
            }
        }
        .alert("提示", isPresented: Binding(
            get: { !message.isEmpty },
            set: { if !$0 { message = "" } })) {
            Button("好的", role: .cancel) { message = "" }
        } message: { Text(message) }
        .overlay { if busy { ProgressView("处理中…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .onAppear { files = Categories.files(for: category) }
        .onReceive(NotificationCenter.default.publisher(for: .shuFilesChanged)) { _ in
            files = Categories.files(for: category)
        }
        .onChange(of: settings.sortField) { _, _ in files = Categories.files(for: category) }
        .onChange(of: settings.sortAscending) { _, _ in files = Categories.files(for: category) }
    }

    var listBody: some View {
        List {
            if files.isEmpty {
                Text("暂无文件").foregroundStyle(.secondary)
            }
            ForEach(files, id: \.path) { url in
                Button {
                    if selecting { toggleSelect(url) } else { previewURL = url }
                } label: {
                    HStack(spacing: 12) {
                        VStack(spacing: 4) {
                            FileThumbnail(entry: FileEntry(url: url), size: 36)
                            if selecting {
                                SelectionCircle(selected: selectedPaths.contains(url.path))
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(url.lastPathComponent).lineLimit(1)
                            Text(FileEntry(url: url).subtitleText)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        selecting = true
                        selectedPaths.insert(url.path)
                    } label: { Label("选择", systemImage: "checkmark.circle") }
                    Button { previewURL = url } label: { Label("预览", systemImage: "eye") }
                    Button { shareURL = url } label: { Label("分享 / 导出", systemImage: "square.and.arrow.up") }
                    CompressMenuItems(onCompress: { Task { await compress(url) } },
                                      onSettings: { showCompressSettings = true })
                    if ArchiveEngine.isArchive(url) {
                        Button { Task { await extract(url, password: nil) } } label: { Label("解压到这里", systemImage: "doc.zipper") }
                        Button { passwordURL = url } label: { Label("输入密码解压", systemImage: "lock.open") }
                    }
                    if AssetExtractor.canExtract(url) {
                        Button { Task { await extractAssets(url) } } label: { Label("提取内嵌素材/帧", systemImage: "photo.stack") }
                    }
                    let formats = FileConverter.formats(for: url)
                    if !formats.isEmpty {
                        Menu {
                            ForEach(formats, id: \.self) { format in
                                Button(format) { Task { await convert(url, format: format) } }
                            }
                        } label: { Label("转换格式", systemImage: "arrow.triangle.2.circlepath") }
                    }
                    Button(role: .destructive) {
                        try? FileManager.default.removeItem(at: url)
                        files = Categories.files(for: category)
                    } label: { Label("删除", systemImage: "trash") }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        try? FileManager.default.removeItem(at: url)
                        files = Categories.files(for: category)
                        notifyFilesChanged()
                    } label: { Label("删除", systemImage: "trash") }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .liquidGlassBackground()
        .navigationTitle(category.name)
        .sheet(item: $previewURL) { url in PreviewSheet(url: url) }
        .sheet(item: $shareURL) { url in ShuShareSheet(url: url) }
        .alert("输入解压密码", isPresented: Binding(
            get: { passwordURL != nil },
            set: { if !$0 { passwordURL = nil } })) {
            SecureField("密码（支持中文）", text: $archivePassword)
            Button("取消", role: .cancel) { passwordURL = nil; archivePassword = "" }
            Button("解压") {
                if let url = passwordURL {
                    let pw = archivePassword
                    passwordURL = nil; archivePassword = ""
                    Task { await extract(url, password: pw) }
                }
            }
        } message: {
            Text("zip / rar 带密码时在这里输入，多卷分卷会自动合并同目录分卷。")
        }
        .alert("提示", isPresented: Binding(
            get: { !message.isEmpty },
            set: { if !$0 { message = "" } })) {
            Button("好的", role: .cancel) { message = "" }
        } message: { Text(message) }
        .overlay { if busy { ProgressView("处理中…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .onAppear { files = Categories.files(for: category) }
        .onReceive(NotificationCenter.default.publisher(for: .shuFilesChanged)) { _ in
            files = Categories.files(for: category)
        }
        .onChange(of: settings.sortField) { _, _ in files = Categories.files(for: category) }
        .onChange(of: settings.sortAscending) { _, _ in files = Categories.files(for: category) }
    }

    func toggleSelect(_ url: URL) {
        if selectedPaths.contains(url.path) {
            selectedPaths.remove(url.path)
        } else {
            selectedPaths.insert(url.path)
        }
    }

    func deleteSelected() {
        for path in selectedPaths {
            try? FileManager.default.removeItem(atPath: path)
        }
        selecting = false
        selectedPaths = []
        files = Categories.files(for: category)
        notifyFilesChanged()
    }

    func compressSelected() async {
        busy = true
        defer { busy = false }
        let sources = selectedPaths.map { URL(fileURLWithPath: $0) }
        let result = await Task.detached(priority: .userInitiated) {
            Compressor.compress(sources: sources, in: FileStore.documents)
        }.value
        selecting = false
        selectedPaths = []
        files = Categories.files(for: category)
        message = result.1
    }

    func extract(_ url: URL, password: String?) async {
        busy = true
        defer { busy = false }
        let dest = FileStore.uniqueURL(in: url.deletingLastPathComponent(),
                                       name: ArchiveEngine.stripExt(url.lastPathComponent) + " 解压")
        let result = await Task.detached(priority: .userInitiated) {
            ArchiveEngine.extract(file: url, password: password, to: dest)
        }.value
        files = Categories.files(for: category)
        message = result.0 > 0 ? "\(result.1)，在「\(dest.lastPathComponent)」文件夹里" : result.1
    }

    func compress(_ url: URL) async {
        busy = true
        defer { busy = false }
        let dir = url.deletingLastPathComponent()
        let result = await Task.detached(priority: .userInitiated) {
            Compressor.compress(source: url, in: dir)
        }.value
        files = Categories.files(for: category)
        message = result.1
    }

    func extractAssets(_ url: URL) async {
        busy = true
        defer { busy = false }
        let dest = FileStore.uniqueURL(in: url.deletingLastPathComponent(),
                                       name: ArchiveEngine.stripExt(url.lastPathComponent) + " 素材")
        let result = await Task.detached(priority: .userInitiated) {
            AssetExtractor.extractAssets(url, to: dest)
        }.value
        files = Categories.files(for: category)
        message = result.0 > 0 ? "\(result.1)，在「\(dest.lastPathComponent)」文件夹里" : result.1
    }

    func convert(_ url: URL, format: String) async {
        busy = true
        defer { busy = false }
        let result = await FileConverter.convert(url, to: format, in: url.deletingLastPathComponent())
        files = Categories.files(for: category)
        message = result.1
    }
}

// MARK: - 下载管理（照原版排版：活动任务 / 未完成，菜单五项）

struct DownloadItem: Identifiable, Codable {
    var id = UUID()
    var urlString: String
    var filename: String
    var state: String = "等待中" // 下载中 / 已暂停 / 已完成 / 失败
    var progress: Double = 0
    var resumeData: Data?
}

final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()
    @Published var items: [DownloadItem] = []
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    private lazy var session: URLSession = {
        URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }()
    private var storeURL: URL {
        FileStore.documents.appendingPathComponent(".downloads.json")
    }

    override init() {
        super.init()
        if let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) {
            items = saved.map {
                var item = $0
                if item.state == "下载中" { item.state = "已暂停" }
                return item
            }
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: storeURL)
        }
    }

    func add(urlString: String) {
        let text = urlString.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return }
        var name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        if name.isEmpty { name = "download" }
        let item = DownloadItem(urlString: text, filename: name)
        items.insert(item, at: 0)
        save()
        start(item.id)
    }

    func start(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              let url = URL(string: items[index].urlString) else { return }
        let task: URLSessionDownloadTask
        if let resume = items[index].resumeData {
            task = session.downloadTask(withResumeData: resume)
            items[index].resumeData = nil
        } else {
            task = session.downloadTask(with: url)
        }
        task.taskDescription = id.uuidString
        tasks[id] = task
        items[index].state = "下载中"
        save()
        task.resume()
    }

    func pause(_ id: UUID) {
        tasks[id]?.cancel(byProducingResumeData: { [weak self] data in
            DispatchQueue.main.async {
                guard let self, let index = self.items.firstIndex(where: { $0.id == id }) else { return }
                self.items[index].resumeData = data
                self.items[index].state = "已暂停"
                self.save()
            }
        })
        tasks[id] = nil
    }

    func startAll() {
        for item in items where item.state != "已完成" && item.state != "下载中" {
            start(item.id)
        }
    }

    func pauseAll() {
        for item in items where item.state == "下载中" {
            pause(item.id)
        }
    }

    func clearAll() {
        for item in items { tasks[item.id]?.cancel() }
        tasks = [:]
        items = []
        save()
    }

    func remove(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        items.removeAll { $0.id == id }
        save()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let desc = downloadTask.taskDescription,
              let id = UUID(uuidString: desc),
              totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        DispatchQueue.main.async {
            if let index = self.items.firstIndex(where: { $0.id == id }) {
                self.items[index].progress = progress
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let desc = downloadTask.taskDescription,
              let id = UUID(uuidString: desc) else { return }
        DispatchQueue.main.async {
            guard let index = self.items.firstIndex(where: { $0.id == id }) else { return }
            var name = downloadTask.response?.suggestedFilename ?? self.items[index].filename
            if name.isEmpty { name = "download" }
            let dir = FileStore.documents.appendingPathComponent("下载")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = FileStore.uniqueURL(in: dir, name: name)
            try? FileManager.default.moveItem(at: location, to: dest)
            self.items[index].filename = dest.lastPathComponent
            self.items[index].state = "已完成"
            self.items[index].progress = 1
            self.tasks[id] = nil
            self.save()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error,
              let desc = task.taskDescription,
              let id = UUID(uuidString: desc) else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        DispatchQueue.main.async {
            if let index = self.items.firstIndex(where: { $0.id == id }),
               self.items[index].state == "下载中" {
                self.items[index].state = "失败"
                self.save()
            }
        }
    }
}

struct DownloadView: View {
    @ObservedObject private var manager = DownloadManager.shared
    @AppStorage("clipboardDetect") private var clipboardDetect = true
    @State private var showNew = false
    @State private var newURL = ""
    @State private var clipboardURL = ""

    var body: some View {
        NavigationStack {
            List {
                Section("活动任务") {
                    let active = manager.items.filter { $0.state == "下载中" }
                    if active.isEmpty {
                        Text("暂无下载任务").foregroundStyle(.secondary)
                    }
                    ForEach(active) { item in row(item) }
                }
                Section("未完成") {
                    let pending = manager.items.filter { $0.state != "下载中" && $0.state != "已完成" }
                    if pending.isEmpty {
                        Text("暂无").foregroundStyle(.secondary)
                    }
                    ForEach(pending) { item in row(item) }
                }
                Section("已完成") {
                    let done = manager.items.filter { $0.state == "已完成" }
                    if done.isEmpty {
                        Text("暂无").foregroundStyle(.secondary)
                    }
                    ForEach(done) { item in row(item) }
                }
            }
            .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .liquidGlassBackground()
            .navigationTitle("下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showNew = true } label: { Label("新建下载", systemImage: "plus") }
                        Button { manager.startAll() } label: { Label("全部开始", systemImage: "play") }
                        Button { manager.pauseAll() } label: { Label("全部暂停", systemImage: "pause") }
                        Button(role: .destructive) { manager.clearAll() } label: {
                            Label("清空任务", systemImage: "trash")
                        }
                        Button {
                            if let url = URL(string: newURL), url.scheme?.hasPrefix("http") == true {
                                UIApplication.shared.open(url)
                            } else {
                                showNew = true
                            }
                        } label: { Label("打开链接", systemImage: "safari") }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .alert("新建下载", isPresented: $showNew) {
                TextField("请输入 HTTP 链接", text: $newURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) { newURL = "" }
                Button("开始下载") {
                    manager.add(urlString: newURL)
                    newURL = ""
                }
            }
            .onAppear {
                if clipboardDetect,
                   let text = UIPasteboard.general.string,
                   text.hasPrefix("http"),
                   !manager.items.contains(where: { $0.urlString == text }) {
                    clipboardURL = text
                    newURL = text
                }
            }
            .alert("剪贴板中的链接", isPresented: Binding(
                get: { !clipboardURL.isEmpty },
                set: { if !$0 { clipboardURL = "" } })) {
                Button("取消", role: .cancel) { clipboardURL = "" }
                Button("下载") {
                    manager.add(urlString: clipboardURL)
                    clipboardURL = ""
                }
            } message: {
                Text(clipboardURL)
            }
        }
    }

    func row(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.filename).lineLimit(1)
            Text(item.urlString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if item.state == "下载中" || item.state == "已暂停" {
                ProgressView(value: item.progress)
            }
            Text("\(item.state) \(Int(item.progress * 100))%")
                .font(.caption).foregroundStyle(.secondary)
        }
        .contextMenu {
            if item.state == "下载中" {
                Button { manager.pause(item.id) } label: { Label("暂停", systemImage: "pause") }
            } else if item.state != "已完成" {
                Button { manager.start(item.id) } label: { Label("继续", systemImage: "play") }
            }
            Button(role: .destructive) { manager.remove(item.id) } label: {
                Label("删除任务", systemImage: "trash")
            }
        }
        .swipeActions {
            Button(role: .destructive) { manager.remove(item.id) } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

// MARK: - 更多（照原版排版：设置列表）

struct MoreView: View {
    @AppStorage("clipboardDetect") private var clipboardDetect = true
    @AppStorage("sortOption") private var sortOption = "添加时间 ↑"
    @AppStorage("htmlPreview") private var htmlPreview = "源码"
    @AppStorage("imageConvertQuality") private var imageQuality = "50%"
    @AppStorage("gifQuality") private var gifQuality = "质量高"
    @AppStorage("gifColor") private var gifColor = "全彩"
    @State private var showReset = false
    @State private var cacheText = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $clipboardDetect) {
                        HStack {
                            Text("剪贴板探测")
                            Spacer()
                            Text("链接").foregroundStyle(.secondary)
                        }
                    }
                    pickerRow("文件排序", selection: $sortOption,
                              options: ["添加时间 ↑", "添加时间 ↓", "名称 ↑", "名称 ↓", "大小 ↑", "大小 ↓"])
                        .onChange(of: sortOption) { _, value in
                            let store = FileViewSettingsStore.shared
                            switch value {
                            case "添加时间 ↑": store.sortField = "创建日期"; store.sortAscending = true
                            case "添加时间 ↓": store.sortField = "创建日期"; store.sortAscending = false
                            case "名称 ↑": store.sortField = "名称"; store.sortAscending = true
                            case "名称 ↓": store.sortField = "名称"; store.sortAscending = false
                            case "大小 ↑": store.sortField = "大小"; store.sortAscending = true
                            default: store.sortField = "大小"; store.sortAscending = false
                            }
                        }
                    pickerRow("HTML 预览", selection: $htmlPreview, options: ["源码", "网页"])
                    pickerRow("图片转换", selection: $imageQuality,
                              options: ["25%", "50%", "75%", "100%"])
                    pickerRow("GIF 质量", selection: $gifQuality,
                              options: ["质量低", "质量中", "质量高", "质量极高", "质量最佳"])
                    pickerRow("GIF 颜色", selection: $gifColor, options: ["全彩", "彩色", "灰度", "黑白"])
                }
                Section {
                    Button(role: .destructive) { showReset = true } label: {
                        HStack {
                            Text("重置Shu").foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink {
                        CacheView()
                    } label: {
                        HStack {
                            Text("文件缓存")
                            Spacer()
                            Text(cacheText).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    NavigationLink("使用帮助") {
                        ScrollView {
                            Text("文件存在 app 自己的文件夹里，可用导入、Wi-Fi 传输、下载把文件放进来。长按文件可以预览、分享、解压、压缩、重命名、删除。下载的文件在「下载」分类里。删除 app 会连文件一起删，重要文件记得另外备份。")
                                .padding()
                        }
                        .navigationTitle("使用帮助")
                    }
                    ShareLink(item: "Shu 反馈：") { Text("反馈 bug 或建议") }
                    NavigationLink("隐私政策") {
                        ScrollView {
                            Text("Shu不收集、不上传你的文件和个人信息。Wi-Fi 传输只在你的局域网内进行。下载功能只访问你输入的链接。")
                                .padding()
                        }
                        .navigationTitle("隐私政策")
                    }
                }
                Section {
                    LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                }
            }
            .navigationTitle("更多")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { cacheText = CacheManager.totalText() }
            .alert("重置Shu", isPresented: $showReset) {
                Button("取消", role: .cancel) {}
                Button("抹掉所有文件", role: .destructive) { resetAll() }
            } message: {
                Text("抹掉Shu中所有的文件和下载内容，此操作不可恢复。")
            }
        }
    }

    func pickerRow(_ title: String, selection: Binding<String>, options: [String]) -> some View {
        Picker(selection: selection) {
            ForEach(options, id: \.self) { Text($0).tag($0) }
        } label: {
            Text(title)
        }
    }

    func cacheSizeText() -> String {
        formatBytes(CacheManager.items.reduce(Int64(0)) { $0 + $1.size })
    }

    func clearCache() {
        _ = CacheManager.clearAll()
        cacheText = cacheSizeText()
    }

    func resetAll() {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: FileStore.documents, includingPropertiesForKeys: nil)) ?? []
        for item in items { try? FileManager.default.removeItem(at: item) }
        DownloadManager.shared.clearAll()
    }
}

// MARK: - 文件缓存清理
enum CacheManager {
    struct Item: Identifiable {
        let name: String
        let url: URL
        var id: String { url.path }
        var size: Int64 { CacheManager.size(of: url) }
        var sizeText: String { formatBytes(size) }
    }
    /// Only Shu-owned temp entries. nanoMuse keeps backup staging,
    /// browser snapshots and model caches in tmp/Caches; clearing those
    /// from Shu would corrupt in-flight nanoMuse work.
    static let shuTempPrefixes = ["preview-", "chm-preview-", "shu-"]
    static var items: [Item] {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let contents = (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        return contents
            .filter { url in shuTempPrefixes.contains { url.lastPathComponent.hasPrefix($0) } }
            .map { Item(name: $0.lastPathComponent, url: $0) }
    }
    static func size(of url: URL) -> Int64 {
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let file as URL in e {
                let isFile = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if isFile {
                    total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
            }
        }
        return total
    }
    static func totalText() -> String {
        let total = items.reduce(Int64(0)) { $0 + $1.size }
        return formatBytes(total)
    }
    @discardableResult
    static func clearAll() -> String {
        let before = items.reduce(Int64(0)) { $0 + $1.size }
        let fm = FileManager.default
        for item in items {
            try? fm.removeItem(at: item.url)
        }
        let after = items.reduce(Int64(0)) { $0 + $1.size }
        let freed = max(0, before - after)
        return "已清理，释放 \(formatBytes(freed))，剩余缓存 \(formatBytes(after))"
    }
}

struct CacheView: View {
    @State private var items: [CacheManager.Item] = []
    @State private var showConfirm = false
    @State private var result: String?
    @State private var clearing = false
    var body: some View {
        List {
            Section("缓存明细") {
                ForEach(items) { item in
                    HStack {
                        Text(item.name)
                        Spacer()
                        Text(item.sizeText).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("总计").bold()
                    Spacer()
                    Text(CacheManager.totalText()).bold()
                }
            }
            Section {
                Button(role: .destructive) { showConfirm = true } label: {
                    HStack {
                        Spacer()
                        if clearing { ProgressView().padding(.trailing, 6) }
                        Text(clearing ? "清理中…" : "清理全部缓存")
                        Spacer()
                    }
                }
                .disabled(clearing)
            } footer: {
                Text("只清理 Shu 自己的预览临时文件，不会删除你导入的文件、下载内容和 nanoMuse 的数据。")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .liquidGlassBackground()
        .navigationTitle("文件缓存")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { items = CacheManager.items }
        .alert("清理缓存", isPresented: $showConfirm) {
            Button("取消", role: .cancel) {}
            Button("清理", role: .destructive) { clear() }
        } message: {
            Text("清理 Shu 预览临时文件共 \(CacheManager.totalText())？不会删除导入的文件和 nanoMuse 的数据。")
        }
        .alert("清理完成", isPresented: Binding(
            get: { result != nil },
            set: { if !$0 { result = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(result ?? "")
        }
    }
    func clear() {
        clearing = true
        Task.detached(priority: .userInitiated) {
            let text = CacheManager.clearAll()
            await MainActor.run {
                items = CacheManager.items
                clearing = false
                result = text
            }
        }
    }
}

// 手动调整首页文件夹位置（拖动排序，保存后固定）
struct CategoryReorderView: View {
    @Binding var order: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var names: [String] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(names, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                    }
                }
                .onMove { from, to in
                    names.move(fromOffsets: from, toOffset: to)
                    order = names
                    UserDefaults.standard.set(names, forKey: "categoryOrder")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("调整文件夹位置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                let all = Categories.all.map(\.name)
                names = order.isEmpty ? all : order + all.filter { !order.contains($0) }
            }
        }
    }
}


/// 挂载外部文件夹：用系统文档选择器原地选文件夹（不复制），保存安全书签，
/// 之后点开直接浏览原文件夹。原版 Shu 的挂载就是这条路。
enum MountedFolders {
    private static let key = "mountedFolderBookmarks"
    static var all: [Data] {
        UserDefaults.standard.array(forKey: key) as? [Data] ?? []
    }
    static func add(_ url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData(
            options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        else { return false }
        var list = all
        if !list.contains(bookmark) { list.append(bookmark) }
        UserDefaults.standard.set(list, forKey: key)
        return true
    }
    static func remove(_ bookmark: Data) {
        UserDefaults.standard.set(all.filter { $0 != bookmark }, forKey: key)
    }
    static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: bookmark, options: [],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
    }
    static func name(for bookmark: Data) -> String {
        resolve(bookmark)?.lastPathComponent ?? "外部文件夹"
    }
}

struct MountedFolderView: View {
    let bookmark: Data
    @State private var url: URL?
    @State private var accessing = false

    var body: some View {
        Group {
            if let url {
                FolderView(dir: url, title: url.lastPathComponent)
            } else {
                ContentUnavailableView("文件夹打不开", systemImage: "folder.badge.questionmark",
                                       description: Text("原文件夹可能被移动或删除，取消挂载后重新挂载一次。"))
            }
        }
        .onAppear {
            guard url == nil, let resolved = MountedFolders.resolve(bookmark) else { return }
            accessing = resolved.startAccessingSecurityScopedResource()
            url = resolved
        }
        .onDisappear {
            if accessing { url?.stopAccessingSecurityScopedResource() }
            accessing = false
        }
    }
}
