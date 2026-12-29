import SwiftUI
import Foundation
import zlib
import Compression
import SWCompression
import libzstd

// MARK: - 压缩设置（密码保护 / 分卷压缩 / 压缩比 / 格式）

final class CompressSettings: ObservableObject {
    static let shared = CompressSettings()
    private let d = UserDefaults.standard
    @Published var passwordProtect: Bool { didSet { d.set(passwordProtect, forKey: "cmpPasswordProtect") } }
    @Published var splitCompress: Bool { didSet { d.set(splitCompress, forKey: "cmpSplit") } }
    @Published var level: Int { didSet { d.set(level, forKey: "cmpLevel") } } // 0 默认，1-9
    @Published var format: String { didSet { d.set(format, forKey: "cmpFormat") } } // zip / tar
    @Published var splitSizeMB: Int { didSet { d.set(splitSizeMB, forKey: "cmpSplitSizeMB") } }
    @Published var splitFormat: String { didSet { d.set(splitFormat, forKey: "cmpSplitFormat") } }
    @Published var batchOne: Bool { didSet { d.set(batchOne, forKey: "cmpBatchOne") } }
    @Published var password: String { didSet { d.set(password, forKey: "cmpPassword") } }
    @Published var encodingDetect: Bool { didSet { d.set(encodingDetect, forKey: "cmpEncodingDetect") } }

    init() {
        passwordProtect = d.bool(forKey: "cmpPasswordProtect")
        splitCompress = d.bool(forKey: "cmpSplit")
        level = d.object(forKey: "cmpLevel") as? Int ?? 0
        format = d.string(forKey: "cmpFormat") ?? "zip"
        splitSizeMB = d.object(forKey: "cmpSplitSizeMB") as? Int ?? 100
        splitFormat = d.string(forKey: "cmpSplitFormat") ?? "zip"
        batchOne = d.object(forKey: "cmpBatchOne") as? Bool ?? true
        password = d.string(forKey: "cmpPassword") ?? ""
        encodingDetect = d.object(forKey: "cmpEncodingDetect") as? Bool ?? true
    }
    var summary: String {
        "压缩格式:\(format), 压缩比:\(level == 0 ? "默认" : "\(level)"), \(batchOne ? "生成一个压缩包" : "每个文件一个压缩包")"
    }
}

