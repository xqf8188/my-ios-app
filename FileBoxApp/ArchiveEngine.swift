import Foundation
import Compression
import CommonCrypto
import CryptoKit
import SWCompression
import UnrarKit
import libzstd

// 解压引擎：常规压缩 / 镜像 / 文件系统镜像 / 包文件
enum ArchiveEngine {
    static let extensions: Set<String> = [
        "zip","rar","7z","tar","tgz","gz","gzip","bz","bz2","bzip2","tbz","tbz2","xz","txz",
        "xar","xip","lz4","tlz","cpio","cpgz","zst","zstd","br",
        "iso","udf","nrg","cab","wim","dmg","vhd","vmdk","qcow","qcow2","uefif","fv","img",
        "ntfs","fat","mbr","gpt","hfs","hfsx","sfs","squashfs","ext","ext4","chm","mobi","azw","azw3",
        "deb","rpm","crx","xpi","ar","a","exe","dll","sys","elf","so","com","apk","ipa","jar","war","ear",
        "001","002"
    ]
    static func isArchive(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".tar.gz") || name.hasSuffix(".tar.bz2") || name.hasSuffix(".tar.xz")
            || name.hasSuffix(".tar.zst") || name.hasSuffix(".tar.lz4") { return true }
        if name.range(of: #"\.(zip|rar|7z)\.\d{3}$"#, options: .regularExpression) != nil { return true }
        if name.range(of: #"\.part\d+\.rar$"#, options: .regularExpression) != nil { return true }
        if name.range(of: #"\.z\d{2}$"#, options: .regularExpression) != nil { return true }
        return extensions.contains(url.pathExtension.lowercased())
    }
    static func needsPasswordHint(_ url: URL) -> Bool {
        ["zip","rar","7z"].contains(url.pathExtension.lowercased())
            || url.lastPathComponent.lowercased().contains(".zip.")
            || url.lastPathComponent.lowercased().contains(".rar")
    }

    // 返回 (成功数, 说明)
    static func extract(file: URL, password: String?, to destDir: URL) -> (Int, String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let name = file.lastPathComponent.lowercased()
        let ext = file.pathExtension.lowercased()
        do {
            // rar 交给 UnrarKit（自带多卷与密码，中文密码 UTF-8）
            if ext == "rar" || name.range(of: #"\.part\d+\.rar$"#, options: .regularExpression) != nil {
                let archive: URKArchive
                if let password, !password.isEmpty {
                    archive = try URKArchive(url: file, password: password)
                } else {
                    archive = try URKArchive(url: file)
                }
                try archive.extractFiles(to: destDir.path, overwrite: true)
                return (countFiles(destDir), "rar 解压完成")
            }
            let data = try mergedData(file)
            return try extract(data: data, name: name, ext: ext, password: password, to: destDir, depth: 0)
        } catch {
            return (0, "解压失败：\(error.localizedDescription)")
        }
    }

    static func countFiles(_ dir: URL) -> Int {
        var n = 0
        if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let u as URL in e {
                if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { n += 1 }
            }
        }
        return n
    }

    // 多卷合并：.001/.002…、.7z.001、.zip.001、.z01+.zip
    static func mergedData(_ file: URL) throws -> Data {
        let fm = FileManager.default
        let dir = file.deletingLastPathComponent()
        let name = file.lastPathComponent
        let lower = name.lowercased()
        func siblings() -> [String] { (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] }
        // xxx.001 / xxx.7z.001 / xxx.zip.001
        if let r = lower.range(of: #"\.\d{3}$"#, options: .regularExpression) {
            let base = String(name[..<r.lowerBound])
            var parts: [(Int, URL)] = []
            for s in siblings() {
                if s.lowercased().hasPrefix(base.lowercased() + "."),
                   let n = Int(s.suffix(3)), s.count == base.count + 4 {
                    parts.append((n, dir.appendingPathComponent(s)))
                }
            }
            if parts.count > 1 {
                var out = Data()
                for (_, u) in parts.sorted(by: { $0.0 < $1.0 }) { out.append(try Data(contentsOf: u)) }
                return out
            }
        }
        // xxx.z01 ... xxx.zip
        if lower.hasSuffix(".zip") || lower.range(of: #"\.z\d{2}$"#, options: .regularExpression) != nil {
            let base = String(name.dropLast(4))
            var parts: [(Int, URL)] = []
            for s in siblings() where s.lowercased().hasPrefix(base.lowercased() + ".z") {
                if let n = Int(s.suffix(2)) { parts.append((n, dir.appendingPathComponent(s))) }
            }
            if !parts.isEmpty {
                var out = Data()
                for (_, u) in parts.sorted(by: { $0.0 < $1.0 }) { out.append(try Data(contentsOf: u)) }
                let zipURL = dir.appendingPathComponent(base + ".zip")
                if fm.fileExists(atPath: zipURL.path) { out.append(try Data(contentsOf: zipURL)) }
                return out
            }
        }
        return try Data(contentsOf: file)
    }

    static func extract(data: Data, name: String, ext: String, password: String?, to dest: URL, depth: Int) throws -> (Int, String) {
        guard depth < 4 else { return (0, "嵌套层级太深") }
        let base = stripExt(name)
        switch true {
        case name.hasSuffix(".tar.gz") || ext == "tgz":
            return try tarEntries(try GzipArchive.unarchive(archive: data), dest)
        case name.hasSuffix(".tar.bz2") || ext == "tbz" || ext == "tbz2":
            return try tarEntries(try BZip2.decompress(data: data), dest)
        case name.hasSuffix(".tar.xz") || ext == "txz":
            return try tarEntries(try XZArchive.unarchive(archive: data), dest)
        case name.hasSuffix(".tar.zst"):
            return try tarEntries(try zstdDecompress(data), dest)
        case name.hasSuffix(".tar.lz4") || ext == "tlz":
            return try tarEntries(try lz4Decompress(data), dest)
        case ext == "zip" || ext == "xpi" || ext == "jar" || ext == "war" || ext == "ear" || ext == "apk" || ext == "ipa"
            || name.contains(".zip."):
            return try extractZip(data, password: password, dest)
        case ext == "crx":
            return try extractZip(try crxPayload(data), password: password, dest)
        case ext == "7z" || name.contains(".7z."):
            if let password, !password.isEmpty {
                return try SevenZipAES.extract(data: data, password: password, dest: dest)
            }
            do {
                let entries = try SevenZipContainer.open(container: data)
                return writeEntries(entries.map { ($0.info.name, $0.data, $0.info.name.hasSuffix("/")) }, dest, "7z 解压完成")
            } catch {
                return (0, "7z 解压失败，可能是带密码的 7z，请长按用「输入密码解压」")
            }
        case ext == "tar":
            return try tarEntries(data, dest)
        case ext == "gz" || ext == "gzip":
            return writeSingle(try GzipArchive.unarchive(archive: data), base, dest, depth, password)
        case ext == "bz" || ext == "bz2" || ext == "bzip2":
            return writeSingle(try BZip2.decompress(data: data), base, dest, depth, password)
        case ext == "xz":
            return writeSingle(try XZArchive.unarchive(archive: data), base, dest, depth, password)
        case ext == "lz4":
            return writeSingle(try lz4Decompress(data), base, dest, depth, password)
        case ext == "zst" || ext == "zstd":
            return writeSingle(try zstdDecompress(data), base, dest, depth, password)
        case ext == "br":
            return writeSingle(try appleDecompress(data, COMPRESSION_BROTLI), base, dest, depth, password)
        case ext == "cpio":
            return cpioEntries(data, dest)
        case ext == "cpgz":
            return cpioEntries(try GzipArchive.unarchive(archive: data), dest)
        case ext == "xar" || ext == "xip":
            return try xarEntries(data, dest)
        case ext == "deb" || ext == "ar" || ext == "a":
            return try arEntries(data, dest, depth, password)
        case ext == "rpm":
            return try rpmEntries(data, dest)
        case ext == "udf":
            return udfExtract(data, dest)
        case ext == "iso" || ext == "nrg":
            let isoResult = isoEntries(data, dest)
            if isoResult.0 > 0 { return isoResult }
            return udfExtract(data, dest)
        case ext == "cab":
            return try cabEntries(data, dest)
        case ext == "wim":
            return wimExtract(data, dest)
        case ext == "dmg":
            return dmgEntries(data, dest, depth, password)
        case ext == "vhd":
            return vhdEntries(data, dest, depth, password)
        case ext == "vmdk":
            return vmdkEntries(data, dest, depth, password)
        case ext == "qcow" || ext == "qcow2":
            return qcowEntries(data, dest, depth, password)
        case ext == "fat" || ext == "img":
            let r = fatEntries(data, dest)
            if r.0 > 0 { return r }
            return partitionEntries(data, dest, depth, password)
        case ext == "mbr" || ext == "gpt":
            return partitionEntries(data, dest, depth, password)
        case ext == "ntfs":
            return ntfsEntries(data, dest)
        case ext == "hfs" || ext == "hfsx":
            return hfsExtract(data, dest)
        case ext == "sfs" || ext == "squashfs":
            return squashfsExtract(data, dest)
        case ext == "uefif" || ext == "fv":
            return uefiEntries(data, dest)
        case ext == "exe" || ext == "dll" || ext == "sys":
            return peEntries(data, dest)
        case ext == "elf" || ext == "so":
            return elfEntries(data, dest)
        case ext == "com":
            try data.write(to: dest.appendingPathComponent("com.bin"))
            try "DOS COM 程序：无文件头，入口偏移 0x100，大小 \(data.count) 字节。已原样导出为 com.bin。\n"
                .write(to: dest.appendingPathComponent("说明.txt"), atomically: true, encoding: .utf8)
            return (2, "com 已导出")
        case ext == "chm":
            return chmExtract(data, dest)
        case ext == "mobi" || ext == "azw" || ext == "azw3":
            if let text = MobiReader.extractText(data) {
                try? text.write(to: dest.appendingPathComponent(base + ".html"), atomically: true, encoding: .utf8)
                return (1, "电子书正文已提取为 html")
            }
            return (0, "电子书解析失败（可能是 HUFF 压缩或加密）")
        case ext == "001" || ext == "002":
            // 合并后按魔数识别
            return try extractByMagic(data, dest, depth, password)
        default:
            return try extractByMagic(data, dest, depth, password)
        }
    }

    static func stripExt(_ name: String) -> String {
        var n = name
        for suf in [".tar.gz",".tar.bz2",".tar.xz",".tar.zst",".tar.lz4"] where n.hasSuffix(suf) {
            return String(n.dropLast(suf.count))
        }
        if let dot = n.lastIndex(of: ".") { n = String(n[..<dot]) }
        return n.isEmpty ? "output" : n
    }

    static func writeSingle(_ raw: Data, _ base: String, _ dest: URL, _ depth: Int, _ password: String?) -> (Int, String) {
        // 解出的若是 tar/cpio 继续拆
        if raw.count > 262, String(data: raw.subdata(in: 257..<262), encoding: .ascii) == "ustar" {
            if let r = try? tarEntries(raw, dest), r.0 > 0 { return r }
        }
        let name = base.contains(".") ? base : base + ".bin"
        try? raw.write(to: dest.appendingPathComponent(name))
        return (1, "已解压为 \(name)")
    }

    static func writeEntries(_ entries: [(String, Data?, Bool)], _ dest: URL, _ note: String) -> (Int, String) {
        let fm = FileManager.default
        var count = 0
        for (name, data, isDir) in entries {
            let clean = name.replacingOccurrences(of: "\\", with: "/")
            if clean.isEmpty || clean.contains("..") { continue }
            let target = dest.appendingPathComponent(clean)
            if isDir {
                try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else if let data {
                try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? data.write(to: target)) != nil { count += 1 }
            }
        }
        return (count, count > 0 ? note : "没有可解出的文件")
    }

    static func tarEntries(_ data: Data, _ dest: URL) throws -> (Int, String) {
        let entries = try TarContainer.open(container: data)
        return writeEntries(entries.map { ($0.info.name, $0.data, $0.info.type == .directory) }, dest, "tar 解压完成")
    }

    static func extractByMagic(_ data: Data, _ dest: URL, _ depth: Int, _ password: String?) throws -> (Int, String) {
        if data.count > 4 {
            let m = [UInt8](data.prefix(4))
            if m == [0x50,0x4B,0x03,0x04] { return try extractZip(data, password: password, dest) }
            if m == [0x37,0x7A,0xBC,0xAF] {
                let entries = try SevenZipContainer.open(container: data)
                return writeEntries(entries.map { ($0.info.name, $0.data, $0.info.name.hasSuffix("/")) }, dest, "7z 解压完成")
            }
            if m == [0x1F,0x8B,0x08,0x00] || m[0] == 0x1F && m[1] == 0x8B {
                return writeSingle(try GzipArchive.unarchive(archive: data), "output", dest, depth, password)
            }
            if m == [0x28,0xB5,0x2F,0xFD] { return writeSingle(try zstdDecompress(data), "output", dest, depth, password) }
            if String(data: data.prefix(8), encoding: .ascii) == "!<arch>\n" {
                return try arEntries(data, dest, depth, password)
            }
        }
        if data.count > 262, String(data: data.subdata(in: 257..<262), encoding: .ascii) == "ustar" {
            return try tarEntries(data, dest)
        }
        return (0, "无法识别的格式，或该格式暂不支持解压")
    }
}

// MARK: - 基础解压
extension ArchiveEngine {
    static func appleDecompress(_ data: Data, _ algo: compression_algorithm) throws -> Data {
        var out = Data()
        let chunk = 1 << 20
        var dst = [UInt8](repeating: 0, count: chunk)
        try data.withUnsafeBytes { (srcRaw: UnsafeRawBufferPointer) in
            try dst.withUnsafeMutableBufferPointer { dstBuf in
                var stream = compression_stream(dst_ptr: dstBuf.baseAddress!, dst_size: chunk,
                                                src_ptr: srcRaw.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                                src_size: data.count, state: nil)
                guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, algo) == COMPRESSION_STATUS_OK else {
                    throw NSError(domain: "Archive", code: 1, userInfo: [NSLocalizedDescriptionKey: "解压初始化失败"])
                }
                defer { compression_stream_destroy(&stream) }
                var status: compression_status = COMPRESSION_STATUS_OK
                repeat {
                    stream.dst_ptr = dstBuf.baseAddress!
                    stream.dst_size = chunk
                    status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = chunk - stream.dst_size
                    if produced > 0 { out.append(dstBuf.baseAddress!, count: produced) }
                    if status == COMPRESSION_STATUS_ERROR {
                        throw NSError(domain: "Archive", code: 2, userInfo: [NSLocalizedDescriptionKey: "数据损坏或格式不支持"])
                    }
                } while status == COMPRESSION_STATUS_OK
            }
        }
        return out
    }

