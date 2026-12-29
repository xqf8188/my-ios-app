import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import Network
import Compression
import PhotosUI
import AVFoundation
import ImageIO

// FileBox Shu v1：干净重写的同类文件管理 app
// 文件浏览 / 导入 / 新建文件夹 / 重命名 / 删除 / 分享 / 预览 /
// zip 压缩与解压 / 网址下载 / 局域网 Wi-Fi 传输


// 文件大小格式：0 显示 0 KB（不用 Zero KB）
func formatBytes(_ bytes: Int64) -> String {
    if bytes <= 0 { return "0 KB" }
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 1024 && unit < units.count - 1 {
        value /= 1024
        unit += 1
    }
    if unit == 0 { return "\(bytes) B" }
    let text = value >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    return "\(text.hasSuffix(".0") ? String(text.dropLast(2)) : text) \(units[unit])"
}

extension Notification.Name {
    static let shuFilesChanged = Notification.Name("shuFilesChanged")
    static let shuOpenWorkspace = Notification.Name("shuOpenWorkspace")
}

func notifyFilesChanged() {
    NotificationCenter.default.post(name: .shuFilesChanged, object: nil)
}

struct FileEntry: Identifiable, Hashable {
    let url: URL
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var isDirectory: Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }
    var sizeText: String {
        if isDirectory { return "文件夹" }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return formatBytes(Int64(size))
    }
    var importDateText: String {
        let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)
            ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
    var subtitleText: String {
        importDateText.isEmpty ? sizeText : "\(sizeText) · 导入 \(importDateText)"
    }
    var icon: String {
        if isDirectory { return "folder.fill" }
        switch url.pathExtension.lowercased() {
        case "zip", "rar", "7z", "tar", "gz": return "doc.zipper"
        case "jpg", "jpeg", "png", "gif", "heic", "webp": return "photo"
        case "mp4", "mov", "mkv": return "film"
        case "mp3", "m4a", "wav", "flac": return "music.note"
        case "pdf": return "doc.richtext"
        case "txt", "md", "log": return "doc.text"
        case "ipa": return "app.badge"
        default: return "doc"
        }
    }
}

enum FileStore {
    /// Shu file library root. Isolated under Documents/ShuFiles so Shu
    /// enumeration/reset/Wi-Fi serving never touches nanoMuse's
    /// Documents/alpine-rootfs. Legacy Shu files that lived in Documents
    /// root are migrated once on first launch of the merged build.
    static var documents: URL {
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = root.appendingPathComponent("ShuFiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func migrateLegacyDocumentsIfNeeded() {
        let fm = FileManager.default
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "shuFilesMigratedV1") else { return }
        let root = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dest = documents
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent != "ShuFiles"
            && item.lastPathComponent != "alpine-rootfs" {
            let target = dest.appendingPathComponent(item.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                try? fm.moveItem(at: item, to: uniqueURL(in: dest, name: item.lastPathComponent))
            } else {
                try? fm.moveItem(at: item, to: target)
            }
        }
        defaults.set(true, forKey: "shuFilesMigratedV1")
    }
    static func list(_ dir: URL) -> [FileEntry] {
        _ = dir.startAccessingSecurityScopedResource()
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: FileViewSettings.showHidden ? [] : [.skipsHiddenFiles])) ?? []
        return FileViewSettings.sorted(urls.map { FileEntry(url: $0) })
    }
    static func uniqueURL(in dir: URL, name: String) -> URL {
        var candidate = dir.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        let ext = candidate.pathExtension
        let base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var i = 1
        while true {
            let newName = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            candidate = dir.appendingPathComponent(newName)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            i += 1
        }
    }
}

struct ShuContentView: View {
    @AppStorage("shuWorkspaceActive") private var workspaceActive = false
    var body: some View {
        TabView {
            GuideView()
                .toolbar(workspaceActive ? .hidden : .visible, for: .tabBar)
                .tabItem { Label("文件", systemImage: "folder.fill") }
            TransferView()
                .tabItem { Label("共享", systemImage: "wifi") }
            DownloadView()
                .tabItem { Label("下载", systemImage: "tray.and.arrow.down.fill") }
            MoreView()
                .tabItem { Label("更多", systemImage: "ellipsis") }
        }
        .tint(.blue)
    }
}


// 文件图标：图片/视频显示真实缩略图，其它文件图标上带后缀名
struct FileThumbnail: View {
    let entry: FileEntry
    var size: CGFloat = 36
    @State private var thumbnail: UIImage?