struct CompressSettingsView: View {
    @ObservedObject private var s = CompressSettings.shared
    @State private var editPassword = false
    @State private var passwordText = ""
    @State private var editSplitSize = false
    @State private var splitSizeText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                caption("1-9 个等级 (值越大压缩率越高，但压缩速度越慢)")
                row("压缩比", value: s.level == 0 ? "默认" : "\(s.level)") {
                    ForEach(0...9, id: \.self) { v in
                        Button(v == 0 ? "默认" : "\(v)") { s.level = v }
                    }
                }
                caption("设置默认压缩格式")
                row("压缩格式", value: s.format) {
                    ForEach(["zip", "tar", "tar.gz", "tar.bz2", "gz", "bz2", "zst", "br", "7z"], id: \.self) { f in
                        Button(f) { s.format = f }
                    }
                }
                caption("设置分卷压缩时每个分卷的大小")
                row("压缩分卷大小", value: "\(s.splitSizeMB) MB") {
                    ForEach([1, 5, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 150, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 2000, 3000, 4000, 5000], id: \.self) { v in
                        Button("\(v) MB") { s.splitSizeMB = v }
                    }
                    Button("手动填写") {
                        splitSizeText = "\(s.splitSizeMB)"
                        editSplitSize = true
                    }
                }
                caption("设置默认分卷压缩格式")
                row("分卷压缩格式", value: s.splitFormat) {
                    ForEach(["zip", "tar", "tar.gz", "tar.bz2", "gz", "bz2", "zst", "br", "7z"], id: \.self) { f in
                        Button(f) { s.splitFormat = f }
                    }
                }
                caption("批量压缩时生成压缩包的方式")
                row("批量压缩方式", value: s.batchOne ? "生成一个压缩包" : "每个文件一个压缩包") {
                    Button("生成一个压缩包") { s.batchOne = true }
                    Button("每个文件一个压缩包") { s.batchOne = false }
                }
                caption("设置默认压缩密码")
                Button {
                    passwordText = s.password
                    editPassword = true
                } label: {
                    card {
                        Text("压缩密码").foregroundStyle(.primary)
                        Spacer()
                        Text(s.password.isEmpty ? "无" : "已设置").foregroundStyle(.secondary)
                    }
                }
                caption("自动识别压缩包编码类型")
                card {
                    Text("编码检测")
                    Spacer()
                    Text(s.encodingDetect ? "开启" : "关闭").foregroundStyle(.secondary)
                    Toggle("", isOn: $s.encodingDetect).labelsHidden()
                }
            }
            .padding(16)
        }
        .background(Color(.secondarySystemBackground))
        .navigationTitle("压缩设置")
        .navigationBarTitleDisplayMode(.inline)
        .alert("手动填写分卷大小", isPresented: $editSplitSize) {
            TextField("MB", text: $splitSizeText)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let v = Int(splitSizeText), v > 0 {
                    s.splitSizeMB = v
                }
            }
        } message: {
            Text("单位 MB，填正整数。")
        }
        .alert("压缩密码", isPresented: $editPassword) {
            SecureField("留空为无密码", text: $passwordText)
            Button("取消", role: .cancel) {}
            Button("保存") { s.password = passwordText }
        } message: {
            Text("打开「密码保护」后，压缩时用这个密码加密（zip 格式）。")
        }
    }

    func caption(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .padding(.leading, 16).padding(.bottom, -10)
    }
    func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack { content() }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 28))
    }
    func row<MenuContent: View>(_ title: String, value: String,
                                 @ViewBuilder menu: () -> MenuContent) -> some View {
        Menu {
            menu()
        } label: {
            card {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(value).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 压缩执行（zip 含 deflate 压缩比与 ZipCrypto 密码 / tar / 分卷）

enum Compressor {
    static func compress(source: URL, in dir: URL) -> (Bool, String) {
        let s = CompressSettings.shared
        if s.passwordProtect && s.password.isEmpty {
            return (false, "已开密码保护，先在「更多-压缩设置」里填压缩密码")
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir) else { return (false, "文件不存在") }
        // 批量方式：文件夹且每个文件一个包
        if isDir.boolValue && !s.batchOne {
            let items = (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? []
            var made: [String] = []
            for item in items {
                let r = makeArchive(source: item, in: dir, settings: s)
                if r.0 { made.append(r.1) }
            }
            return made.isEmpty ? (false, "压缩失败") : (true, "已生成 \(made.count) 个压缩包")
        }
        return makeArchive(source: source, in: dir, settings: s)
    }

    private static func makeArchive(source: URL, in dir: URL, settings s: CompressSettings) -> (Bool, String) {
        var format = s.splitCompress ? s.splitFormat : s.format
        if s.passwordProtect { format = "zip" } // tar 不支持密码，强制 zip
        let files = collect(source)
        guard !files.isEmpty else { return (false, "没有可压缩的文件") }
        let level = s.level == 0 ? 6 : s.level
        let data: Data
        var ext = format
        switch format {
        case "zip":
            data = makeZip(files, level: level, password: s.passwordProtect ? s.password : nil)
        case "tar":
            data = makeTar(files)
        case "tar.gz", "tar.bz2":
            let tar = makeTar(files)
            data = wrapCompress(tar, kind: String(format.dropFirst(4)), level: level) ?? tar
        case "7z":
            data = make7z(files)
        default: // gz / bz2 / xz / zst / br 单文件压缩，文件夹先打 tar
            if files.count == 1, let raw = try? Data(contentsOf: files[0].url) {
                data = wrapCompress(raw, kind: format, level: level) ?? raw
            } else {
                data = wrapCompress(makeTar(files), kind: format, level: level) ?? makeTar(files)
                ext = "tar." + format
            }
        }
        let base = source.lastPathComponent + "." + ext
        if s.splitCompress {
            let partSize = max(s.splitSizeMB, 1) * 1024 * 1024
            let count = max(1, (data.count + partSize - 1) / partSize)
            if count > 1 {
                for i in 0..<count {
                    let start = i * partSize
                    let end = min(start + partSize, data.count)
                    let name = String(format: "%@.%03d", base, i + 1)
                    let dest = FileStore.uniqueURL(in: dir, name: name)
                    guard (try? data.subdata(in: start..<end).write(to: dest)) != nil else {
                        return (false, "分卷写入失败")
                    }
                }
                return (true, "已分卷压缩为 \(count) 卷（\(base).001 起）")
            }
        }
        let dest = FileStore.uniqueURL(in: dir, name: base)
        guard (try? data.write(to: dest)) != nil else { return (false, "压缩失败") }
        return (true, "已压缩为 \(dest.lastPathComponent)")
    }

    private static func collect(_ source: URL) -> [(name: String, url: URL)] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue { return [(source.lastPathComponent, source)] }
        var files: [(String, URL)] = []
        let base = source.deletingLastPathComponent().path
        if let e = fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in e {
                if (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    files.append((String(file.path.dropFirst(base.count + 1)), file))
                }
            }
        }
        return files
    }

    // zip：deflate（压缩比 1-9）+ 可选 ZipCrypto 密码
    private static func makeZip(_ files: [(name: String, url: URL)], level: Int, password: String?) -> Data {
        var out = Data()
        var central = Data()
        for file in files {
            guard let raw = try? Data(contentsOf: file.url) else { continue }
            let nameData = Data(file.name.utf8)
            let crc = ZipArchive.crc32(raw)
            let deflated = deflateRaw(raw, level: level)
            let useDeflate = deflated != nil && deflated!.count < raw.count
            var payload = useDeflate ? deflated! : raw
            let method: UInt16 = useDeflate ? 8 : 0
            var flags: UInt16 = 0x0800
            if let password, !password.isEmpty {
                flags |= 0x0001
                var header = Data((0..<11).map { _ in UInt8.random(in: 0...255) })
                header.append(UInt8((crc >> 24) & 0xFF))
                payload = zipCryptoEncrypt(header + payload, password: password)
            }
            let offset = UInt32(out.count)
            out.appendLE(UInt32(0x04034b50))
            out.appendLE(UInt16(20)); out.appendLE(flags); out.appendLE(method)
            out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
            out.appendLE(crc); out.appendLE(UInt32(payload.count)); out.appendLE(UInt32(raw.count))
            out.appendLE(UInt16(nameData.count)); out.appendLE(UInt16(0))
            out.append(nameData); out.append(payload)
            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20)); central.appendLE(UInt16(20)); central.appendLE(flags)
            central.appendLE(method); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(crc); central.appendLE(UInt32(payload.count)); central.appendLE(UInt32(raw.count))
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
        return out
    }

    private static func deflateRaw(_ data: Data, level: Int) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        let status = deflateInit2_(&stream, Int32(level), Z_DEFLATED, -15, 8,
                                   Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        var out = Data(count: data.count + 1024)
        let outCapacity = out.count
        let result: Int32 = data.withUnsafeBytes { src in
            out.withUnsafeMutableBytes { dst in
                stream.next_in = UnsafeMutablePointer(mutating: src.baseAddress!.assumingMemoryBound(to: Bytef.self))
                stream.avail_in = uInt(data.count)
                stream.next_out = dst.baseAddress!.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = uInt(outCapacity)
                return zlib.deflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END else { return nil }
        out.count = Int(stream.total_out)
        return out
    }

    private static func zipCryptoEncrypt(_ data: Data, password: String) -> Data {
        var keys: [UInt32] = [0x12345678, 0x23456789, 0x34567890]
        func crcByte(_ crc: UInt32, _ b: UInt8) -> UInt32 {
            var c = crc ^ UInt32(b)
            for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
            return c
        }
        func update(_ b: UInt8) {
            keys[0] = crcByte(keys[0], b)
            keys[1] = keys[1] &+ (keys[0] & 0xFF)
            keys[1] = keys[1] &* 134775813 &+ 1
            keys[2] = crcByte(keys[2], UInt8((keys[1] >> 24) & 0xFF))
        }
        for b in [UInt8](password.utf8) { update(b) }
        var out = Data(count: data.count)
        for idx in 0..<data.count {
            let temp = keys[2] | 2
            let k = UInt8(((temp &* (temp ^ 1)) >> 8) & 0xFF)
            out[idx] = data[idx] ^ k
            update(data[idx])
        }
        return out
    }


    private static func wrapCompress(_ raw: Data, kind: String, level: Int) -> Data? {
        switch kind {
        case "gz":
            guard let body = deflateRaw(raw, level: level) else { return nil }
            var out = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255])
            out.append(body)
            out.appendLE(ZipArchive.crc32(raw))
            out.appendLE(UInt32(raw.count))
            return out
        case "bz2":
            return try? BZip2.compress(data: raw)
        case "zst":
            let bound = ZSTD_compressBound(raw.count)
            var out = Data(count: bound)
            let written: Int = raw.withUnsafeBytes { src in
                out.withUnsafeMutableBytes { dst in
                    ZSTD_compress(dst.baseAddress!, bound, src.baseAddress!, raw.count, Int32(level))
                }
            }
            guard written > 0, ZSTD_isError(written) == 0 else { return nil }
            out.count = written
            return out
        case "br":
            var out = Data(count: raw.count + 1024)
            let outCapacity = out.count
            let written: Int = raw.withUnsafeBytes { src in
                out.withUnsafeMutableBytes { dst in
                    compression_encode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), outCapacity,
                                              src.baseAddress!.assumingMemoryBound(to: UInt8.self), raw.count,
                                              nil, COMPRESSION_BROTLI)
                }
            }
            guard written > 0 else { return nil }
            out.count = written
            return out
        default:
            return nil
        }
    }

    // 7z 只存储（不压缩）打包
    private static func make7z(_ files: [(name: String, url: URL)]) -> Data {
        func num(_ v: UInt64) -> Data {
            // 7z 变长整数
            var mask: UInt8 = 0x80
            for i in 1...8 {
                let limit: UInt64 = i == 8 ? UInt64.max : (UInt64(1) << (7 * i))
                if v < limit {
                    var out = Data()
                    var first = mask == 0x80 && i == 1 ? UInt8(0) : mask
                    if i > 1 {
                        // 高位字节
                        let shift = 8 * (i - 1)
                        first = mask | UInt8((v >> shift) & UInt64(0xFF >> i))
                    } else {
                        first = UInt8(v)
                    }
                    out.append(first)
                    if i > 1 {
                        for j in 0..<(i - 1) {
                            out.append(UInt8((v >> (8 * j)) & 0xFF))
                        }
                    }
                    return out
                }
                mask = (mask >> 1) | 0x80
            }
            return Data([0xFF]) + withUnsafeBytes(of: v.littleEndian) { Data($0) }
        }
        var packed = Data()
        var names: [String] = []
        for file in files {
            guard let raw = try? Data(contentsOf: file.url) else { continue }
            packed.append(raw)
            names.append(file.name)
        }
        var header = Data()
        header.append(0x01) // Header
        header.append(0x04) // MainStreamsInfo
        header.append(0x06) // PackInfo
        header.append(num(0))
        header.append(num(1))
        header.append(0x09) // Size
        header.append(num(UInt64(packed.count)))
        header.append(0x0A) // CRC
        header.append(1)
        header.appendLE(ZipArchive.crc32(packed))
        header.append(0x00) // End PackInfo
        header.append(0x07) // UnpackInfo
        header.append(0x0B) // Folder
        header.append(num(1))
        header.append(0) // External
        header.append(num(1)) // NumCoders
        header.append(0x01) // coder id size 1, no attributes
        header.append(0x00) // Copy coder
        header.append(0x0C) // CodersUnpackSize
        header.append(num(UInt64(packed.count)))
        header.append(0x00) // End UnpackInfo
        header.append(0x00) // End MainStreamsInfo
        header.append(0x05) // FilesInfo
        header.append(num(UInt64(names.count)))
        var nameProp = Data([0]) // External
        for name in names {
            for unit in name.utf16 {
                nameProp.appendLE(unit)
            }
            nameProp.appendLE(UInt16(0))
        }
        header.append(0x11) // Name
        header.append(num(UInt64(nameProp.count)))
        header.append(nameProp)
        header.append(0x00) // End FilesInfo
        header.append(0x00) // End Header

        var out = Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0, 4])
        var startHeader = Data()
        startHeader.appendLE(UInt32(packed.count))
        startHeader.appendLE(UInt32(0))
        startHeader.appendLE(UInt32(header.count))
        startHeader.appendLE(UInt32(0))
        startHeader.appendLE(ZipArchive.crc32(header))
        out.appendLE(ZipArchive.crc32(startHeader))
        out.append(startHeader)
        out.append(packed)
        out.append(header)
        return out
    }

    // tar（ustar）
    private static func makeTar(_ files: [(name: String, url: URL)]) -> Data {
        var out = Data()
        for file in files {
            guard let raw = try? Data(contentsOf: file.url) else { continue }
            var header = Data(count: 512)
            func put(_ text: String, at offset: Int, length: Int) {
                let bytes = [UInt8](text.utf8.prefix(length))
                header.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
            }
            put(file.name, at: 0, length: 100)
            put("0000644\0", at: 100, length: 8)
            put("0000000\0", at: 108, length: 8)
            put("0000000\0", at: 116, length: 8)
            put(String(format: "%011o\0", raw.count), at: 124, length: 12)
            put(String(format: "%011o\0", Int(Date().timeIntervalSince1970)), at: 136, length: 12)
            for i in 148..<156 { header[i] = 0x20 }
            header[156] = UInt8(ascii: "0")
            put("ustar\0", at: 257, length: 6)
            put("00", at: 263, length: 2)
            let checksum = header.reduce(0) { $0 + Int($1) }
            put(String(format: "%06o\0 ", checksum), at: 148, length: 8)
            out.append(header)
            out.append(raw)
            let pad = (512 - raw.count % 512) % 512
            out.append(Data(count: pad))
        }
        out.append(Data(count: 1024))
        return out
    }
}