    static func lz4Decompress(_ data: Data) throws -> Data {
        // LZ4 frame: Apple COMPRESSION_LZ4 是裸块；frame 需逐块处理
        if data.count > 4, [UInt8](data.prefix(4)) == [0x04,0x22,0x4D,0x18] {
            var pos = 4
            guard data.count > 7 else { throw err("lz4 数据太短") }
            let flg = data[pos]; pos += 1
            let hasContentSize = (flg >> 3) & 1 == 1
            let hasContentChecksum = (flg >> 2) & 1 == 1
            let hasBlockChecksum = (flg >> 4) & 1 == 1
            pos += 1 // BD
            if hasContentSize { pos += 8 }
            pos += 1 // HC
            var out = Data()
            while pos + 4 <= data.count {
                let blockSize = Int(data.u32(pos)); pos += 4
                if blockSize == 0 { break }
                let uncompressed = blockSize & 0x80000000 != 0
                let size = blockSize & 0x7FFFFFFF
                guard pos + size <= data.count else { break }
                let block = data.subdata(in: pos..<(pos + size)); pos += size
                if hasBlockChecksum { pos += 4 }
                if uncompressed { out.append(block) }
                else { out.append(try appleDecompress(block, COMPRESSION_LZ4)) }
            }
            _ = hasContentChecksum
            return out
        }
        return try appleDecompress(data, COMPRESSION_LZ4)
    }

    static func zstdDecompress(_ data: Data) throws -> Data {
        var out = Data()
        var offset = 0
        while offset < data.count {
            let frameSize = data.withUnsafeBytes { ptr -> Int in
                Int(ZSTD_findFrameCompressedSize(ptr.baseAddress!.advanced(by: offset), data.count - offset))
            }
            guard frameSize > 0, offset + frameSize <= data.count else { break }
            let contentSize = data.withUnsafeBytes { ptr -> UInt64 in
                ZSTD_getFrameContentSize(ptr.baseAddress!.advanced(by: offset), frameSize)
            }
            if contentSize != UInt64.max, contentSize != UInt64.max - 1 {
                var dst = Data(count: Int(contentSize))
                let written = dst.withUnsafeMutableBytes { d in
                    data.withUnsafeBytes { s in
                        ZSTD_decompress(d.baseAddress!, Int(contentSize),
                                        s.baseAddress!.advanced(by: offset), frameSize)
                    }
                }
                if ZSTD_isError(written) != 0 { throw err("zstd 解压失败") }
                dst.count = written
                out.append(dst)
            } else {
                // 流式
                guard let stream = ZSTD_createDStream() else { throw err("zstd 初始化失败") }
                defer { ZSTD_freeDStream(stream) }
                _ = ZSTD_initDStream(stream)
                var inBuf = ZSTD_inBuffer(src: nil, size: 0, pos: 0)
                var chunk = [UInt8](repeating: 0, count: 1 << 20)
                try data.withUnsafeBytes { s in
                    inBuf.src = s.baseAddress!.advanced(by: offset)
                    inBuf.size = frameSize
                    while inBuf.pos < inBuf.size {
                        var outBuf = ZSTD_outBuffer(dst: &chunk, size: chunk.count, pos: 0)
                        let r = ZSTD_decompressStream(stream, &outBuf, &inBuf)
                        if ZSTD_isError(r) != 0 { throw err("zstd 解压失败") }
                        if outBuf.pos > 0 { out.append(chunk, count: outBuf.pos) }
                        if r == 0 { break }
                    }
                }
            }
            offset += frameSize
        }
        if out.isEmpty { throw err("zstd 无输出") }
        return out
    }

