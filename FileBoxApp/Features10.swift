import SwiftUI

// MARK: - WebDAV（外部数据：服务器文件浏览/下载/上传/删除/新建文件夹）

struct WebDAVServer: Identifiable, Codable {
    var id = UUID()
    var name: String
    var url: String
    var username: String
    var password: String
}

enum WebDAVStore {
    private static let key = "webdavServers"
    static func load() -> [WebDAVServer] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([WebDAVServer].self, from: data) else { return [] }
        return list
    }
    static func save(_ list: [WebDAVServer]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct WebDAVEntry: Identifiable {
    let name: String
    let href: String
    let isDirectory: Bool
    let size: Int64
    var id: String { href }
}

enum WebDAVClient {
    static func request(_ server: WebDAVServer, method: String, path: String, body: Data? = nil) -> URLRequest? {
        let base = server.url.hasSuffix("/") ? String(server.url.dropLast()) : server.url
        let full = path.hasPrefix("http") ? path : base + (path.hasPrefix("/") ? path : "/" + path)
        guard let url = URL(string: full.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? full) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        if !server.username.isEmpty {
            let auth = Data("\(server.username):\(server.password)".utf8).base64EncodedString()
            req.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    static func list(_ server: WebDAVServer, path: String) async throws -> [WebDAVEntry] {
        guard var req = request(server, method: "PROPFIND", path: path) else { throw URLError(.badURL) }
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("""
        <?xml version="1.0"?><propfind xmlns="DAV:"><prop><displayname/><resourcetype/><getcontentlength/></prop></propfind>
        """.utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NSError(domain: "WebDAV", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "服务器返回 \(http.statusCode)，检查地址和账号密码"])
        }
        return parse(data, currentPath: path)
    }

    static func parse(_ data: Data, currentPath: String) -> [WebDAVEntry] {
        let text = String(data: data, encoding: .utf8) ?? ""
        var entries: [WebDAVEntry] = []
        for block in text.components(separatedBy: "<response").dropFirst() {
            func tag(_ name: String) -> String? {
                for prefix in ["<\(name)>", "<d:\(name)>", "<D:\(name)>"] {
                    if let start = block.range(of: prefix),
                       let end = block.range(of: "</", range: start.upperBound..<block.endIndex) {
                        return String(block[start.upperBound..<end.lowerBound])
                    }
                }
                return nil
            }
            guard let hrefRaw = tag("href") else { continue }
            let href = hrefRaw.removingPercentEncoding ?? hrefRaw
            let isDir = block.contains("<collection") || href.hasSuffix("/")
            let name = tag("displayname")?.removingPercentEncoding
                ?? href.split(separator: "/").last.map(String.init) ?? href
            let size = Int64(tag("getcontentlength") ?? "") ?? 0
            // 跳过当前目录本身
            let normalizedCurrent = currentPath.hasSuffix("/") ? currentPath : currentPath + "/"
            if href == currentPath || href == normalizedCurrent { continue }
            if name.isEmpty { continue }
            entries.append(WebDAVEntry(name: name, href: href, isDirectory: isDir, size: size))
        }
        return entries.sorted { ($0.isDirectory ? 0 : 1, $0.name) < ($1.isDirectory ? 0 : 1, $1.name) }
    }

    static func download(_ server: WebDAVServer, entry: WebDAVEntry) async throws -> URL {
        guard let req = request(server, method: "GET", path: entry.href) else { throw URLError(.badURL) }
        let (temp, response) = try await URLSession.shared.download(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NSError(domain: "WebDAV", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "下载失败，服务器返回 \(http.statusCode)"])
        }
        let dest = FileStore.uniqueURL(in: FileStore.documents, name: entry.name)
        try FileManager.default.moveItem(at: temp, to: dest)
        return dest
    }

    static func upload(_ server: WebDAVServer, file: URL, to path: String) async throws {
        let name = file.lastPathComponent
        let target = (path.hasSuffix("/") ? path : path + "/") + name
        guard let req = request(server, method: "PUT", path: target) else { throw URLError(.badURL) }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let (_, response) = try await URLSession.shared.upload(for: req, fromFile: file)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NSError(domain: "WebDAV", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "上传失败，服务器返回 \(http.statusCode)"])
        }
    }

    static func delete(_ server: WebDAVServer, entry: WebDAVEntry) async throws {
        guard let req = request(server, method: "DELETE", path: entry.href) else { throw URLError(.badURL) }
        let (_, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NSError(domain: "WebDAV", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "删除失败，服务器返回 \(http.statusCode)"])
        }
    }

    static func mkdir(_ server: WebDAVServer, path: String, name: String) async throws {
        let target = (path.hasSuffix("/") ? path : path + "/") + name
        guard let req = request(server, method: "MKCOL", path: target) else { throw URLError(.badURL) }
        let (_, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NSError(domain: "WebDAV", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "新建文件夹失败，服务器返回 \(http.statusCode)"])
        }
    }
}

struct WebDAVListView: View {
    @State private var servers: [WebDAVServer] = WebDAVStore.load()
    @State private var showAdd = false
    @State private var editing: WebDAVServer?