    var ext: String { entry.url.pathExtension.uppercased() }
    var isImage: Bool {
        ["jpg","jpeg","png","gif","heic","heif","webp","bmp","tiff","tif","avif"]
            .contains(entry.url.pathExtension.lowercased())
    }
    var isVideo: Bool {
        ["mp4","mov","m4v","mkv","avi","webm"].contains(entry.url.pathExtension.lowercased())
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if entry.isDirectory {
                Image(systemName: "folder.fill")
                    .font(.system(size: size * 0.8))
                    .foregroundStyle(.blue)
            } else if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size * 0.62, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.10))
                if !ext.isEmpty {
                    Text(ext)
                        .font(.system(size: max(size * 0.22, 7), weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.bottom, 2)
                }
            } else {
                ShuDocumentIcon(entry: entry, size: size)
            }
        }
        .frame(width: size, height: size)
        .task(id: entry.url.path) { await loadThumbnail() }
    }

    func loadThumbnail() async {
        guard !entry.isDirectory, thumbnail == nil else { return }
        let url = entry.url
        let image: UIImage? = await Task.detached(priority: .utility) {
            if isImage {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 200,
                    kCGImageSourceCreateThumbnailWithTransform: true
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
                return UIImage(cgImage: cg)
            }
            if isVideo {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 200, height: 200)
                let time = CMTime(seconds: 0.5, preferredTimescale: 600)
                guard let cg = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
                return UIImage(cgImage: cg)
            }
            return nil
        }.value
        thumbnail = image
    }
}


// 统一文档图标：白页、右上折角、中间灰符号、底部灰后缀（照用户图）
struct ShuDocumentIcon: View {
    let entry: FileEntry
    var size: CGFloat = 36

    var ext: String { entry.url.pathExtension.uppercased() }
    var symbol: String {
        let e = entry.url.pathExtension.lowercased()
        if ArchiveEngine.isArchive(entry.url) { return "doc.zipper" }
        switch e {
        case "mp3","m4a","wav","flac","aac","ogg": return "music.note"
        case "pdf": return "doc.richtext"
        case "doc","docx","txt","md","rtf","pages": return "doc.text"
        case "xls","xlsx","csv","numbers": return "tablecells"
        case "ppt","pptx","key": return "rectangle.on.rectangle"
        case "epub","mobi","azw","azw3": return "book"
        case "iso","dmg","img": return "opticaldisc"
        case "swift","js","ts","py","java","c","cpp","h","json","xml","html","css","sh": return "chevron.left.forwardslash.chevron.right"
        case "ttf","otf","woff","woff2": return "textformat"
        default: return "doc"
        }
    }

    var body: some View {
        let w = size * 0.82
        let h = size
        ZStack {
            // 白页
            RoundedRectangle(cornerRadius: size * 0.08)
                .fill(Color.white)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.08)
                        .stroke(Color.black.opacity(0.12), lineWidth: 0.7)
                )
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            // 折角
            Path { path in
                let fold = size * 0.26
                path.move(to: CGPoint(x: w - fold, y: 0))
                path.addLine(to: CGPoint(x: w, y: fold))
                path.addLine(to: CGPoint(x: w - fold, y: fold))
                path.closeSubpath()
            }
            .fill(Color(white: 0.88))
            .frame(width: w, height: h, alignment: .topLeading)
            VStack(spacing: 0) {
                if ArchiveEngine.isArchive(entry.url) {
                    ZStack {
                        VStack(spacing: size * 0.045) {
                            ForEach(0..<4, id: \.self) { i in
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(Color(white: 0.62))
                                    .frame(width: size * 0.16, height: size * 0.045)
                                    .offset(x: i % 2 == 0 ? -size * 0.035 : size * 0.035)
                            }
                        }
                        .padding(.top, size * 0.22)
                        Capsule()
                            .fill(Color(white: 0.55))
                            .frame(width: size * 0.13, height: size * 0.24)
                            .overlay(Circle().fill(Color.white)
                                .frame(width: size * 0.06, height: size * 0.06)
                                .offset(y: size * 0.055))
                            .offset(y: -size * 0.10)
                    }
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.34, weight: .semibold))
                        .foregroundStyle(Color(white: 0.62))
                        .padding(.top, size * 0.18)
                }
                Spacer()
                if !ext.isEmpty {
                    Text(ext)
                        .font(.system(size: max(size * 0.2, 6), weight: .medium))
                        .foregroundStyle(Color(white: 0.70))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.bottom, size * 0.07)
                }
            }
        }
        .frame(width: w, height: h)
    }
}

struct FolderView: View {
    let dir: URL
    let title: String
    @ObservedObject private var settings = FileViewSettingsStore.shared
    @State private var entries: [FileEntry] = []
    @State private var importing = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var showDownload = false
    @State private var downloadURL = ""
    @State private var renameTarget: FileEntry?
    @State private var renameText = ""
    @State private var previewURL: URL?
    @State private var shareURL: URL?
    @State private var infoURL: URL?
    @State private var searchText = ""
    @State private var sortByName = (UserDefaults.standard.object(forKey: "sortByName") as? Bool) ?? true
    @State private var showScanner = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var message = ""
    @State private var busy = false
    @State private var passwordTarget: FileEntry?
    @State private var showMountPicker = false
    @State private var archivePassword = ""
    @State private var selecting = false
    @State private var selectedPaths: Set<String> = []
    @State private var showCompressSettings = false