    static func err(_ msg: String) -> NSError {
        NSError(domain: "Archive", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    static func inflateRaw(_ data: Data, expected: Int) -> Data? {
        if expected == 0 { return Data() }
        var dst = Data(count: expected)
        let written = dst.withUnsafeMutableBytes { d in
            data.withUnsafeBytes { s in
                compression_decode_buffer(d.baseAddress!.assumingMemoryBound(to: UInt8.self), expected,
                                          s.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        return written == expected ? dst : nil
    }
    static func zlibDecompress(_ data: Data) -> Data? {
        // 去 zlib 头尾后 raw inflate，大小未知用流式
        guard data.count > 6 else { return nil }
        return try? appleDecompress(data.subdata(in: 2..<(data.count - 4)), COMPRESSION_ZLIB)
    }
}

// MARK: - ZIP（含 ZipCrypto / WinZip AES 密码，中文密码 UTF-8）
extension ArchiveEngine {
    static func extractZip(_ data: Data, password: String?, _ dest: URL) throws -> (Int, String) {
        var eocd = -1
        var i = data.count - 22
        while i >= 0 {
            if data.u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw err("不是有效的 zip（找不到目录，可能分卷不全）") }
        let count = Int(data.u16(eocd + 10))
        var pos = Int(data.u32(eocd + 16))
        // zip64 EOCD
        if count == 0xFFFF || pos == 0xFFFFFFFF {
            var j = eocd - 20
            while j >= 0 {
                if data.u32(j) == 0x07064b50 {
                    let off = Int(data.u64(j + 8))
                    if off + 56 <= data.count, data.u32(off) == 0x06064b50 {
                        pos = Int(data.u64(off + 48))
                    }
                    break
                }
                j -= 1
            }
        }
        var entries: [(String, Data?, Bool)] = []
        var encrypted = false
        var failed = 0
        for _ in 0..<count {
            guard pos + 46 <= data.count, data.u32(pos) == 0x02014b50 else { break }
            let flags = data.u16(pos + 8)
            var method = Int(data.u16(pos + 10))
            let crc = data.u32(pos + 16)
            var compSize = Int(data.u32(pos + 20))
            var uncompSize = Int(data.u32(pos + 24))
            let nameLen = Int(data.u16(pos + 28))
            let extraLen = Int(data.u16(pos + 30))
            let commentLen = Int(data.u16(pos + 32))
            var localOffset = Int(data.u32(pos + 42))
            guard pos + 46 + nameLen + extraLen <= data.count else { break }
            let nameData = data.subdata(in: (pos + 46)..<(pos + 46 + nameLen))
            let detect = UserDefaults.standard.object(forKey: "cmpEncodingDetect") as? Bool ?? true
            let name = String(data: nameData, encoding: .utf8)
                ?? (detect ? String(data: nameData, encoding: String.Encoding(rawValue: 0x80000631)) : nil) // GB18030
                ?? ""
            let extra = data.subdata(in: (pos + 46 + nameLen)..<(pos + 46 + nameLen + extraLen))
            pos += 46 + nameLen + extraLen + commentLen
            // zip64 extra
            var aesStrength = 0
            var epos = 0
            while epos + 4 <= extra.count {
                let tag = extra.u16(epos); let len = Int(extra.u16(epos + 2))
                let body = epos + 4
                if tag == 0x0001 {
                    var p = body
                    if uncompSize == 0xFFFFFFFF { uncompSize = Int(extra.u64(p)); p += 8 }
                    if compSize == 0xFFFFFFFF { compSize = Int(extra.u64(p)); p += 8 }
                    if localOffset == 0xFFFFFFFF { localOffset = Int(extra.u64(p)) }
                } else if tag == 0x9901, len >= 7 {
                    aesStrength = Int(extra[body + 4])
                    method = Int(extra.u16(body + 5))
                }
                epos += 4 + len
            }
            if name.isEmpty || name.hasSuffix("/") { continue }
            guard localOffset + 30 <= data.count, data.u32(localOffset) == 0x04034b50 else { failed += 1; continue }
            let lNameLen = Int(data.u16(localOffset + 26))
            let lExtraLen = Int(data.u16(localOffset + 28))
            let start = localOffset + 30 + lNameLen + lExtraLen
            guard start + compSize <= data.count else { failed += 1; continue }
            var comp = data.subdata(in: start..<(start + compSize))
            if flags & 1 != 0 {
                encrypted = true
                guard let password, !password.isEmpty else { failed += 1; continue }
                if aesStrength > 0 {
                    guard let dec = winZipAESDecrypt(comp, password: password, strength: aesStrength) else { failed += 1; continue }
                    comp = dec
                } else {
                    guard let dec = zipCryptoDecrypt(comp, password: password, checkByte: UInt8((crc >> 24) & 0xFF)) else { failed += 1; continue }
                    comp = dec
                }
            }
            let raw: Data?
            switch method {
            case 0: raw = comp
            case 8: raw = inflateRaw(comp, expected: uncompSize)
            case 12: raw = try? BZip2.decompress(data: comp)
            case 14: raw = try? appleDecompress(comp, COMPRESSION_LZMA)
            case 93: raw = try? zstdDecompress(comp)
            case 95: raw = try? appleDecompress(comp, COMPRESSION_LZMA) // xz in zip 近似
            default: raw = nil
            }
            if let raw { entries.append((name, raw, false)) } else { failed += 1 }
        }
        let r = writeEntries(entries, dest, "zip 解压完成")
        if r.0 == 0 && encrypted {
            return (0, (password?.isEmpty ?? true) ? "这个 zip 有密码，请点「输入密码解压」" : "密码不正确或加密方式不支持")
        }
        return (r.0, failed > 0 ? "\(r.1)，\(failed) 个文件失败" : r.1)
    }

    // ZipCrypto
    static func zipCryptoDecrypt(_ data: Data, password: String, checkByte: UInt8) -> Data? {
        guard data.count > 12 else { return nil }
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
            let plain = data[idx] ^ k
            out[idx] = plain
            update(plain)
        }
        guard out[11] == checkByte else { return nil }
        return out.subdata(in: 12..<out.count)
    }

    // WinZip AES (AE-1/AE-2)
    static func winZipAESDecrypt(_ data: Data, password: String, strength: Int) -> Data? {
        let saltLen = [0, 8, 12, 16][min(strength, 3)]
        let keyLen = [0, 16, 24, 32][min(strength, 3)]
        guard data.count > saltLen + 2 + 10 else { return nil }
        let salt = data.subdata(in: 0..<saltLen)
        let verify = data.subdata(in: saltLen..<(saltLen + 2))
        let cipher = data.subdata(in: (saltLen + 2)..<(data.count - 10))
        let derived = pbkdf2SHA1(password: [UInt8](password.utf8), salt: [UInt8](salt),
                                 iterations: 1000, keyLength: keyLen * 2 + 2)
        guard derived.count == keyLen * 2 + 2 else { return nil }
        guard Data(derived.suffix(2)) == verify else { return nil }
        let encKey = Data(derived.prefix(keyLen))
        // AES-CTR，小端计数器从 1 开始
        var out = Data(count: cipher.count)
        var counter = [UInt8](repeating: 0, count: 16)
        counter[0] = 1
        var offset = 0
        while offset < cipher.count {
            guard let keystream = aesECBEncrypt(counter, key: encKey) else { return nil }
            let n = min(16, cipher.count - offset)
            for j in 0..<n { out[offset + j] = cipher[offset + j] ^ keystream[j] }
            offset += n
            // counter += 1 (little endian)
            var carry = 1
            for j in 0..<16 {
                let v = Int(counter[j]) + carry
                counter[j] = UInt8(v & 0xFF); carry = v >> 8
                if carry == 0 { break }
            }
        }
        return out
    }

    static func pbkdf2SHA1(password: [UInt8], salt: [UInt8], iterations: Int, keyLength: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: keyLength)
        let status = password.withUnsafeBufferPointer { pw in
            salt.withUnsafeBufferPointer { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     pw.baseAddress, password.count,
                                     s.baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                                     UInt32(iterations), &out, keyLength)
            }
        }
        return status == kCCSuccess ? out : []
    }

    static func aesECBEncrypt(_ block: [UInt8], key: Data) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: 16)
        var moved = 0
        let status = key.withUnsafeBytes { k in
            CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                    k.baseAddress, key.count, nil, block, 16, &out, 16, &moved)
        }
        return status == kCCSuccess ? out : nil
    }

    static func crxPayload(_ data: Data) throws -> Data {
        guard data.count > 16, String(data: data.prefix(4), encoding: .ascii) == "Cr24" else {
            throw err("不是有效的 crx")
        }
        let version = data.u32(4)
        if version == 3 {
            let headerLen = Int(data.u32(8))
            guard 12 + headerLen <= data.count else { throw err("crx 头损坏") }
            return data.subdata(in: (12 + headerLen)..<data.count)
        } else {
            let pubLen = Int(data.u32(8)); let sigLen = Int(data.u32(12))
            let start = 16 + pubLen + sigLen
            guard start <= data.count else { throw err("crx 头损坏") }
            return data.subdata(in: start..<data.count)
        }
    }
}

// MARK: - cpio / xar / ar(deb) / rpm
extension ArchiveEngine {
    static func cpioEntries(_ data: Data, _ dest: URL) -> (Int, String) {
        var entries: [(String, Data?, Bool)] = []
        var pos = 0
        func hex(_ off: Int, _ len: Int) -> Int {
            guard off + len <= data.count,
                  let s = String(data: data.subdata(in: off..<(off + len)), encoding: .ascii) else { return 0 }
            return Int(s, radix: 16) ?? 0
        }
        while pos + 110 <= data.count {
            let magic = String(data: data.subdata(in: pos..<(pos + 6)), encoding: .ascii) ?? ""
            guard magic == "070701" || magic == "070702" else { break }
            let mode = hex(pos + 14, 8)
            let nameSize = hex(pos + 94, 8)
            let fileSize = hex(pos + 54, 8)
            let nameStart = pos + 110
            guard nameStart + nameSize <= data.count else { break }
            let name = String(data: data.subdata(in: nameStart..<(nameStart + max(0, nameSize - 1))), encoding: .utf8) ?? ""
            var dataStart = nameStart + nameSize
            dataStart = (dataStart + 3) & ~3
            if name == "TRAILER!!!" { break }
            guard dataStart + fileSize <= data.count else { break }
            let isDir = (mode & 0o170000) == 0o040000
            entries.append((name, isDir ? nil : data.subdata(in: dataStart..<(dataStart + fileSize)), isDir))
            pos = (dataStart + fileSize + 3) & ~3
        }
        if entries.isEmpty { return (0, "cpio 解析失败（仅支持 newc 格式）") }
        return writeEntries(entries, dest, "cpio 解压完成")
    }