    var body: some View {
        List {
            if servers.isEmpty {
                Text("还没有 WebDAV 服务器。点右上角加号添加，填服务器地址、账号和密码，比如坚果云、Nextcloud、群晖的 WebDAV 地址。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(servers) { server in
                NavigationLink {
                    WebDAVBrowserView(server: server, path: "/")
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name.isEmpty ? server.url : server.name)
                        Text(server.url)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .swipeActions {
                    Button("编辑") { editing = server }
                    Button("删除", role: .destructive) {
                        servers.removeAll { $0.id == server.id }
                        WebDAVStore.save(servers)
                    }
                }
            }
        }
        .navigationTitle("WebDAV")
        .toolbar {
            Button { showAdd = true } label: { Image(systemName: "plus") }
        }
        .sheet(isPresented: $showAdd) {
            WebDAVEditView(server: WebDAVServer(name: "", url: "https://", username: "", password: "")) { saved in
                servers.append(saved)
                WebDAVStore.save(servers)
            }
        }
        .sheet(item: $editing) { server in
            WebDAVEditView(server: server) { saved in
                if let idx = servers.firstIndex(where: { $0.id == saved.id }) {
                    servers[idx] = saved
                    WebDAVStore.save(servers)
                }
            }
        }
    }
}

struct WebDAVEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State var server: WebDAVServer
    var onSave: (WebDAVServer) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称（随便起）", text: $server.name)
                TextField("服务器地址 https://…", text: $server.url)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("账号", text: $server.username)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                SecureField("密码", text: $server.password)
            }
            .navigationTitle("WebDAV 服务器")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(server)
                        dismiss()
                    }
                    .disabled(server.url.count < 8)
                }
            }
        }
    }
}

struct WebDAVBrowserView: View {
    let server: WebDAVServer
    let path: String
    @State private var entries: [WebDAVEntry] = []
    @State private var loading = true
    @State private var message: String?
    @State private var showMkdir = false
    @State private var newFolderName = ""

    var body: some View {
        List {
            if loading {
                HStack { ProgressView(); Text("正在读取服务器…") }
            }
            ForEach(entries) { entry in
                if entry.isDirectory {
                    NavigationLink {
                        WebDAVBrowserView(server: server, path: entry.href)
                    } label: {
                        Label(entry.name, systemImage: "folder.fill")
                    }
                } else {
                    HStack {
                        Image(systemName: "doc")
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).lineLimit(1)
                            Text(formatBytes(entry.size))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("下载") { download(entry) }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .onDelete { offsets in
                for idx in offsets { delete(entries[idx]) }
            }
        }
        .navigationTitle(path == "/" ? (server.name.isEmpty ? "WebDAV" : server.name) : (path.split(separator: "/").last.map(String.init) ?? "WebDAV"))
        .toolbar {
            Menu {
                Button("上传文件") { uploadPick() }
                Button("新建文件夹") { showMkdir = true }
                Button("刷新") { Task { await reload() } }
            } label: {
                Image(systemName: "plus")
            }
        }
        .alert("新建文件夹", isPresented: $showMkdir) {
            TextField("文件夹名", text: $newFolderName)
            Button("创建") { mkdir() }
            Button("取消", role: .cancel) {}
        }
        .alert("提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
        .task { await reload() }
    }

    func reload() async {
        loading = true
        do {
            entries = try await WebDAVClient.list(server, path: path)
        } catch {
            message = error.localizedDescription
        }
        loading = false
    }

    func download(_ entry: WebDAVEntry) {
        Task {
            do {
                let dest = try await WebDAVClient.download(server, entry: entry)
                message = "已下载「\(dest.lastPathComponent)」到 Shu 文件"
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func delete(_ entry: WebDAVEntry) {
        Task {
            do {
                try await WebDAVClient.delete(server, entry: entry)
                await reload()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func mkdir() {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        newFolderName = ""
        guard !name.isEmpty else { return }
        Task {
            do {
                try await WebDAVClient.mkdir(server, path: path, name: name)
                await reload()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func uploadPick() {
        DocPicker.present(types: [.item], multiple: true) { urls in
            guard !urls.isEmpty else { return }
            Task {
                do {
                    for url in urls {
                        try await WebDAVClient.upload(server, file: url, to: path)
                    }
                    message = "已上传 \(urls.count) 个文件"
                    await reload()
                } catch {
                    message = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - iCloud 云盘（有容器直接打开，没有就说明替代办法）

struct ICloudView: View {
    @State private var containerURL: URL?
    @State private var checked = false

    var body: some View {
        Group {
            if let containerURL {
                FolderView(dir: containerURL, title: "iCloud 云盘")
            } else if checked {
                VStack(spacing: 16) {
                    Image(systemName: "icloud.slash")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                    Text("当前签名没有 iCloud 容器，Shu 自己的 iCloud 目录打不开。")
                        .multilineTextAlignment(.center)
                    Text("替代办法：在文件 App 里把 iCloud 文件分享或拷贝到 Shu，再回 Shu 打开。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .navigationTitle("iCloud 云盘")
            } else {
                ProgressView("正在检查 iCloud 容器…")
                    .navigationTitle("iCloud 云盘")
            }
        }
        .task {
            let url = await Task.detached(priority: .userInitiated) {
                FileManager.default.url(forUbiquityContainerIdentifier: "iCloud.com.weikanshijie.filebox")
            }.value
            if let url {
                let docs = url.appendingPathComponent("Documents/ShuFiles", isDirectory: true)
                try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
                containerURL = docs
            }
            checked = true
        }
    }
}