    var body: some View {
        AnyView(fileList)
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                importFiles(urls)
            case .failure(let error):
                message = "导入失败：\(error.localizedDescription)"
            }
        }
        .alert("新建文件夹", isPresented: $showNewFolder) {
            TextField("文件夹名", text: $newFolderName)
            Button("取消", role: .cancel) { newFolderName = "" }
            Button("创建") {
                let name = newFolderName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    try? FileManager.default.createDirectory(
                        at: FileStore.uniqueURL(in: dir, name: name),
                        withIntermediateDirectories: true)
                    reload()
                }
                newFolderName = ""
            }
        }
        .alert("从网址下载", isPresented: $showDownload) {
            TextField("https://…", text: $downloadURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { downloadURL = "" }
            Button("下载") { Task { await download() } }
        } message: {
            Text("文件会保存到当前文件夹。")
        }
        .alert("重命名", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } })) {
            TextField("新名字", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("确定") {
                if let target = renameTarget {
                    let name = renameText.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty && name != target.name {
                        try? FileManager.default.moveItem(
                            at: target.url,
                            to: FileStore.uniqueURL(in: dir, name: name))
                        reload()
                    }
                }
                renameTarget = nil
            }
        }
        .sheet(item: $previewURL) { url in
            PreviewSheet(url: url)
        }
        .sheet(item: $shareURL) { url in
            ShuShareSheet(url: url)
        }
        .sheet(item: $infoURL) { url in
            ShuFileInfoView(url: url)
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
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, matching: .any(of: [.images, .videos]))
        .onChange(of: photoItems) { _, items in
            Task { await importPhotos(items) }
        }
        .searchable(text: $searchText, prompt: "搜索文件")
        .alert("提示", isPresented: Binding(
            get: { !message.isEmpty },
            set: { if !$0 { message = "" } })) {
            Button("好的", role: .cancel) { message = "" }
        } message: {
            Text(message)
        }
        .alert("输入解压密码", isPresented: Binding(
            get: { passwordTarget != nil },
            set: { if !$0 { passwordTarget = nil } })) {
            SecureField("密码（支持中文）", text: $archivePassword)
            Button("取消", role: .cancel) { passwordTarget = nil; archivePassword = "" }
            Button("解压") {
                if let target = passwordTarget {
                    let pw = archivePassword
                    passwordTarget = nil; archivePassword = ""
                    Task { await unzip(target, password: pw) }
                }
            }
        } message: {
            Text("zip / rar 带密码时在这里输入，多卷分卷会自动合并同目录分卷。")
        }
        .overlay {
            if busy {
                ProgressView("处理中…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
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
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .shuFilesChanged)) { _ in reload() }
        .onChange(of: settings.sortField) { _, _ in reload() }
        .onChange(of: settings.sortAscending) { _, _ in reload() }
        .onChange(of: settings.foldersFirst) { _, _ in reload() }
        .onChange(of: settings.showHidden) { _, _ in reload() }
    }

    var fileList: some View {
        Group {
            if FileViewSettings.gridMode {
                gridList
            } else {
                listList
            }
        }
    }

    var gridList: some View {
        ScrollView {
            if entries.isEmpty {
                Text("这里是空的。回首页点编辑导入文件，或用 Wi-Fi 传输从电脑传进来。")
                    .foregroundStyle(.secondary)
                    .padding()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)], spacing: 12) {
                ForEach(filteredEntries) { entry in
                    if selecting {
                        Button { toggleSelect(entry) } label: {
                            FileGridCell(entry: entry, selecting: true,
                                         selected: selectedPaths.contains(entry.url.path))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(entry) }
                    } else if entry.isDirectory {
                        NavigationLink {
                            FolderView(dir: entry.url, title: entry.name)
                        } label: {
                            FileGridCell(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(entry) }
                    } else {
                        Button { previewURL = entry.url } label: {
                            FileGridCell(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(entry) }
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .liquidGlassBackground()
        .navigationTitle(title)
        .toolbar {
ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { DocPicker.present(types: [.item], multiple: true) { urls in if !urls.isEmpty { importFiles(urls) } } } label: { Label("导入文件", systemImage: "square.and.arrow.down") }
                        Button { showNewFolder = true } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                        Button { showDownload = true } label: { Label("从网址下载", systemImage: "arrow.down.circle") }
                        Button { showScanner = true } label: { Label("扫二维码", systemImage: "qrcode.viewfinder") }
                        Button { showPhotoPicker = true } label: { Label("从相册导入", systemImage: "photo.on.rectangle") }
                        Button {
                            message = ConvertTools.mergePDFs(in: dir) ? "PDF 已合并" : "当前文件夹里 PDF 不足 2 个"
                            reload()
                        } label: { Label("合并本文件夹 PDF", systemImage: "doc.on.doc") }
                        if FileClipboard.url != nil {
                            Button { pasteFile() } label: { Label("粘贴到这里", systemImage: "doc.on.clipboard") }
                        }
                        EditMenuExtras()
                    } label: {
                        Image(systemName: "plus")
                            .font(.title3)
                    }
                }
        }
    }

    var listList: some View {
        List {
            if entries.isEmpty {
                Text("这里是空的。回首页点编辑导入文件，或用 Wi-Fi 传输从电脑传进来。")
                    .foregroundStyle(.secondary)
            }
            ForEach(filteredEntries) { entry in
                entryCell(entry)
            }
            .onDelete(perform: deleteEntries)
        }
        .scrollContentBackground(.hidden)
        .liquidGlassBackground()
        .navigationTitle(title)
        .toolbar {
ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { DocPicker.present(types: [.item], multiple: true) { urls in if !urls.isEmpty { importFiles(urls) } } } label: { Label("导入文件", systemImage: "square.and.arrow.down") }
                        Button { showNewFolder = true } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                        Button { showDownload = true } label: { Label("从网址下载", systemImage: "arrow.down.circle") }
                        Button { showScanner = true } label: { Label("扫二维码", systemImage: "qrcode.viewfinder") }
                        Button { showPhotoPicker = true } label: { Label("从相册导入", systemImage: "photo.on.rectangle") }
                        Button {
                            message = ConvertTools.mergePDFs(in: dir) ? "PDF 已合并" : "当前文件夹里 PDF 不足 2 个"
                            reload()
                        } label: { Label("合并本文件夹 PDF", systemImage: "doc.on.doc") }
                        if FileClipboard.url != nil {
                            Button { pasteFile() } label: { Label("粘贴到这里", systemImage: "doc.on.clipboard") }
                        }
                        EditMenuExtras()
                    } label: {
                        Image(systemName: "plus")
                            .font(.title3)
                    }
                }
        }
    }

    func importFiles(_ urls: [URL]) {
        busy = true
        Task.detached(priority: .userInitiated) {
            var imported = 0
            var failures: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // iCloud 文件先触发下载
                if FileManager.default.isUbiquitousItem(at: url) {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                }
                let dest = FileStore.uniqueURL(in: dir, name: url.lastPathComponent)
                var coordError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
                    do { try FileManager.default.copyItem(at: readURL, to: dest) }
                    catch { copyError = error }
                }
                if let e = coordError ?? (copyError as NSError?) {
                    failures.append("\(url.lastPathComponent)：\(e.localizedDescription)")
                } else {
                    imported += 1
                }
            }
            await MainActor.run {
                busy = false
                reload()
                if failures.isEmpty {
                    message = "已导入 \(imported) 个文件到当前文件夹。"
                } else {
                    message = "导入 \(imported) 个，失败 \(failures.count) 个。\n" + failures.joined(separator: "\n")
                }
            }
        }
    }

    func deleteEntries(_ offsets: IndexSet) {
        for index in offsets {
            try? FileManager.default.removeItem(at: entries[index].url)
        }
        reload()
    }

    var filteredEntries: [FileEntry] {
        if searchText.isEmpty { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    @ViewBuilder
    func entryCell(_ entry: FileEntry) -> some View {
        if selecting {
            Button { toggleSelect(entry) } label: { row(entry) }
                .buttonStyle(.plain)
                .contextMenu { menu(entry) }
        } else if entry.isDirectory {
            NavigationLink {
                FolderView(dir: entry.url, title: entry.name)
            } label: {
                row(entry)
            }
            .contextMenu { menu(entry) }
        } else {
            Button {
                previewURL = entry.url
            } label: {
                row(entry)
            }
            .buttonStyle(.plain)
            .contextMenu { menu(entry) }
        }
    }

    func row(_ entry: FileEntry) -> some View {
        HStack(spacing: 12) {
            VStack(spacing: 4) {
                FileThumbnail(entry: entry, size: 36)
                if selecting {
                    SelectionCircle(selected: selectedPaths.contains(entry.url.path))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).lineLimit(1)
                Text(entry.subtitleText).font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    func menu(_ entry: FileEntry) -> some View {
        Button {
            ShuMuseBridge.sendToMuse(entry.url)
        } label: { Label("跟 Muse 互动", systemImage: "bubble.left.and.bubble.right") }
        Button {
            selecting = true
            selectedPaths.insert(entry.url.path)
        } label: { Label("选择", systemImage: "checkmark.circle") }
        if !entry.isDirectory {
            Button { previewURL = entry.url } label: { Label("预览", systemImage: "eye") }
        }
        Button { shareURL = entry.url } label: { Label("分享 / 导出", systemImage: "square.and.arrow.up") }
        CompressMenuItems(onCompress: { Task { await zip(entry) } },
                          onSettings: { showCompressSettings = true })
        if ArchiveEngine.isArchive(entry.url) {
            Button { Task { await unzip(entry, password: nil) } } label: { Label("解压到这里", systemImage: "doc.zipper") }
            Button { passwordTarget = entry } label: { Label("输入密码解压", systemImage: "lock.open") }
        }
        if AssetExtractor.canExtract(entry.url) {
            Button { Task { await extractAssets(entry) } } label: { Label("提取内嵌素材/帧", systemImage: "photo.stack") }
        }
        let formats = FileConverter.formats(for: entry.url)
        if !formats.isEmpty {
            Menu {
                ForEach(formats, id: \.self) { format in
                    Button(format) { Task { await convert(entry, format: format) } }
                }
            } label: { Label("转换格式", systemImage: "arrow.triangle.2.circlepath") }
        }
        Button { infoURL = entry.url } label: { Label("文件信息", systemImage: "info.circle") }
        if ["jpg", "jpeg", "png", "gif", "heic", "mp4", "mov"].contains(entry.url.pathExtension.lowercased()) {
            Button {
                PhotoSaver.save(entry.url) { ok in
                    message = ok ? "已保存到相册" : "保存到相册失败，请检查相册权限"
                }
            } label: { Label("保存到相册", systemImage: "photo") }
        }
        Button {
            FileClipboard.url = entry.url
            FileClipboard.isMove = false
            message = "已拷贝，去目标文件夹粘贴"
        } label: { Label("拷贝", systemImage: "doc.on.doc") }
        Button {
            FileClipboard.url = entry.url
            FileClipboard.isMove = true
            message = "已剪切，去目标文件夹粘贴"
        } label: { Label("移动", systemImage: "scissors") }
        if ["jpg", "jpeg", "png", "heic", "webp", "bmp", "tiff"].contains(entry.url.pathExtension.lowercased()) {
            Menu {
                Button("转为 JPG") { convert(entry, "jpg") }
                Button("转为 PNG") { convert(entry, "png") }
                Button("转为 HEIC") { convert(entry, "heic") }
            } label: { Label("图片转换", systemImage: "photo.badge.arrow.down") }
        }
        if entry.url.pathExtension.lowercased() == "pdf" {
            Button {
                message = ConvertTools.pdfPagesToImages(entry.url) ? "已按页导出为图片" : "导出失败"
                reload()
            } label: { Label("按页导出为图片", systemImage: "photo.stack") }
            Button {
                message = ConvertTools.splitPDF(entry.url) ? "PDF 已分割" : "分割失败，页数不足"
                reload()
            } label: { Label("分割 PDF", systemImage: "scissors") }
        }
        Button {
            renameText = entry.name
            renameTarget = entry
        } label: { Label("重命名", systemImage: "pencil") }
        Button(role: .destructive) {
            try? FileManager.default.removeItem(at: entry.url)
            reload()
        } label: { Label("删除", systemImage: "trash") }
    }

    func pasteFile() {
        guard let source = FileClipboard.url else { return }
        let dest = FileStore.uniqueURL(in: dir, name: source.lastPathComponent)
        do {
            if FileClipboard.isMove {
                try FileManager.default.moveItem(at: source, to: dest)
                FileClipboard.url = nil
            } else {
                try FileManager.default.copyItem(at: source, to: dest)
            }
            reload()
        } catch {
            message = "粘贴失败：\(error.localizedDescription)"
        }
    }

    func convert(_ entry: FileEntry, _ format: String) {
        let qualityText = UserDefaults.standard.string(forKey: "imageConvertQuality") ?? "50%"
        let quality = (Double(qualityText.replacingOccurrences(of: "%", with: "")) ?? 50) / 100
        if ConvertTools.convertImage(entry.url, to: format, quality: quality) != nil {
            message = "图片已转换"
            reload()
        } else {
            message = "图片转换失败"
        }
    }

    func importPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let dest = FileStore.uniqueURL(in: dir, name: "相册导入.\(ext)")
                try? data.write(to: dest)
            }
        }
        photoItems = []
        reload()
    }

    func reload() {
        entries = FileStore.list(dir)
    }

    func download() async {
        let text = downloadURL.trimmingCharacters(in: .whitespaces)
        downloadURL = ""
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return }
        busy = true
        defer { busy = false }
        do {
            let (temp, response) = try await URLSession.shared.download(from: url)
            var name = response.suggestedFilename ?? url.lastPathComponent
            if name.isEmpty { name = "download" }
            let dest = FileStore.uniqueURL(in: dir, name: name)
            try FileManager.default.moveItem(at: temp, to: dest)
            reload()
        } catch {
            message = "下载失败：\(error.localizedDescription)"
        }
    }

    func toggleSelect(_ entry: FileEntry) {
        if selectedPaths.contains(entry.url.path) {
            selectedPaths.remove(entry.url.path)
        } else {
            selectedPaths.insert(entry.url.path)
        }
    }

    func deleteSelected() {
        for path in selectedPaths {
            try? FileManager.default.removeItem(atPath: path)
        }
        selecting = false
        selectedPaths = []
        reload()
        notifyFilesChanged()
    }

    func compressSelected() async {
        busy = true
        defer { busy = false }
        let sources = selectedPaths.map { URL(fileURLWithPath: $0) }
        let targetDir = dir
        let result = await Task.detached(priority: .userInitiated) {
            Compressor.compress(sources: sources, in: targetDir)
        }.value
        selecting = false
        selectedPaths = []
        reload()
        message = result.1
    }

    func zip(_ entry: FileEntry) async {
        busy = true
        defer { busy = false }
        let targetDir = dir
        let result = await Task.detached(priority: .userInitiated) {
            Compressor.compress(source: entry.url, in: targetDir)
        }.value
        reload()
        message = result.1
    }

    func unzip(_ entry: FileEntry, password: String?) async {
        busy = true
        defer { busy = false }
        let base = ArchiveEngine.stripExt(entry.name)
        let dest = FileStore.uniqueURL(in: dir, name: base + " 解压")
        let result = await Task.detached(priority: .userInitiated) {
            ArchiveEngine.extract(file: entry.url, password: password, to: dest)
        }.value
        reload()
        message = result.0 > 0 ? "\(result.1)，在「\(dest.lastPathComponent)」文件夹里" : result.1
    }

    func extractAssets(_ entry: FileEntry) async {
        busy = true
        defer { busy = false }
        let dest = FileStore.uniqueURL(in: dir, name: ArchiveEngine.stripExt(entry.name) + " 素材")
        let result = await Task.detached(priority: .userInitiated) {
            AssetExtractor.extractAssets(entry.url, to: dest)
        }.value
        reload()
        message = result.0 > 0 ? "\(result.1)，在「\(dest.lastPathComponent)」文件夹里" : result.1
    }

    func convert(_ entry: FileEntry, format: String) async {
        busy = true
        defer { busy = false }
        let result = await FileConverter.convert(entry.url, to: format, in: dir)
        reload()
        message = result.1
    }
}