    static func xarEntries(_ data: Data, _ dest: URL) throws -> (Int, String) {
        guard data.count > 28, String(data: data.prefix(4), encoding: .ascii) == "xar!" else {
            throw err("不是有效的 xar/xip")
        }
        let headerSize = Int(data.u16be(4))
        let tocCompressed = Int(data.u64be(8))
        let tocUncompressed = Int(data.u64be(16))
        guard headerSize + tocCompressed <= data.count else { throw err("xar 目录损坏") }
        let tocData = data.subdata(in: headerSize..<(headerSize + tocCompressed))
        guard let toc = zlibDecompress(tocData) ?? inflateRaw(tocData, expected: tocUncompressed) else {
            throw err("xar 目录解压失败")
        }
        let heapStart = headerSize + tocCompressed
        let xml = String(data: toc, encoding: .utf8) ?? ""
        // 简易 XML 解析：逐个 <file> 取 name/offset/size/encoding
        var entries: [(String, Data?, Bool)] = []
        let fileBlocks = xml.components(separatedBy: "<file")
        for block in fileBlocks.dropFirst() {
            func tag(_ t: String) -> String? {
                guard let r1 = block.range(of: "<\(t)>"),
                      let r2 = block.range(of: "</\(t)>", range: r1.upperBound..<block.endIndex) else { return nil }
                return String(block[r1.upperBound..<r2.lowerBound])
            }
            guard let name = tag("name") else { continue }
            let type = tag("type") ?? "file"
            if type == "directory" { entries.append((name, nil, true)); continue }
            guard let offS = tag("offset"), let sizeS = tag("size"),
                  let off = Int(offS), let size = Int(sizeS) else { continue }
            let start = heapStart + off
            guard start + size <= data.count else { continue }
            var payload = data.subdata(in: start..<(start + size))
            if block.contains("application/x-gzip") || block.contains("application/zlib") {
                if let raw = zlibDecompress(payload) { payload = raw }
            } else if block.contains("application/x-bzip2") {
                if let raw = try? BZip2.decompress(data: payload) { payload = raw }
            } else if block.contains("application/x-xz") {
                if let raw = try? XZArchive.unarchive(archive: payload) { payload = raw }
            }
            entries.append((name, payload, false))
        }
        // 保存 toc 以便查看结构
        try? toc.write(to: dest.appendingPathComponent("xar-toc.xml"))
        let r = writeEntries(entries, dest, "xar/xip 解压完成")
        return (r.0 + 1, r.1)
    }

    static func arEntries(_ data: Data, _ dest: URL, _ depth: Int, _ password: String?) throws -> (Int, String) {
        guard data.count > 8, String(data: data.prefix(8), encoding: .ascii) == "!<arch>\n" else {
            throw err("不是有效的 ar/deb 包")
        }
        var pos = 8
        var entries: [(String, Data?, Bool)] = []
        var payloadResult: (Int, String)?
        while pos + 60 <= data.count {
            let header = data.subdata(in: pos..<(pos + 60))
            var name = (String(data: header.subdata(in: 0..<16), encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespaces)
            let sizeStr = (String(data: header.subdata(in: 48..<58), encoding: .ascii) ?? "")
                .trimmingCharacters(in: .whitespaces)
            guard let size = Int(sizeStr) else { break }
            var bodyStart = pos + 60
            var bodySize = size
            if name.hasPrefix("#1/"), let n = Int(name.dropFirst(3)) {
                name = String(data: data.subdata(in: bodyStart..<(bodyStart + n)), encoding: .utf8) ?? name
                bodyStart += n; bodySize -= n
            }
            name = name.replacingOccurrences(of: "/", with: "")
            guard bodyStart + bodySize <= data.count else { break }
            let body = data.subdata(in: bodyStart..<(bodyStart + bodySize))
            entries.append((name, body, false))
            // deb 的 data.tar.* 继续拆
            if name.hasPrefix("data.tar") {
                let sub = dest.appendingPathComponent("data")
                try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                payloadResult = try? extract(data: body, name: name, ext: (name as NSString).pathExtension,
                                             password: password, to: sub, depth: depth + 1)
            }
            pos = bodyStart + bodySize + (size % 2)
        }
        let r = writeEntries(entries, dest, "ar/deb 拆包完成")
        if let p = payloadResult {
            return (r.0 + p.0, "deb 拆包完成，data 内容已解到 data 文件夹")
        }
        return r
    }

    static func rpmEntries(_ data: Data, _ dest: URL) throws -> (Int, String) {
        guard data.count > 96, [UInt8](data.prefix(4)) == [0xED,0xAB,0xEE,0xDB] else {
            throw err("不是有效的 rpm")
        }
        var pos = 96
        func skipHeader(_ p: Int) -> Int? {
            guard p + 16 <= data.count, [UInt8](data.subdata(in: p..<(p + 3))) == [0x8E,0xAD,0xE8] else { return nil }
            let indexCount = Int(data.u32be(p + 8))
            let storeSize = Int(data.u32be(p + 12))
            return p + 16 + indexCount * 16 + storeSize
        }
        guard let afterSig = skipHeader(pos) else { throw err("rpm 签名头损坏") }
        pos = (afterSig + 7) & ~7
        guard let payloadStart = skipHeader(pos) else { throw err("rpm 头损坏") }
        let payload = data.subdata(in: payloadStart..<data.count)
        // payload 常见 gzip/xz/bz2/zstd/lzma 压缩的 cpio
        if payload.count > 2, payload[0] == 0x1F, payload[1] == 0x8B {
            return cpioEntries(try GzipArchive.unarchive(archive: payload), dest)
        }
        if payload.count > 6, [UInt8](payload.prefix(6)) == [0xFD,0x37,0x7A,0x58,0x5A,0x00] {
            return cpioEntries(try XZArchive.unarchive(archive: payload), dest)
        }
        if payload.count > 3, String(data: payload.prefix(3), encoding: .ascii) == "BZh" {
            return cpioEntries(try BZip2.decompress(data: payload), dest)
        }
        if payload.count > 4, [UInt8](payload.prefix(4)) == [0x28,0xB5,0x2F,0xFD] {
            return cpioEntries(try zstdDecompress(payload), dest)
        }
        return cpioEntries(payload, dest)
    }
}

// MARK: - ISO / CAB / WIM
extension ArchiveEngine {
    static func isoEntries(_ data: Data, _ dest: URL) -> (Int, String) {
        // 找 ISO9660 主卷描述符（nrg 等在前面有偏移，逐扇区扫描）
        var base = -1
        var sector = 16
        while sector * 2048 + 2048 <= data.count, sector < 64 {
            let off = sector * 2048
            if data[off] == 1, String(data: data.subdata(in: (off + 1)..<(off + 6)), encoding: .ascii) == "CD001" {
                base = off - 16 * 2048
                break
            }
            sector += 1
        }
        guard base >= 0 else { return (0, "没找到 ISO9660 卷（纯 UDF 镜像暂不支持）") }
        let pvd = base + 16 * 2048
        // 根目录记录在 PVD+156，34 字节
        let root = data.subdata(in: (pvd + 156)..<(pvd + 156 + 34))
        var count = 0
        func walk(extent: Int, size: Int, path: String, depth: Int) {
            guard depth < 12 else { return }
            var pos = base + extent * 2048
            let end = pos + size
            while pos < end, pos < data.count {
                let recLen = Int(data[pos])
                if recLen == 0 {
                    // 跳到下一扇区
                    pos = ((pos - base) / 2048 + 1) * 2048 + base
                    continue
                }
                guard pos + recLen <= data.count, recLen >= 34 else { break }
                let rec = data.subdata(in: pos..<(pos + recLen))
                let childExtent = Int(rec.u32(2))
                let childSize = Int(rec.u32(10))
                let flags = rec[25]
                let nameLen = Int(rec[32])
                var name = ""
                if nameLen > 0, 33 + nameLen <= rec.count {
                    let nameData = rec.subdata(in: 33..<(33 + nameLen))
                    // Joliet UCS-2 粗判
                    if nameData.count > 1, nameData[0] == 0 {
                        name = String(data: nameData, encoding: .utf16BigEndian) ?? ""
                    } else {
                        name = String(data: nameData, encoding: .utf8) ?? ""
                    }
                }
                pos += recLen
                if name.isEmpty || name == "\u{00}" || name == "\u{01}" { continue }
                if let semi = name.firstIndex(of: ";") { name = String(name[..<semi]) }
                name = name.lowercased()
                let childPath = path.isEmpty ? name : path + "/" + name
                if flags & 2 != 0 {
                    walk(extent: childExtent, size: childSize, path: childPath, depth: depth + 1)
                } else {
                    let start = base + childExtent * 2048
                    guard start + childSize <= data.count else { continue }
                    let target = dest.appendingPathComponent(childPath)
                    try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    if (try? data.subdata(in: start..<(start + childSize)).write(to: target)) != nil { count += 1 }
                }
            }
        }
        walk(extent: Int(root.u32(2)), size: Int(root.u32(10)), path: "", depth: 0)
        return (count, count > 0 ? "ISO 镜像已提取 \(count) 个文件" : "ISO 里没找到文件")
    }

