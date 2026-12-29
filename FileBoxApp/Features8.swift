import SwiftUI

// MARK: - 压缩包预览（照苹果自带预览：图标/大小/文件数/预览内容/分享）
// 兼容解压引擎支持的全部格式：zip/rar/7z/tar/gz/bz/xz/zst/lz4/xar/cpio/cab/wim/
// iso/udf/dmg/vhd/vmdk/qcow/hfs/squashfs/deb/rpm/crx/xpi/ar/PE/ELF 等，带密码可输入。
// 内容先解到临时缓存再列出，点任意文件用丰富预览/系统预览打开，包中包可继续预览。

struct ArchivePreviewView: View {
    let url: URL
    @State private var entries: [FileEntry] = []
    @State private var relativePaths: [String: String] = [:]
    @State private var loading = false
    @State private var loaded = false
    @State private var showContents = false
    @State private var errorText = ""
    @State private var showPassword = false
    @State private var password = ""
    @State private var previewURL: URL?
    @State private var shareURL: URL?
    @State private var message = ""
    @State private var tempDir: URL?
    @State private var currentDir: URL?

    var extLabel: String {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.gz") { return "TGZ" }
        if name.hasSuffix(".tar.bz2") { return "TBZ" }
        if name.hasSuffix(".tar.xz") { return "TXZ" }
        let ext = url.pathExtension.uppercased()
        return ext.isEmpty ? "文件" : ext
    }
    var sizeText: String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return formatBytes(Int64(size))
    }
    var fileCount: Int { entries.filter { !$0.isDirectory }.count }

    var body: some View {
        ZStack {
            LiquidGlassBackground()
            if showContents {
                contentsList
            } else {
                summaryPage
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Button { shareURL = url } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.title3)
                    .frame(width: 54, height: 54)
            }
            .glassCard(cornerRadius: 27)
            .padding(.trailing, 20)
            .padding(.bottom, 24)
        }
        .sheet(item: $previewURL) { target in
            PreviewSheet(url: target)
        }
        .sheet(item: $shareURL) { target in
            ShuShareSheet(url: target)
        }
        .alert("输入解压密码", isPresented: $showPassword) {
            SecureField("密码（支持中文）", text: $password)
            Button("取消", role: .cancel) { password = "" }
            Button("预览") {
                let pw = password
                password = ""
                Task { await load(password: pw, reveal: true) }
            }
        } message: {
            Text("这个压缩包可能带密码，输入后预览内容。")
        }
        .alert("提示", isPresented: Binding(
            get: { !message.isEmpty },
            set: { if !$0 { message = "" } })) {
            Button("好的", role: .cancel) { message = "" }
        } message: {
            Text(message)
        }
        .onAppear {
            if !loaded && !loading {
                Task { await load(password: nil, reveal: false) }
            }
        }
    }

    var summaryPage: some View {
        VStack(spacing: 14) {
            Spacer()
            archiveIcon
            Text(url.lastPathComponent)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 32)
            Text(sizeText).foregroundStyle(.secondary)
            if loading {
                ProgressView("正在读取内容…")
            } else if loaded {
                Text("\(fileCount) 份文件").foregroundStyle(.secondary)
            } else if !errorText.isEmpty {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Button {
                if loaded {
                    showContents = true
                } else if ArchiveEngine.needsPasswordHint(url) {
                    showPassword = true
                } else {
                    Task { await load(password: nil, reveal: true) }
                }
            } label: {
                Text("预览内容").font(.body)
            }
            .padding(.top, 10)
            if loaded {
                Button {
                    Task { await extractToDocuments() }
                } label: {
                    Label("解压到 Shu 文件", systemImage: "doc.zipper")
                }
                .buttonStyle(.bordered)
                .glassCard(cornerRadius: 12)
            }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var archiveIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(LinearGradient(colors: [Color.white, Color(white: 0.92)],
                                     startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
            VStack(spacing: 6) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 54))
                    .foregroundStyle(Color(white: 0.62))
                Text(extLabel)
                    .font(.headline)
                    .foregroundStyle(Color(white: 0.62))
            }
        }
        .frame(width: 128, height: 160)
    }

    // 当前层级的文件和文件夹（点文件夹进入，点文件查看）
    var currentEntries: [FileEntry] {
        let dir = currentDir ?? tempDir
        guard let dir else { return [] }
        return entries.filter { $0.url.deletingLastPathComponent().path == dir.path }
            .sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    var contentsList: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    if let currentDir, let tempDir, currentDir.path != tempDir.path {
                        self.currentDir = currentDir.deletingLastPathComponent()
                    } else {
                        showContents = false
                    }
                } label: {
                    Label("返回", systemImage: "chevron.left")
                }
                Spacer()
                Text(currentDir?.lastPathComponent ?? "\(fileCount) 份文件")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button {
                    Task { await extractToDocuments() }
                } label: {
                    Text("全部解压")
                }
                .font(.footnote)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            List(currentEntries) { entry in
                Button {
                    if entry.isDirectory {
                        currentDir = entry.url
                    } else {
                        previewURL = entry.url
                    }
                } label: {
                    HStack(spacing: 12) {
                        FileThumbnail(entry: entry, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(entry.isDirectory ? "文件夹" : entry.sizeText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    func load(password: String?, reveal: Bool) async {
        loading = true
        defer { loading = false }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shu-archive-preview-\(abs(url.path.hashValue))", isDirectory: true)
        let result = await Task.detached(priority: .userInitiated) { () -> (Int, String) in
            try? FileManager.default.removeItem(at: dir)
            return ArchiveEngine.extract(file: url, password: password, to: dir)
        }.value
        if result.0 > 0 {
            tempDir = dir
            var found: [FileEntry] = []
            var rel: [String: String] = [:]
            if let enumerator = FileManager.default.enumerator(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]) {
                for case let file as URL in enumerator {
                    let entry = FileEntry(url: file)
                    found.append(entry)
                    rel[file.path] = String(file.path.dropFirst(dir.path.count + 1))
                }
            }
            found.sort {
                (rel[$0.url.path] ?? $0.name).localizedStandardCompare(rel[$1.url.path] ?? $1.name) == .orderedAscending
            }
            entries = found
            relativePaths = rel
            currentDir = dir
            loaded = true
            errorText = ""
            if reveal { showContents = true }
        } else {
            loaded = false
            errorText = result.1
            if reveal && ArchiveEngine.needsPasswordHint(url) {
                showPassword = true
            }
        }
    }

    func extractToDocuments() async {
        let base = ArchiveEngine.stripExt(url.lastPathComponent)
        let dest = FileStore.uniqueURL(in: FileStore.documents, name: base + " 解压")
        if let tempDir, loaded {
            do {
                try FileManager.default.copyItem(at: tempDir, to: dest)
                message = "已解压到「\(dest.lastPathComponent)」，在 Shu 文件里"
                return
            } catch {
                // 拷贝失败就重新解压
            }
        }
        let result = await Task.detached(priority: .userInitiated) {
            ArchiveEngine.extract(file: url, password: nil, to: dest)
        }.value
        message = result.0 > 0
            ? "已解压到「\(dest.lastPathComponent)」，在 Shu 文件里"
            : result.1
    }
}

// MARK: - 原版 Shu 文件夹图标（浅蓝文件夹 + 分类符号，压缩文档为彩色书脊）

struct ShuFolderIcon: View {
    let symbol: String
    var books: Bool = false

    var body: some View {
        if books {
            HStack(spacing: 2) {
                book(color: Color(red: 0.55, green: 0.85, blue: 0.25))
                book(color: Color(red: 0.35, green: 0.65, blue: 0.95))
                book(color: Color(red: 0.75, green: 0.40, blue: 0.90))
            }
            .frame(width: 64, height: 48)
        } else {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(red: 0.45, green: 0.78, blue: 0.98))
                    .frame(width: 30, height: 12)
                    .offset(x: 2, y: 0)
                RoundedRectangle(cornerRadius: 7)
                    .fill(LinearGradient(
                        colors: [Color(red: 0.62, green: 0.86, blue: 1.0),
                                 Color(red: 0.38, green: 0.74, blue: 0.98)],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: 64, height: 42)
                    .offset(y: 7)
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color(red: 0.15, green: 0.45, blue: 0.75).opacity(0.75))
                    .frame(width: 64, height: 42)
                    .offset(y: 9)
            }
            .frame(width: 64, height: 49)
        }
    }

    func book(color: Color) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(LinearGradient(colors: [color.opacity(0.75), color],
                                 startPoint: .leading, endPoint: .trailing))
            .frame(width: 16, height: 46)
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.55)).frame(height: 3).padding(.top, 5)
            }
    }
}