// URL: Identifiable is provided by nanoMuse (id = absoluteString);
 // Shu must not redeclare it in the merged module.

struct PreviewSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var current: URL
    @State private var showImageEdit = false
    @State private var showVideoEdit = false
    @State private var showTextEdit = false

    init(url: URL) {
        self.url = url
        _current = State(initialValue: url)
    }

    func isVideo(_ u: URL) -> Bool {
        ["mp4","mov","m4v","mkv","avi","webm"].contains(u.pathExtension.lowercased())
    }
    func isImage(_ u: URL) -> Bool {
        ["jpg","jpeg","png","gif","heic","heif","webp","bmp","tiff","tif","avif"]
            .contains(u.pathExtension.lowercased())
    }
    var isVideo: Bool { isVideo(current) }
    var isImage: Bool { isImage(current) }

    // 同目录的图片和视频，左右滑动切换上一张/下一张
    var siblings: [URL] {
        guard isImage(url) || isVideo(url) else { return [url] }
        let dir = url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        let media = files.filter { isImage($0) || isVideo($0) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return media.contains(url) ? media : [url]
    }

    // 只渲染当前和左右各一张，滑动流畅
    var windowSiblings: [URL] {
        guard let index = siblings.firstIndex(of: current) else { return siblings }
        let start = max(index - 1, 0)
        let end = min(index + 2, siblings.count)
        return Array(siblings[start..<end])
    }

    var isText: Bool {
        ["js","ts","json","txt","md","html","css","xml","csv","log","swift","py","java","c","cpp","h","sh","yml","yaml","plist","ini","conf","svg"]
            .contains(current.pathExtension.lowercased())
    }

    @ViewBuilder
    func page(_ u: URL) -> some View {
        if ArchiveEngine.isArchive(u) {
            ArchivePreviewView(url: u)
        } else if RichPreviewView.supports(u) {
            RichPreviewView(url: u)
        } else {
            PreviewView(url: u)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if siblings.count > 1 {
                    TabView(selection: $current) {
                        ForEach(windowSiblings, id: \.path) { u in
                            page(u).tag(u)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else {
                    page(current)
                }
            }
                .ignoresSafeArea(edges: isVideo(current) ? .all : .bottom)
                .toolbar(isVideo(current) ? .hidden : .automatic, for: .navigationBar)
                .navigationTitle(current.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: {
                            Label("返回", systemImage: "chevron.left")
                        }
                    }
                    if isImage {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("编辑") { showImageEdit = true }
                        }
                    }
                    if isVideo {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("编辑") { showVideoEdit = true }
                        }
                    }
                    if isText {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("编辑") { showTextEdit = true }
                        }
                    }
                }
                .sheet(isPresented: $showImageEdit) {
                    ImageEditView(url: current)
                }
                .sheet(isPresented: $showVideoEdit) {
                    VideoEditView(url: current)
                }
                .sheet(isPresented: $showTextEdit) {
                    TextEditView(url: current)
                }
        }
    }
}