    static func cabEntries(_ data: Data, _ dest: URL) throws -> (Int, String) {
        guard data.count > 36, String(data: data.prefix(4), encoding: .ascii) == "MSCF" else {
            throw err("不是有效的 cab")
        }
        let coffFiles = Int(data.u32(16))
        let cFolders = Int(data.u16(26))
        let cFiles = Int(data.u16(28))
        let flags = data.u16(30)
        var pos = 36
        if flags & 4 != 0 { // reserve area
            let cbCFHeader = Int(data.u16(pos)); pos += 4 + cbCFHeader
        }
        struct Folder { var coff: Int; var blocks: Int; var type: Int }
        var folders: [Folder] = []
        for _ in 0..<cFolders {
            guard pos + 8 <= data.count else { break }
            folders.append(Folder(coff: Int(data.u32(pos)), blocks: Int(data.u16(pos + 4)), type: Int(data.u16(pos + 6))))
            pos += 8
            if flags & 4 != 0 { /* per-folder reserve skipped roughly */ }
        }
        // 解每个 folder 的数据流
        var folderData: [Data] = []
        for folder in folders {
            var p = folder.coff
            var out = Data()
            for _ in 0..<folder.blocks {
                guard p + 8 <= data.count else { break }
                let cbData = Int(data.u16(p + 4))
                let cbUncomp = Int(data.u16(p + 6))
                let start = p + 8
                guard start + cbData <= data.count else { break }
                let block = data.subdata(in: start..<(start + cbData))
                switch folder.type & 0xF {
                case 0: out.append(block)
                case 1: // MSZIP: 'CK' + deflate
                    if block.count > 2, let raw = inflateRaw(block.subdata(in: 2..<block.count), expected: cbUncomp) {
                        out.append(raw)
                    }
                case 3: // LZX
                    let windowBits = (folder.type >> 8) & 0x1F
                    let bits = windowBits >= 15 && windowBits <= 21 ? windowBits : 21
                    if let decoded = try? LZXDecoder.decompress(
                        block, windowBits: bits, outputSize: cbUncomp,
                        history: Array(out.suffix(1 << bits)), intelE8: out.isEmpty) {
                        out.append(Data(decoded))
                    }
                default: break // Quantum 暂不支持
                }
                p = start + cbData
            }
            folderData.append(out)
        }
        var entries: [(String, Data?, Bool)] = []
        var fpos = coffFiles
        for _ in 0..<cFiles {
            guard fpos + 16 <= data.count else { break }
            let size = Int(data.u32(fpos))
            let offset = Int(data.u32(fpos + 4))
            let folderIdx = Int(data.u16(fpos + 8))
            var nameEnd = fpos + 16
            while nameEnd < data.count, data[nameEnd] != 0 { nameEnd += 1 }
            let name = String(data: data.subdata(in: (fpos + 16)..<nameEnd), encoding: .utf8) ?? "file"
            fpos = nameEnd + 1
            if folderIdx < folderData.count {
                let stream = folderData[folderIdx]
                if offset + size <= stream.count {
                    entries.append((name, stream.subdata(in: offset..<(offset + size)), false))
                }
            }
        }
        let r = writeEntries(entries, dest, "cab 解压完成")
        if r.0 == 0 { return (0, "cab 解压失败") }
        return r
    }

    static func wimEntries(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 208, String(data: data.prefix(8), encoding: .ascii) == "MSWIM\0\0\0" else {
            return (0, "不是有效的 wim")
        }
        let flags = data.u32(16)
        let chunkSize = Int(data.u32(20))
        // 资源表：偏移 72 起的 RESHDR_DISK（size 7B + flags 1B, offset 8B, original 8B）
        func reshdr(_ off: Int) -> (Int, Int, Int) {
            let size = Int(data.u64(off) & 0x00FF_FFFF_FFFF_FFFF)
            let rflags = Int(data[off + 7])
            let offset = Int(data.u64(off + 8))
            let original = Int(data.u64(off + 16))
            return (size, offset, original | (rflags << 56))
        }
        _ = chunkSize
        let xml = reshdr(72 + 24) // 元数据之后是 XML? 实际顺序: rhMetadata(72) rhXml(96) rhBootMetadata(120) bootIndex(144) rhIntegrity(152)
        var count = 0
        var note = "wim 结构已解析"
        // XML 信息
        let (xmlSize, xmlOff, _) = xml
        if xmlOff + xmlSize <= data.count, xmlSize > 0 {
            let xmlData = data.subdata(in: xmlOff..<(xmlOff + xmlSize))
            if let text = String(data: xmlData, encoding: .utf16LittleEndian) {
                try? text.write(to: dest.appendingPathComponent("wim-info.xml"), atomically: true, encoding: .utf8)
                count += 1
            }
        }
        let compression = flags & 0x00020000 != 0 ? "LZX" : (flags & 0x00040000 != 0 ? "XPRESS" : "未压缩/LZMS")
        note += "，压缩方式 \(compression)"
        if compression != "未压缩/LZMS" {
            note += "；LZX/XPRESS 内部文件暂不支持提取，已导出 wim-info.xml 查看镜像信息"
        }
        return (count, note)
    }
}

// MARK: - DMG / VHD / VMDK / QCOW2
extension ArchiveEngine {
    static func dmgEntries(_ data: Data, _ dest: URL, _ depth: Int, _ password: String?) -> (Int, String) {
        guard data.count > 512 else { return (0, "dmg 太小") }
        let koly = data.subdata(in: (data.count - 512)..<data.count)
        guard String(data: koly.prefix(4), encoding: .ascii) == "koly" else {
            return (0, "不是有效的 dmg（找不到 koly 尾）")
        }
        let xmlOff = Int(koly.u64be(216))
        let xmlLen = Int(koly.u64be(224))
        guard xmlOff + xmlLen <= data.count, xmlLen > 0 else { return (0, "dmg 目录损坏") }
        let xmlData = data.subdata(in: xmlOff..<(xmlOff + xmlLen))
        guard let plist = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any],
              let resourceFork = plist["resource-fork"] as? [String: Any],
              let blkxList = resourceFork["blkx"] as? [[String: Any]] else {
            return (0, "dmg plist 解析失败")
        }
        var image = Data()
        for blkx in blkxList {
            guard let blob = blkx["Data"] as? Data, blob.count > 204 else { continue }
            // blkx 头 204 字节，之后每块 40 字节: type, comment, sectorOffset, sectorCount, compOffset, compLength
            var p = 204
            while p + 40 <= blob.count {
                let type = blob.u32be(p)
                let sectorCount = Int(blob.u64be(p + 16))
                let compOff = Int(blob.u64be(p + 24))
                let compLen = Int(blob.u64be(p + 32))
                p += 40
                if type == 0xFFFFFFFF || type == 0xFFFFFFFE { continue }
                let outSize = sectorCount * 512
                switch type {
                case 0x00000000: // zerofill
                    image.append(Data(count: outSize))
                case 0x00000001: // raw
                    if compOff + compLen <= data.count {
                        var chunk = data.subdata(in: compOff..<(compOff + compLen))
                        if chunk.count < outSize { chunk.append(Data(count: outSize - chunk.count)) }
                        image.append(chunk.prefix(outSize))
                    }
                case 0x80000005: // UDZO zlib
                    if compOff + compLen <= data.count,
                       let raw = zlibDecompress(data.subdata(in: compOff..<(compOff + compLen))) {
                        var chunk = raw
                        if chunk.count < outSize { chunk.append(Data(count: outSize - chunk.count)) }
                        image.append(chunk.prefix(outSize))
                    } else { image.append(Data(count: outSize)) }
                case 0x80000006: // UDIF bzip2
                    if compOff + compLen <= data.count,
                       let raw = try? BZip2.decompress(data: data.subdata(in: compOff..<(compOff + compLen))) {
                        var chunk = raw
                        if chunk.count < outSize { chunk.append(Data(count: outSize - chunk.count)) }
                        image.append(chunk.prefix(outSize))
                    } else { image.append(Data(count: outSize)) }
                case 0x80000007: // UDIF lzfse
                    if compOff + compLen <= data.count,
                       let raw = try? appleDecompress(data.subdata(in: compOff..<(compOff + compLen)), COMPRESSION_LZFSE) {
                        var chunk = raw
                        if chunk.count < outSize { chunk.append(Data(count: outSize - chunk.count)) }
                        image.append(chunk.prefix(outSize))
                    } else { image.append(Data(count: outSize)) }
                default:
                    image.append(Data(count: outSize))
                }
            }
        }
        guard !image.isEmpty else { return (0, "dmg 里没解出镜像数据（可能是加密 dmg）") }
        let sub = dest.appendingPathComponent("镜像内容")
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        if let r = try? extract(data: image, name: "image.img", ext: "img", password: password, to: sub, depth: depth + 1), r.0 > 0 {
            return r
        }
        try? image.write(to: dest.appendingPathComponent("dmg.img"))
        return (1, "dmg 已还原为 dmg.img（内部文件系统暂未识别）")
    }