// MARK: - 长按菜单里的压缩子菜单（在解压到这里上面）

struct CompressMenuItems: View {
    let onCompress: () -> Void
    let onSettings: () -> Void
    @ObservedObject private var s = CompressSettings.shared
    var body: some View {
        Menu {
            Button { onCompress() } label: { Label("开始压缩", systemImage: "archivebox.fill") }
            Button { s.passwordProtect.toggle() } label: {
                Label("密码保护\(s.passwordProtect ? "（开）" : "（关）")",
                      systemImage: s.passwordProtect ? "checkmark.circle.fill" : "circle")
            }
            Button { s.splitCompress.toggle() } label: {
                Label("分卷压缩\(s.splitCompress ? "（开）" : "（关）")",
                      systemImage: s.splitCompress ? "checkmark.circle.fill" : "circle")
            }
            Button { onSettings() } label: { Label("压缩设置", systemImage: "slider.horizontal.3") }
        } label: {
            Label("压缩", systemImage: "archivebox")
        }
    }
}

// 选择圈（图标下方）
struct SelectionCircle: View {
    let selected: Bool
    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
    }
}

extension Compressor {
    // 多选压缩：批量方式为一个包时合并成一个，否则逐个压缩
    static func compress(sources: [URL], in dir: URL) -> (Bool, String) {
        let s = CompressSettings.shared
        if sources.count == 1 { return compress(source: sources[0], in: dir) }
        if !s.batchOne {
            var made = 0
            for src in sources where compress(source: src, in: dir).0 { made += 1 }
            return made > 0 ? (true, "已生成 \(made) 个压缩包") : (false, "压缩失败")
        }
        if s.passwordProtect && s.password.isEmpty {
            return (false, "已开密码保护，先在压缩设置里填压缩密码")
        }
        var files: [(name: String, url: URL)] = []
        for src in sources { files += collect(src) }
        guard !files.isEmpty else { return (false, "没有可压缩的文件") }
        // 借用单源打包逻辑：临时文件夹软链接不方便，直接按格式打包
        var format = s.splitCompress ? s.splitFormat : s.format
        if s.passwordProtect { format = "zip" }
        let level = s.level == 0 ? 6 : s.level
        let data: Data
        var ext = format
        switch format {
        case "zip":
            data = makeZip(files, level: level, password: s.passwordProtect ? s.password : nil)
        case "tar":
            data = makeTar(files)
        case "tar.gz", "tar.bz2":
            let tar = makeTar(files)
            data = wrapCompress(tar, kind: String(format.dropFirst(4)), level: level) ?? tar
        case "7z":
            data = make7z(files)
        default:
            data = wrapCompress(makeTar(files), kind: format, level: level) ?? makeTar(files)
            ext = "tar." + format
        }
        let base = "所选文件.\(ext)"
        if s.splitCompress {
            let partSize = max(s.splitSizeMB, 1) * 1024 * 1024
            let count = max(1, (data.count + partSize - 1) / partSize)
            if count > 1 {
                for i in 0..<count {
                    let name = String(format: "%@.%03d", base, i + 1)
                    let dest = FileStore.uniqueURL(in: dir, name: name)
                    guard (try? data.subdata(in: (i * partSize)..<min((i + 1) * partSize, data.count)).write(to: dest)) != nil else {
                        return (false, "分卷写入失败")
                    }
                }
                return (true, "已分卷压缩为 \(count) 卷")
            }
        }
        let dest = FileStore.uniqueURL(in: dir, name: base)
        guard (try? data.write(to: dest)) != nil else { return (false, "压缩失败") }
        return (true, "已压缩为 \(dest.lastPathComponent)")
    }
}