struct PreviewView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

struct ShuShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - zip 压缩（store 存储方式）与解压（store + deflate）

enum ZipArchive {
    static func create(from source: URL, to dest: URL) -> Bool {
        var files: [(name: String, url: URL)] = []
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir) else { return false }
        if isDir.boolValue {
            let base = source.deletingLastPathComponent().path
            if let enumerator = fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey]) {
                for case let file as URL in enumerator {
                    let isFile = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                    if isFile {
                        files.append((String(file.path.dropFirst(base.count + 1)), file))
                    }
                }
            }
        } else {
            files.append((source.lastPathComponent, source))
        }
        var out = Data()
        var central = Data()
        for file in files {
            guard let data = try? Data(contentsOf: file.url) else { continue }
            let nameData = Data(file.name.utf8)
            let crc = crc32(data)
            let offset = UInt32(out.count)
            out.appendLE(UInt32(0x04034b50))
            out.appendLE(UInt16(20)); out.appendLE(UInt16(0x0800))
            out.appendLE(UInt16(0)); out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
            out.appendLE(crc); out.appendLE(UInt32(data.count)); out.appendLE(UInt32(data.count))
            out.appendLE(UInt16(nameData.count)); out.appendLE(UInt16(0))
            out.append(nameData); out.append(data)
            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20)); central.appendLE(UInt16(20)); central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(crc); central.appendLE(UInt32(data.count)); central.appendLE(UInt32(data.count))
            central.appendLE(UInt16(nameData.count))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(UInt16(0)); central.appendLE(UInt32(0)); central.appendLE(offset)
            central.append(nameData)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.appendLE(UInt32(0x06054b50))
        out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
        out.appendLE(UInt16(files.count)); out.appendLE(UInt16(files.count))
        out.appendLE(UInt32(central.count)); out.appendLE(centralOffset)
        out.appendLE(UInt16(0))
        return (try? out.write(to: dest)) != nil
    }

    static func extract(_ zip: URL, to destDir: URL) -> Bool {
        guard let data = try? Data(contentsOf: zip), data.count > 22 else { return false }
        // 找 EOCD
        var eocd = -1
        var i = data.count - 22
        while i >= 0 {
            if data.u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return false }
        let count = Int(data.u16(eocd + 10))
        var pos = Int(data.u32(eocd + 16))
        let fm = FileManager.default
        try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        var extracted = 0
        for _ in 0..<count {
            guard pos + 46 <= data.count, data.u32(pos) == 0x02014b50 else { break }
            let method = data.u16(pos + 10)
            let compSize = Int(data.u32(pos + 20))
            let uncompSize = Int(data.u32(pos + 24))
            let nameLen = Int(data.u16(pos + 28))
            let extraLen = Int(data.u16(pos + 30))
            let commentLen = Int(data.u16(pos + 32))
            let localOffset = Int(data.u32(pos + 42))
            guard pos + 46 + nameLen <= data.count else { break }
            let name = String(data: data.subdata(in: (pos + 46)..<(pos + 46 + nameLen)), encoding: .utf8) ?? ""
            pos += 46 + nameLen + extraLen + commentLen
            if name.isEmpty || name.hasSuffix("/") || name.contains("..") { continue }
            guard localOffset + 30 <= data.count, data.u32(localOffset) == 0x04034b50 else { continue }
            let localNameLen = Int(data.u16(localOffset + 26))
            let localExtraLen = Int(data.u16(localOffset + 28))
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compSize <= data.count else { continue }
            let comp = data.subdata(in: dataStart..<(dataStart + compSize))
            let raw: Data?
            if method == 0 {
                raw = comp
            } else if method == 8 {
                raw = inflate(comp, expected: uncompSize)
            } else {
                raw = nil
            }
            guard let raw else { continue }
            let target = destDir.appendingPathComponent(name)
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? raw.write(to: target)) != nil { extracted += 1 }
        }
        return extracted > 0
    }

    static func inflate(_ data: Data, expected: Int) -> Data? {
        guard expected > 0 else { return Data() }
        var dst = Data(count: expected)
        let written = dst.withUnsafeMutableBytes { dstPtr -> Int in
            data.withUnsafeBytes { srcPtr -> Int in
                compression_decode_buffer(
                    dstPtr.baseAddress!.assumingMemoryBound(to: UInt8.self), expected,
                    srcPtr.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { return nil }
        return dst
    }

    static func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for n in 0..<256 {
            var c = UInt32(n)
            for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
            table[n] = c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        append(Data(bytes: &v, count: 2))
    }
    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        append(Data(bytes: &v, count: 4))
    }
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }
    func u32(_ offset: Int) -> UInt32 {
        UInt32(self[offset]) | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16) | (UInt32(self[offset + 3]) << 24)
    }
}