    static func vhdEntries(_ data: Data, _ dest: URL, _ depth: Int, _ password: String?) -> (Int, String) {
        guard data.count > 512 else { return (0, "vhd 太小") }
        let footer = data.subdata(in: (data.count - 512)..<data.count)
        guard String(data: footer.prefix(8), encoding: .ascii) == "conectix" else {
            return (0, "不是有效的 vhd")
        }
        let diskType = footer.u32be(60)
        let currentSize = Int(footer.u64be(48))
        var image: Data
        if diskType == 2 { // fixed
            image = data.prefix(min(currentSize, data.count - 512))
        } else if diskType == 3 || diskType == 4 { // dynamic / differencing
            let dataOffset = Int(footer.u64be(16))
            guard dataOffset + 1024 <= data.count else { return (0, "vhd 动态头损坏") }
            let dyn = data.subdata(in: dataOffset..<(dataOffset + 1024))
            guard String(data: dyn.prefix(8), encoding: .ascii) == "cxsparse" else { return (0, "vhd 动态头损坏") }
            let batOff = Int(dyn.u64be(16))
            let maxEntries = Int(dyn.u32be(28))
            let blockSize = Int(dyn.u32be(32))
            image = Data(count: currentSize)
            let bitmapSectors = (blockSize / 512 / 8 + 511) / 512
            for i in 0..<maxEntries {
                guard batOff + i * 4 + 4 <= data.count else { break }
                let sector = data.u32be(batOff + i * 4)
                if sector == 0xFFFFFFFF { continue }
                let blockStart = Int(sector) * 512 + bitmapSectors * 512
                let destOff = i * blockSize
                let n = min(blockSize, currentSize - destOff)
                guard n > 0, blockStart + n <= data.count else { continue }
                image.replaceSubrange(destOff..<(destOff + n),
                                      with: data.subdata(in: blockStart..<(blockStart + n)))
            }
        } else {
            return (0, "不支持的 vhd 类型 \(diskType)")
        }
        let sub = dest.appendingPathComponent("镜像内容")
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        if let r = try? extract(data: image, name: "image.img", ext: "img", password: password, to: sub, depth: depth + 1), r.0 > 0 {
            return r
        }
        try? image.write(to: dest.appendingPathComponent("vhd.img"))
        return (1, "vhd 已还原为 vhd.img")
    }

    static func vmdkEntries(_ data: Data, _ dest: URL, _ depth: Int, _ password: String?) -> (Int, String) {
        // 文本描述文件
        if let text = String(data: data.prefix(1024), encoding: .utf8), text.contains("Disk DescriptorFile") {
            try? data.write(to: dest.appendingPathComponent("descriptor.txt"))
            return (1, "这是 vmdk 描述文件，数据在同目录的 -flat/-sparse 分片里，请对分片文件解压")
        }
        guard data.count > 512, data.u32(0) == 0x564D444B else { // KDMV
            // 可能是 flat 原始镜像
            let sub = dest.appendingPathComponent("镜像内容")
            try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            if let r = try? extract(data: data, name: "image.img", ext: "img", password: password, to: sub, depth: depth + 1), r.0 > 0 {
                return r
            }
            return (0, "不是有效的 vmdk sparse 镜像")
        }
        let grainSize = Int(data.u64(20)) // sectors
        let capacity = Int(data.u64(28)) * 512
        let rgdOffset = Int(data.u64(56)) * 512
        let numGTEsPerGT = Int(data.u32(76))
        var image = Data(count: capacity)
        // 读 redundant grain directory
        var gtIndex = 0
        while rgdOffset + gtIndex * 4 + 4 <= data.count {
            let gtSector = Int(data.u32(rgdOffset + gtIndex * 4))
            if gtSector == 0 { break }
            let gtOff = gtSector * 512
            for i in 0..<numGTEsPerGT {
                guard gtOff + i * 4 + 4 <= data.count else { break }
                let grainSector = Int(data.u32(gtOff + i * 4))
                if grainSector == 0 { continue }
                let grainOff = grainSector * 512
                guard grainOff + 12 <= data.count else { continue }
                let compSize = Int(data.u32(grainOff + 8))
                let destOff = (gtIndex * numGTEsPerGT + i) * grainSize * 512
                let grainBytes = grainSize * 512
                guard destOff < capacity else { continue }
                if compSize > 0, grainOff + 12 + compSize <= data.count {
                    if let raw = zlibDecompress(data.subdata(in: (grainOff + 12)..<(grainOff + 12 + compSize))) {
                        let n = min(raw.count, grainBytes, capacity - destOff)
                        image.replaceSubrange(destOff..<(destOff + n), with: raw.prefix(n))
                    }
                }
            }
            gtIndex += 1
            if gtIndex > 100000 { break }
        }
        let sub = dest.appendingPathComponent("镜像内容")
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        if let r = try? extract(data: image, name: "image.img", ext: "img", password: password, to: sub, depth: depth + 1), r.0 > 0 {
            return r
        }
        try? image.write(to: dest.appendingPathComponent("vmdk.img"))
        return (1, "vmdk 已还原为 vmdk.img")
    }

    static func qcowEntries(_ data: Data, _ dest: URL, _ depth: Int, _ password: String?) -> (Int, String) {
        guard data.count > 104, [UInt8](data.prefix(4)) == [0x51,0x46,0x49,0xFB] else {
            return (0, "不是有效的 qcow2")
        }
        let clusterBits = Int(data.u32be(20))
        let clusterSize = 1 << clusterBits
        let size = Int(data.u64be(24))
        let l1Size = Int(data.u32be(36))
        let l1Off = Int(data.u64be(40))
        let l2Entries = clusterSize / 8
        var image = Data(count: size)
        for i in 0..<l1Size {
            guard l1Off + i * 8 + 8 <= data.count else { break }
            let l1Entry = data.u64be(l1Off + i * 8)
            if l1Entry == 0 { continue }
            let l2Off = Int(l1Entry & 0x00FF_FFFF_FFFF_FE00)
            for j in 0..<l2Entries {
                guard l2Off + j * 8 + 8 <= data.count else { break }
                let l2Entry = data.u64be(l2Off + j * 8)
                if l2Entry == 0 { continue }
                let destOff = (i * l2Entries + j) * clusterSize
                guard destOff < size else { continue }
                let n = min(clusterSize, size - destOff)
                if l2Entry & (1 << 62) != 0 {
                    // 压缩簇
                    let csizeShift = 62 - (clusterBits - 8)
                    let additionalSectors = Int((l2Entry >> csizeShift) & UInt64((1 << (clusterBits - 8)) - 1))
                    let compOff = Int(l2Entry & ((1 << csizeShift) - 1))
                    let compLen = (additionalSectors + 1) * 512 - (compOff & 511)
                    guard compOff + compLen <= data.count else { continue }
                    let comp = data.subdata(in: compOff..<(compOff + compLen))
                    // qcow2 压缩是 raw deflate，窗口 -12
                    if let raw = inflateRaw(comp, expected: clusterSize) ?? zlibDecompress(comp) {
                        image.replaceSubrange(destOff..<(destOff + min(n, raw.count)), with: raw.prefix(n))
                    }
                } else {
                    let clusterOff = Int(l2Entry & 0x00FF_FFFF_FFFF_FE00)
                    guard clusterOff + n <= data.count else { continue }
                    image.replaceSubrange(destOff..<(destOff + n),
                                          with: data.subdata(in: clusterOff..<(clusterOff + n)))
                }
            }
        }
        let sub = dest.appendingPathComponent("镜像内容")
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        if let r = try? extract(data: image, name: "image.img", ext: "img", password: password, to: sub, depth: depth + 1), r.0 > 0 {
            return r
        }
        try? image.write(to: dest.appendingPathComponent("qcow2.img"))
        return (1, "qcow2 已还原为 qcow2.img")
    }
}

// MARK: - FAT / 分区表 / NTFS / HFS / SquashFS / UEFI
extension ArchiveEngine {
    static func fatEntries(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 512 else { return (0, "") }
        let bytesPerSector = Int(data.u16(11))
        let sectorsPerCluster = Int(data[13])
        let reserved = Int(data.u16(14))
        let fats = Int(data[16])
        let rootEntries = Int(data.u16(17))
        let fatSize16 = Int(data.u16(22))
        let fatSize32 = data.count > 40 ? Int(data.u32(36)) : 0
        let fatSize = fatSize16 != 0 ? fatSize16 : fatSize32
        guard bytesPerSector == 512 || bytesPerSector == 1024 || bytesPerSector == 2048 || bytesPerSector == 4096,
              sectorsPerCluster > 0, fats > 0, fatSize > 0 else { return (0, "") }
        let fatStart = reserved * bytesPerSector
        let rootDirSectors = (rootEntries * 32 + bytesPerSector - 1) / bytesPerSector
        let rootStart = fatStart + fats * fatSize * bytesPerSector
        let dataStart = rootStart + rootDirSectors * bytesPerSector
        let isFAT32 = rootEntries == 0
        let rootCluster = isFAT32 ? Int(data.u32(44)) : 0
        func clusterOffset(_ c: Int) -> Int { dataStart + (c - 2) * sectorsPerCluster * bytesPerSector }
        func nextCluster(_ c: Int) -> Int {
            if isFAT32 {
                let off = fatStart + c * 4
                guard off + 4 <= data.count else { return 0x0FFFFFFF }
                return Int(data.u32(off) & 0x0FFFFFFF)
            } else if fatSize16 > 0 {
                // FAT16 近似（FAT12 小盘可能不准）
                let off = fatStart + c * 2
                guard off + 2 <= data.count else { return 0xFFFF }
                return Int(data.u16(off))
            }
            return 0xFFFF
        }
        func readChain(_ start: Int, _ size: Int) -> Data {
            var out = Data()
            var c = start
            var guardCount = 0
            while c >= 2, c < (isFAT32 ? 0x0FFFFFF8 : 0xFFF8), guardCount < 100000 {
                let off = clusterOffset(c)
                let n = sectorsPerCluster * bytesPerSector
                guard off + n <= data.count else { break }
                out.append(data.subdata(in: off..<(off + n)))
                if size > 0, out.count >= size { break }
                c = nextCluster(c)
                guardCount += 1
            }
            return size > 0 ? out.prefix(size) : out
        }
        var count = 0
        func walkDir(_ dirData: Data, _ path: String, _ depth: Int) {
            guard depth < 12 else { return }
            var lfn = ""
            var pos = 0
            while pos + 32 <= dirData.count {
                let entry = dirData.subdata(in: pos..<(pos + 32))
                pos += 32
                if entry[0] == 0x00 { break }
                if entry[0] == 0xE5 { lfn = ""; continue }
                let attr = entry[11]
                if attr == 0x0F {
                    // LFN
                    var chars: [UInt16] = []
                    for range in [(1,11),(14,26),(28,32)] {
                        var p = range.0
                        while p + 1 < range.1 {
                            chars.append(entry.u16(p)); p += 2
                        }
                    }
                    let part = String(utf16CodeUnits: chars.filter { $0 != 0 && $0 != 0xFFFF }, count: chars.filter { $0 != 0 && $0 != 0xFFFF }.count)
                    lfn = part + lfn
                    continue
                }
                if attr & 0x08 != 0 { lfn = ""; continue } // 卷标
                var name = lfn
                if name.isEmpty {
                    let base = (String(data: entry.subdata(in: 0..<8), encoding: .ascii) ?? "").trimmingCharacters(in: .whitespaces)
                    let ext = (String(data: entry.subdata(in: 8..<11), encoding: .ascii) ?? "").trimmingCharacters(in: .whitespaces)
                    name = ext.isEmpty ? base : base + "." + ext
                }
                lfn = ""
                if name == "." || name == ".." { continue }
                let cluster = Int(entry.u16(26)) | (isFAT32 ? Int(entry.u16(20)) << 16 : 0)
                let size = Int(entry.u32(28))
                let childPath = path.isEmpty ? name : path + "/" + name
                if attr & 0x10 != 0 {
                    walkDir(readChain(cluster, 0), childPath, depth + 1)
                } else {
                    let content = readChain(cluster, size)
                    let target = dest.appendingPathComponent(childPath)
                    try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    if (try? content.write(to: target)) != nil { count += 1 }
                }
            }
        }
        if isFAT32 {
            walkDir(readChain(rootCluster, 0), "", 0)
        } else {
            let rootSize = rootEntries * 32
            guard rootStart + rootSize <= data.count else { return (0, "") }
            walkDir(data.subdata(in: rootStart..<(rootStart + rootSize)), "", 0)
        }
        return (count, count > 0 ? "FAT 镜像已提取 \(count) 个文件" : "")
    }

    static func partitionEntries(_ data: Data, _ dest: URL, _ depth: Int, _ password: String?) -> (Int, String) {
        guard data.count > 1024 else { return (0, "镜像太小") }
        var partitions: [(String, Int, Int)] = [] // name, offset, size
        // GPT
        if data.count > 512 + 92, String(data: data.subdata(in: 512..<520), encoding: .ascii) == "EFI PART" {
            let entriesLBA = Int(data.u64(512 + 72))
            let numEntries = Int(data.u32(512 + 80))
            let entrySize = Int(data.u32(512 + 84))
            for i in 0..<min(numEntries, 128) {
                let off = entriesLBA * 512 + i * entrySize
                guard off + entrySize <= data.count else { break }
                if data.subdata(in: off..<(off + 16)).allSatisfy({ $0 == 0 }) { continue }
                let first = Int(data.u64(off + 32))
                let last = Int(data.u64(off + 40))
                let nameData = data.subdata(in: (off + 56)..<(off + min(entrySize, 128)))
                var name = String(data: nameData, encoding: .utf16LittleEndian) ?? ""
                name = name.replacingOccurrences(of: "\0", with: "")
                if name.isEmpty { name = "partition\(i + 1)" }
                partitions.append((name, first * 512, (last - first + 1) * 512))
            }
        }
        // MBR
        if partitions.isEmpty, data.count > 512, data[510] == 0x55, data[511] == 0xAA {
            for i in 0..<4 {
                let off = 446 + i * 16
                let type = data[off + 4]
                if type == 0 { continue }
                let first = Int(data.u32(off + 8))
                let sectors = Int(data.u32(off + 12))
                partitions.append(("partition\(i + 1)-type\(String(format: "%02X", type))", first * 512, sectors * 512))
            }
        }
        guard !partitions.isEmpty else { return (0, "没找到分区表（MBR/GPT）") }
        var total = 0
        var notes: [String] = []
        for (name, off, size) in partitions {
            guard off + size <= data.count, size > 0 else { continue }
            let part = data.subdata(in: off..<(off + size))
            let sub = dest.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            if let r = try? extract(data: part, name: "part.img", ext: "img", password: password, to: sub, depth: depth + 1), r.0 > 0 {
                total += r.0; notes.append("\(name): \(r.1)")
            } else {
                try? part.write(to: dest.appendingPathComponent(name + ".img"))
                total += 1; notes.append("\(name): 已导出为 .img")
            }
        }
        return (total, notes.joined(separator: "；"))
    }

    static func ntfsEntries(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 512, String(data: data.subdata(in: 3..<11), encoding: .ascii)?.contains("NTFS") == true else {
            // 可能带分区偏移
            return partitionEntries(data, dest, 0, nil)
        }
        let bytesPerSector = Int(data.u16(11))
        let sectorsPerCluster = Int(data[13])
        let mftCluster = Int(data.u64(48))
        let recordSizeRaw = Int8(bitPattern: data[64])
        let recordSize = recordSizeRaw < 0 ? (1 << Int(-recordSizeRaw)) : Int(recordSizeRaw) * sectorsPerCluster * bytesPerSector
        let mftOff = mftCluster * sectorsPerCluster * bytesPerSector
        var count = 0
        var names: [String] = []
        var idx = 0
        while idx < 4096 {
            let off = mftOff + idx * recordSize
            guard off + recordSize <= data.count else { break }
            idx += 1
            guard String(data: data.subdata(in: off..<(off + 4)), encoding: .ascii) == "FILE" else { continue }
            let flags = data.u16(off + 22)
            if flags & 1 == 0 { continue }
            var attrOff = off + Int(data.u16(off + 20))
            var fileName = ""
            var dataRuns: Data?
            var residentData: Data?
            while attrOff + 16 <= off + recordSize {
                let type = data.u32(attrOff)
                if type == 0xFFFFFFFF { break }
                let len = Int(data.u32(attrOff + 4))
                if len <= 0 { break }
                let nonResident = data[attrOff + 8] != 0
                if type == 0x30, !nonResident {
                    let contentOff = attrOff + Int(data.u16(attrOff + 20))
                    let contentLen = Int(data.u32(attrOff + 16))
                    if contentOff + contentLen <= data.count, contentLen > 66 {
                        let nameLen = Int(data[contentOff + 64])
                        let nameStart = contentOff + 66
                        if nameStart + nameLen * 2 <= data.count {
                            fileName = String(data: data.subdata(in: nameStart..<(nameStart + nameLen * 2)),
                                              encoding: .utf16LittleEndian) ?? ""
                        }
                    }
                } else if type == 0x80 {
                    if nonResident {
                        let runsOff = attrOff + Int(data.u16(attrOff + 32))
                        let runsLen = len - Int(data.u16(attrOff + 32))
                        if runsOff + runsLen <= data.count {
                            dataRuns = data.subdata(in: runsOff..<(runsOff + runsLen))
                        }
                    } else {
                        let contentOff = attrOff + Int(data.u16(attrOff + 20))
                        let contentLen = Int(data.u32(attrOff + 16))
                        if contentOff + contentLen <= data.count {
                            residentData = data.subdata(in: contentOff..<(contentOff + contentLen))
                        }
                    }
                }
                attrOff += len
            }
            guard !fileName.isEmpty, !fileName.hasPrefix("$") else { continue }
            var content: Data?
            if let residentData { content = residentData }
            else if let dataRuns {
                var out = Data()
                var p = 0
                var currentLCN = 0
                while p < dataRuns.count, dataRuns[p] != 0 {
                    let lenBytes = Int(dataRuns[p] & 0xF)
                    let offBytes = Int(dataRuns[p] >> 4)
                    p += 1
                    guard p + lenBytes + offBytes <= dataRuns.count else { break }
                    var runLen = 0
                    for j in 0..<lenBytes { runLen |= Int(dataRuns[p + j]) << (j * 8) }
                    p += lenBytes
                    var runOff = 0
                    for j in 0..<offBytes { runOff |= Int(dataRuns[p + j]) << (j * 8) }
                    if offBytes > 0, dataRuns[p + offBytes - 1] & 0x80 != 0 {
                        runOff -= 1 << (offBytes * 8)
                    }
                    p += offBytes
                    currentLCN += runOff
                    let byteOff = currentLCN * sectorsPerCluster * bytesPerSector
                    let byteLen = runLen * sectorsPerCluster * bytesPerSector
                    if byteOff + byteLen <= data.count {
                        out.append(data.subdata(in: byteOff..<(byteOff + byteLen)))
                    }
                }
                content = out
            }
            if let content {
                let target = dest.appendingPathComponent(fileName)
                if (try? content.write(to: target)) != nil { count += 1; names.append(fileName) }
            }
        }
        return (count, count > 0 ? "NTFS 已提取 \(count) 个文件（平铺导出，不含目录层级）" : "NTFS 里没提取到文件")
    }