// MARK: - 局域网 Wi-Fi 传输（内置网页服务器）

final class WebServer: ObservableObject {
    @Published var running = false
    @Published var address = ""
    private var listener: NWListener?
    let port: UInt16 = 8080

    func start() {
        guard listener == nil else { return }
        do {
            listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        } catch {
            return
        }
        listener?.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener?.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .ready:
                    self?.running = true
                    self?.address = "http://\(Self.localIP() ?? "手机IP"):\(self?.port ?? 8080)"
                case .failed, .cancelled:
                    self?.running = false
                default:
                    break
                }
            }
        }
        listener?.start(queue: .global(qos: .userInitiated))
    }

    func stop() {
        listener?.cancel()
        listener = nil
        running = false
    }

    static func localIP() -> String? {
        var result: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let interface = current.pointee
            if interface.ifa_addr.pointee.sa_family == UInt8(AF_INET),
               String(cString: interface.ifa_name) == "en0" {
                var addr = interface.ifa_addr.pointee
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(&addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                               &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    result = String(cString: host)
                }
            }
            ptr = interface.ifa_next
        }
        freeifaddrs(ifaddr)
        return result
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))
        var buffer = Data()
        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self] data, _, isComplete, error in
                if let data { buffer.append(data) }
                if let response = self?.process(buffer) {
                    connection.send(content: response, completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                    return
                }
                if isComplete || error != nil || buffer.count > 200_000_000 {
                    connection.cancel()
                    return
                }
                receive()
            }
        }
        receive()
    }

    // 返回 nil 表示请求还没收完整，继续接收
    private func process(_ buffer: Data) -> Data? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > 65536 ? httpResponse(status: "400 Bad Request", body: Data()) : nil
        }
        let header = String(data: buffer.subdata(in: 0..<headerEnd.lowerBound), encoding: .utf8) ?? ""
        let lines = header.split(separator: "\r\n").map(String.init)
        guard let first = lines.first else { return httpResponse(status: "400 Bad Request", body: Data()) }
        let parts = first.split(separator: " ").map(String.init)
        guard parts.count >= 2 else { return httpResponse(status: "400 Bad Request", body: Data()) }
        let method = parts[0]
        let path = parts[1]
        var contentLength = 0
        var contentType = ""
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                contentLength = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
            }
            if lower.hasPrefix("content-type:") {
                contentType = String(line.dropFirst(13)).trimmingCharacters(in: .whitespaces)
            }
        }
        let bodyStart = headerEnd.upperBound
        if method == "POST" && buffer.count - bodyStart < contentLength {
            return nil
        }
        let body = buffer.count > bodyStart ? buffer.subdata(in: bodyStart..<min(buffer.count, bodyStart + contentLength)) : Data()

        if method == "GET" && (path == "/" || path.hasPrefix("/?")) {
            return httpResponse(status: "200 OK", body: Data(indexHTML().utf8),
                                contentType: "text/html; charset=utf-8")
        }
        if method == "GET" && path.hasPrefix("/download?name=") {
            let raw = String(path.dropFirst("/download?name=".count))
            let name = raw.removingPercentEncoding ?? raw
            let file = FileStore.documents.appendingPathComponent(name)
            if !name.contains(".."), let data = try? Data(contentsOf: file) {
                return httpResponse(status: "200 OK", body: data,
                                    contentType: "application/octet-stream",
                                    extra: "Content-Disposition: attachment; filename=\"\(name)\"\r\n")
            }
            return httpResponse(status: "404 Not Found", body: Data("not found".utf8))
        }
        if method == "POST" && path == "/upload" {
            if saveUpload(body: body, contentType: contentType) {
                return httpResponse(status: "200 OK",
                                    body: Data("<meta charset=utf-8>上传成功，<a href=\"/\">返回文件列表</a>".utf8),
                                    contentType: "text/html; charset=utf-8")
            }
            return httpResponse(status: "400 Bad Request", body: Data("upload failed".utf8))
        }
        return httpResponse(status: "404 Not Found", body: Data("not found".utf8))
    }

    private func saveUpload(body: Data, contentType: String) -> Bool {
        guard let boundaryRange = contentType.range(of: "boundary=") else { return false }
        let boundary = String(contentType[boundaryRange.upperBound...])
        guard let nameRange = body.range(of: Data("filename=\"".utf8)) else { return false }
        let afterName = body.subdata(in: nameRange.upperBound..<body.count)
        guard let quoteEnd = afterName.range(of: Data("\"".utf8)) else { return false }
        var filename = String(data: afterName.subdata(in: 0..<quoteEnd.lowerBound), encoding: .utf8) ?? ""
        filename = (filename as NSString).lastPathComponent
        if filename.isEmpty { return false }
        guard let dataStartRange = body.range(of: Data("\r\n\r\n".utf8),
                                              in: nameRange.upperBound..<body.count) else { return false }
        let endMarker = Data(("\r\n--" + boundary).utf8)
        guard let dataEndRange = body.range(of: endMarker,
                                            in: dataStartRange.upperBound..<body.count) else { return false }
        let fileData = body.subdata(in: dataStartRange.upperBound..<dataEndRange.lowerBound)
        let dest = FileStore.uniqueURL(in: FileStore.documents, name: filename)
        return (try? fileData.write(to: dest)) != nil
    }

    private func indexHTML() -> String {
        let entries = FileStore.list(FileStore.documents)
        var rows = ""
        for entry in entries where !entry.isDirectory {
            let encoded = entry.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? entry.name
            rows += "<li><a href=\"/download?name=\(encoded)\">\(entry.name)</a>（\(entry.sizeText)）</li>"
        }
        if rows.isEmpty { rows = "<li>暂无文件</li>" }
        return """
        <!doctype html><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>FileBox Shu</title>
        <body style="font-family:-apple-system,sans-serif;margin:24px">
        <h2>FileBox Shu</h2>
        <form method="post" action="/upload" enctype="multipart/form-data">
        <input type="file" name="file"> <button type="submit">上传到手机</button>
        </form>
        <h3>手机里的文件（点名字下载）</h3>
        <ul>\(rows)</ul>
        </body>
        """
    }

    private func httpResponse(status: String, body: Data,
                              contentType: String = "text/plain; charset=utf-8",
                              extra: String = "") -> Data {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += extra
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}