    static func hfsInfo(_ data: Data, _ dest: URL) -> (Int, String) {
        // HFS+ 卷头在偏移 1024
        guard data.count > 1536 else { return (0, "hfs 镜像太小") }
        let sig = String(data: data.subdata(in: 1024..<1026), encoding: .ascii) ?? ""
        var info = "签名: \(sig)\n"
        if sig == "H+" || sig == "HX" {
            let blockSize = data.u32be(1024 + 40)
            let totalBlocks = data.u32be(1024 + 44)
            let fileCount = data.u32be(1024 + 32)
            let folderCount = data.u32be(1024 + 36)
            info += "块大小: \(blockSize)\n总块数: \(totalBlocks)\n文件数: \(fileCount)\n文件夹数: \(folderCount)\n"
            info += "说明: HFS+ 目录 B 树提取暂未实现，已导出卷信息。\n"
        } else {
            info += "未识别为 HFS/HFS+ 卷头。\n"
        }
        try? info.write(to: dest.appendingPathComponent("hfs-卷信息.txt"), atomically: true, encoding: .utf8)
        return (1, "HFS 卷信息已导出（内部文件提取暂不支持）")
    }

    static func squashfsInfo(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 96, data.u32(0) == 0x73717368 else { return (0, "不是有效的 squashfs") }
        let inodes = data.u32(4)
        let blockSize = data.u32(12)
        let compression = data.u16(20)
        let compName = [1:"zlib",2:"lzma",3:"lzo",4:"xz",5:"lz4",6:"zstd"][Int(compression)] ?? "未知(\(compression))"
        let info = "SquashFS\ninode 数: \(inodes)\n块大小: \(blockSize)\n压缩: \(compName)\n说明: SquashFS 元数据块提取暂未实现，已导出卷信息。\n"
        try? info.write(to: dest.appendingPathComponent("squashfs-卷信息.txt"), atomically: true, encoding: .utf8)
        return (1, "SquashFS 卷信息已导出（内部文件提取暂不支持）")
    }

    static func uefiEntries(_ data: Data, _ dest: URL) -> (Int, String) {
        // 扫描 FV 签名 _FVH
        var count = 0
        var pos = 0
        var fvIndex = 0
        while pos + 64 <= data.count {
            if data.subdata(in: (pos + 40)..<(pos + 44)) == Data("_FVH".utf8) {
                let fvLen = Int(data.u64(pos + 32))
                let headerLen = Int(data.u16(pos + 48))
                fvIndex += 1
                var fpos = pos + headerLen
                let fvEnd = min(pos + fvLen, data.count)
                while fpos + 24 <= fvEnd {
                    let fileSize = Int(data[fpos + 20]) | Int(data[fpos + 21]) << 8 | Int(data[fpos + 22]) << 16
                    let fileType = data[fpos + 18]
                    if fileSize < 24 || fpos + fileSize > fvEnd { break }
                    if fileType != 0xF0 {
                        let guid = (0..<16).map { String(format: "%02x", data[fpos + $0]) }.joined()
                        let name = "fv\(fvIndex)-\(guid)-type\(String(format: "%02x", fileType)).bin"
                        if (try? data.subdata(in: fpos..<(fpos + fileSize))
                            .write(to: dest.appendingPathComponent(name))) != nil { count += 1 }
                    }
                    fpos += (fileSize + 7) & ~7
                }
                pos += max(fvLen, 64)
            } else {
                pos += 16
            }
        }
        return (count, count > 0 ? "UEFI 固件卷已拆出 \(count) 个文件" : "没找到 UEFI FV 卷")
    }
}

// MARK: - PE / ELF
extension ArchiveEngine {
    static func peEntries(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 64, data[0] == 0x4D, data[1] == 0x5A else { return (0, "不是 PE 文件") }
        let peOff = Int(data.u32(0x3C))
        guard peOff + 24 <= data.count, String(data: data.subdata(in: peOff..<(peOff + 4)), encoding: .ascii) == "PE\0\0" else {
            return (0, "PE 头损坏")
        }
        let machine = data.u16(peOff + 4)
        let numSections = Int(data.u16(peOff + 6))
        let optSize = Int(data.u16(peOff + 20))
        var info = "PE 文件\n机器类型: 0x\(String(format: "%04X", machine))\n节数: \(numSections)\n"
        var count = 0
        var pos = peOff + 24 + optSize
        for _ in 0..<numSections {
            guard pos + 40 <= data.count else { break }
            let name = (String(data: data.subdata(in: pos..<(pos + 8)), encoding: .ascii) ?? "")
                .replacingOccurrences(of: "\0", with: "")
            let rawSize = Int(data.u32(pos + 16))
            let rawPtr = Int(data.u32(pos + 20))
            info += "节 \(name): 偏移 \(rawPtr), 大小 \(rawSize)\n"
            if rawSize > 0, rawPtr + rawSize <= data.count {
                let safe = name.replacingOccurrences(of: "/", with: "_")
                if (try? data.subdata(in: rawPtr..<(rawPtr + rawSize))
                    .write(to: dest.appendingPathComponent("section-\(safe).bin"))) != nil { count += 1 }
            }
            pos += 40
        }
        // 覆盖层（overlay）
        if pos < data.count {
            let lastEnd = (0..<numSections).map { i -> Int in
                let p = peOff + 24 + optSize + i * 40
                return p + 40 <= data.count ? Int(data.u32(p + 20)) + Int(data.u32(p + 16)) : 0
            }.max() ?? 0
            if lastEnd > 0, lastEnd < data.count {
                try? data.subdata(in: lastEnd..<data.count).write(to: dest.appendingPathComponent("overlay.bin"))
                info += "覆盖层: \(data.count - lastEnd) 字节（已导出 overlay.bin，安装包常把数据放这里）\n"
                count += 1
            }
        }
        try? info.write(to: dest.appendingPathComponent("pe-结构.txt"), atomically: true, encoding: .utf8)
        return (count + 1, "PE 已拆出 \(count) 个节/覆盖层")
    }

    static func elfEntries(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 64, [UInt8](data.prefix(4)) == [0x7F,0x45,0x4C,0x46] else {
            return (0, "不是 ELF 文件")
        }
        let is64 = data[4] == 2
        let little = data[5] == 1
        func u16(_ o: Int) -> Int { little ? Int(data.u16(o)) : Int(data.u16be(o)) }
        func u32(_ o: Int) -> Int { little ? Int(data.u32(o)) : Int(data.u32be(o)) }
        func u64(_ o: Int) -> Int { little ? Int(data.u64(o)) : Int(data.u64be(o)) }
        var info = "ELF \(is64 ? "64" : "32") 位，\(little ? "小端" : "大端")\n"
        let shOff = is64 ? u64(40) : u32(32)
        let shEntSize = u16(is64 ? 58 : 46)
        let shNum = u16(is64 ? 60 : 48)
        let shStrIdx = u16(is64 ? 62 : 50)
        info += "节数: \(shNum)\n"
        func section(_ i: Int) -> (Int, Int, Int, Int) { // nameOff, type, offset, size
            let p = shOff + i * shEntSize
            guard p + shEntSize <= data.count else { return (0,0,0,0) }
            if is64 {
                return (u32(p), u32(p + 4), u64(p + 24), u64(p + 32))
            } else {
                return (u32(p), u32(p + 4), u32(p + 16), u32(p + 20))
            }
        }
        var strTab = Data()
        if shStrIdx < shNum {
            let (_, _, off, size) = section(shStrIdx)
            if off + size <= data.count { strTab = data.subdata(in: off..<(off + size)) }
        }
        var count = 0
        for i in 0..<shNum {
            let (nameOff, type, off, size) = section(i)
            var name = "section\(i)"
            if nameOff < strTab.count {
                var end = nameOff
                while end < strTab.count, strTab[end] != 0 { end += 1 }
                name = String(data: strTab.subdata(in: nameOff..<end), encoding: .utf8) ?? name
            }
            info += "节 \(name): 类型 \(type), 偏移 \(off), 大小 \(size)\n"
            if type != 8, size > 0, off + size <= data.count, !name.isEmpty {
                let safe = name.replacingOccurrences(of: "/", with: "_")
                if (try? data.subdata(in: off..<(off + size))
                    .write(to: dest.appendingPathComponent("section-\(safe).bin"))) != nil { count += 1 }
            }
        }
        try? info.write(to: dest.appendingPathComponent("elf-结构.txt"), atomically: true, encoding: .utf8)
        return (count + 1, "ELF 已拆出 \(count) 个节")
    }
}

// MARK: - Data 读数
extension Data {
    func u64(_ o: Int) -> UInt64 {
        guard o + 8 <= count else { return 0 }
        var v: UInt64 = 0
        for j in 0..<8 { v |= UInt64(self[o + j]) << (j * 8) }
        return v
    }
    func u16be(_ o: Int) -> UInt16 {
        guard o + 2 <= count else { return 0 }
        return UInt16(self[o]) << 8 | UInt16(self[o + 1])
    }
    func u32be(_ o: Int) -> UInt32 {
        guard o + 4 <= count else { return 0 }
        return UInt32(self[o]) << 24 | UInt32(self[o + 1]) << 16 | UInt32(self[o + 2]) << 8 | UInt32(self[o + 3])
    }
    func u64be(_ o: Int) -> UInt64 {
        guard o + 8 <= count else { return 0 }
        var v: UInt64 = 0
        for j in 0..<8 { v = v << 8 | UInt64(self[o + j]) }
        return v
    }
}