struct TransferView: View {
    @StateObject private var server = WebServer()

    var body: some View {
        NavigationStack {
            Form {
                Section("局域网 Wi-Fi 传输") {
                    Text("手机和电脑连同一个 Wi-Fi，打开服务后，在电脑浏览器输入下面地址，就能把文件上传到手机、把手机里的文件下载到电脑。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if server.running {
                        Text(server.address)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        Button("停止服务", role: .destructive) { server.stop() }
                    } else {
                        Button("开启 Wi-Fi 传输") { server.start() }
                    }
                }
                Section("注意") {
                    Text("传输时保持 app 在前台、别锁屏。服务开着时，同一局域网里的人打开地址也能看到文件列表，用完记得关。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Wi-Fi 传输")
        }
    }
}

struct ShuAboutView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Shu v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") {
                    Text("文件浏览、导入、新建文件夹、重命名、删除、分享导出、文件预览、zip 压缩与解压、从网址下载、局域网 Wi-Fi 传输。")
                }
                Section("还没做的") {
                    Text("iCloud 云盘容器、文件 App 扩展受签名限制，后面版本再看。")
                }
                Section("说明") {
                    Text("文件存在 app 自己的文件夹里。删除 app 会连文件一起删，重要文件记得另外备份。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("说明")
        }
    }
}
