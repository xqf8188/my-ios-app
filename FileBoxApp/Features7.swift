import SwiftUI
import UIKit
import AVFoundation
import CommonCrypto
import Compression
import CryptoKit
import Lottie
import LAME

// MARK: - Huffman 通用解码
struct HuffmanDecoder {
    let lengths: [Int]
    let maxBits: Int
    let symbolsByCode: [Int: Int] // key = (len << 20) | code
    init?(lengths: [Int]) {
        self.lengths = lengths
        maxBits = lengths.max() ?? 0
        guard maxBits > 0, maxBits <= 16 else { return nil }
        var blCount = [Int](repeating: 0, count: maxBits + 1)
        for l in lengths where l > 0 { blCount[l] += 1 }
        var code = 0
        var nextCode = [Int](repeating: 0, count: maxBits + 1)
        for bits in 1...maxBits {
            code = (code + blCount[bits - 1]) << 1
            nextCode[bits] = code
        }
        var map: [Int: Int] = [:]
        for (sym, l) in lengths.enumerated() where l > 0 {
            map[(l << 20) | nextCode[l]] = sym
            nextCode[l] += 1
        }
        symbolsByCode = map
    }
    func decode(_ reader: inout LZXBitReader) -> Int? {
        var code = 0
        for len in 1...maxBits {
            code = (code << 1) | reader.readBit()
            if let sym = symbolsByCode[(len << 20) | code] { return sym }
        }
        return nil
    }
}

// LZX 位流：16 位小端字，位从高到低
struct LZXBitReader {
    let data: Data
    var pos = 0
    var bitBuffer: UInt32 = 0
    var bitCount = 0
    init(_ data: Data) { self.data = data }
    mutating func fill() {
        while bitCount <= 16 {
            let word: UInt32
            if pos + 1 < data.count {
                word = UInt32(data[pos]) | (UInt32(data[pos + 1]) << 8)
                pos += 2
            } else if pos < data.count {
                word = UInt32(data[pos])
                pos += 1
            } else {
                word = 0
            }
            bitBuffer |= word << (16 - bitCount)
            bitCount += 16
        }
    }
    mutating func readBits(_ count: Int) -> Int {
        if count == 0 { return 0 }
        if bitCount < count { fill() }
        let value = Int(bitBuffer >> (32 - count))
        bitBuffer <<= count
        bitCount -= count
        return value
    }
    mutating func readBit() -> Int { readBits(1) }
    mutating func alignToWord() {
        let drop = bitCount % 16
        if drop > 0 {
            bitBuffer <<= drop
            bitCount -= drop
        }
    }
    mutating func readByte() -> UInt8 {
        // 未压缩块：先对齐，再从字节流读（位缓冲里可能有已读入的字节）
        alignToWord()
        // bitBuffer 高位保留 bitCount 位，即 bitCount/8 个字节
        if bitCount >= 8 {
            let b = UInt8(bitBuffer >> 24)
            bitBuffer <<= 8
            bitCount -= 8
            return b
        }
        guard pos < data.count else { return 0 }
        defer { pos += 1 }
        return data[pos]
    }
}

// MARK: - LZX 解码（cab / wim / chm 共用）
enum LZXDecoder {
    static let extraBits: [Int] = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13,14,14,15,15,16,16,17,17,17,17,17,17,17,17,17,17,17,17,17,17]
    static let positionBase: [Int] = {
        var base = [0]
        for i in 1..<50 {
            base.append(base[i - 1] + (1 << extraBits[i - 1]))
        }
        return base
    }()
    static func positionSlots(windowBits: Int) -> Int {
        switch windowBits {
        case 15: return 30
        case 16: return 32
        case 17: return 34
        case 18: return 36
        case 19: return 38
        case 20: return 42
        case 21: return 50
        default: return 30
        }
    }

    /// 解压一个 LZX 流（可带已有窗口历史，chm/wim 分块用）
    static func decompress(_ data: Data, windowBits: Int, outputSize: Int,
                           history: [UInt8] = [], intelE8: Bool = false, e8FileSize: Int = 0) throws -> [UInt8] {
        var reader = LZXBitReader(data)
        var output: [UInt8] = history
        let target = history.count + outputSize
        let slots = positionSlots(windowBits: windowBits)
        let mainElements = 256 + slots * 8
        var mainLengths = [Int](repeating: 0, count: mainElements)
        var lengthLengths = [Int](repeating: 0, count: 249)
        var r0 = 1, r1 = 1, r2 = 1

        // Intel E8 标志（cab/wim 流开头 1 位）
        var useE8 = intelE8
        var e8Size = e8FileSize
        if intelE8 {
            let flag = reader.readBit()
            if flag == 1 {
                let hi = reader.readBits(16)
                let lo = reader.readBits(16)
                e8Size = (hi << 16) | lo
            } else {
                useE8 = false
            }
        }

        func readLengths(_ lengths: inout [Int], range: Range<Int>, reader: inout LZXBitReader) throws {
            // pretree 20 个 4 位
            var preLengths = [Int](repeating: 0, count: 20)
            for i in 0..<20 { preLengths[i] = reader.readBits(4) }
            guard let preTree = HuffmanDecoder(lengths: preLengths) else {
                throw ArchiveEngine.err("LZX pretree 无效")
            }
            var i = range.lowerBound
            while i < range.upperBound {
                guard let sym = preTree.decode(&reader) else { throw ArchiveEngine.err("LZX 长度解码失败") }
                switch sym {
                case 17:
                    let count = reader.readBits(4) + 4
                    for _ in 0..<count where i < range.upperBound {
                        lengths[i] = 0; i += 1
                    }
                case 18:
                    let count = reader.readBits(5) + 20
                    for _ in 0..<count where i < range.upperBound {
                        lengths[i] = 0; i += 1
                    }
                case 19:
                    let count = reader.readBits(1) + 4
                    guard let delta = preTree.decode(&reader) else { throw ArchiveEngine.err("LZX 长度解码失败") }
                    for _ in 0..<count where i < range.upperBound {
                        lengths[i] = (lengths[i] - delta + 17) % 17
                        i += 1
                    }
                default:
                    lengths[i] = (lengths[i] - sym + 17) % 17
                    i += 1
                }
            }
        }

        while output.count < target {
            let blockType = reader.readBits(3)
            let blockSize: Int
            if blockType == 3 {
                // 未压缩块：对齐后读 R0/R1/R2（小端 32 位）+ 24 位块大小
                reader.alignToWord()
                var bytes: [UInt8] = []
                for _ in 0..<12 { bytes.append(reader.readByte()) }
                r0 = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
                r1 = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
                r2 = Int(bytes[8]) | Int(bytes[9]) << 8 | Int(bytes[10]) << 16 | Int(bytes[11]) << 24
                let hi = reader.readBits(8)
                let lo = reader.readBits(16)
                blockSize = (hi << 16) | lo
                let count = min(blockSize, target - output.count)
                for _ in 0..<count { output.append(reader.readByte()) }
                if blockSize % 2 == 1 { _ = reader.readByte() }
                continue
            }
            let hi = reader.readBits(16)
            let lo = reader.readBits(8)
            blockSize = (hi << 8) | lo
            let blockEnd = min(target, output.count + blockSize)

            var alignedTree: HuffmanDecoder?
            if blockType == 2 {
                var alignedLengths = [Int](repeating: 0, count: 8)
                for i in 0..<8 { alignedLengths[i] = reader.readBits(3) }
                alignedTree = HuffmanDecoder(lengths: alignedLengths)
            }
            // main tree 分两段读
            try readLengths(&mainLengths, range: 0..<256, reader: &reader)
            try readLengths(&mainLengths, range: 256..<mainElements, reader: &reader)
            try readLengths(&lengthLengths, range: 0..<249, reader: &reader)
            guard let mainTree = HuffmanDecoder(lengths: mainLengths),
                  let lengthTree = HuffmanDecoder(lengths: lengthLengths) else {
                throw ArchiveEngine.err("LZX Huffman 树无效")
            }

            while output.count < blockEnd {
                guard let sym = mainTree.decode(&reader) else {
                    throw ArchiveEngine.err("LZX 解码失败")
                }
                if sym < 256 {
                    output.append(UInt8(sym))
                    continue
                }
                let slot = (sym - 256) / 8
                var length = (sym - 256) % 8
                if length == 7 {
                    guard let extra = lengthTree.decode(&reader) else {
                        throw ArchiveEngine.err("LZX 长度解码失败")
                    }
                    length += extra
                }
                length += 2
                let offset: Int
                switch slot {
                case 0:
                    offset = r0
                case 1:
                    offset = r1
                    r1 = r0; r0 = offset
                case 2:
                    offset = r2
                    r2 = r0; r0 = offset
                default:
                    let extra = extraBits[slot]
                    var position: Int
                    if blockType == 2, extra >= 3 {
                        let high = reader.readBits(extra - 3)
                        guard let low = alignedTree?.decode(&reader) else {
                            throw ArchiveEngine.err("LZX 对齐解码失败")
                        }
                        position = positionBase[slot] + (high << 3) + low
                    } else if extra > 0 {
                        position = positionBase[slot] + reader.readBits(extra)
                    } else {
                        position = positionBase[slot]
                    }
                    offset = position - 2
                    r2 = r1; r1 = r0; r0 = offset
                }
                guard offset > 0, offset <= output.count else {
                    throw ArchiveEngine.err("LZX 偏移无效")
                }
                var src = output.count - offset
                for _ in 0..<length {
                    output.append(output[src])
                    src += 1
                }
            }
        }
        var result = Array(output[history.count..<target])
        if useE8, e8Size > 0 {
            result = e8Translate(result, fileSize: e8Size)
        }
        return result
    }

    static func e8Translate(_ input: [UInt8], fileSize: Int) -> [UInt8] {
        var data = input
        guard data.count > 10 else { return data }
        var i = 0
        while i < data.count - 5 {
            if data[i] == 0xE8 {
                var value = Int32(bitPattern: UInt32(data[i + 1]) | UInt32(data[i + 2]) << 8
                                  | UInt32(data[i + 3]) << 16 | UInt32(data[i + 4]) << 24)
                if value >= -Int32(i) && value < Int32(fileSize) {
                    value = value >= 0 ? value - Int32(i) : value + Int32(fileSize)
                    let v = UInt32(bitPattern: value)
                    data[i + 1] = UInt8(v & 0xFF)
                    data[i + 2] = UInt8((v >> 8) & 0xFF)
                    data[i + 3] = UInt8((v >> 16) & 0xFF)
                    data[i + 4] = UInt8((v >> 24) & 0xFF)
                }
                i += 5
            } else {
                i += 1
            }
        }
        return data
    }
}

// MARK: - XPRESS Huffman（wim）
enum XpressDecoder {
    static func decompress(_ data: Data, outputSize: Int) throws -> [UInt8] {
        // 512 个符号，每符号 4 位长度，两两打包
        guard data.count >= 256 else { throw ArchiveEngine.err("XPRESS 数据太短") }
        var lengths = [Int](repeating: 0, count: 512)
        for i in 0..<256 {
            lengths[i * 2] = Int(data[i] & 0x0F)
            lengths[i * 2 + 1] = Int(data[i] >> 4)
        }
        guard let tree = HuffmanDecoder(lengths: lengths) else {
            throw ArchiveEngine.err("XPRESS Huffman 树无效")
        }
        var reader = LZXBitReader(data.subdata(in: 256..<data.count))
        var output: [UInt8] = []
        output.reserveCapacity(outputSize)
        while output.count < outputSize {
            guard let sym = tree.decode(&reader) else { throw ArchiveEngine.err("XPRESS 解码失败") }
            if sym < 256 {
                output.append(UInt8(sym))
            } else {
                let value = sym - 256
                let lengthBits = value & 0x0F
                let positionBits = value >> 4
                var length = lengthBits
                if lengthBits == 15 {
                    length = 15 + reader.readBits(8)
                    if length == 270 {
                        length = reader.readBits(16)
                    }
                }
                length += 3
                var offset = 1
                if positionBits > 0 {
                    offset = (1 << positionBits) + reader.readBits(positionBits)
                }
                guard offset <= output.count else { throw ArchiveEngine.err("XPRESS 偏移无效") }
                var src = output.count - offset
                for _ in 0..<length {
                    output.append(output[src])
                    src += 1
                }
            }
        }
        return Array(output.prefix(outputSize))
    }
}

// MARK: - WIM 内部文件提取（XPRESS / LZX）
extension ArchiveEngine {
    static func wimExtract(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 208, String(data: data.prefix(8), encoding: .ascii) == "MSWIM\0\0\0" else {
            return (0, "不是有效的 wim")
        }
        let flags = data.u32(16)
        let chunkSize = max(32768, Int(data.u32(20)))
        let imageCount = Int(data.u32(44))
        func reshdr(_ off: Int) -> (size: Int, flags: Int, offset: Int, original: Int) {
            let raw = data.u64(off)
            return (Int(raw & 0x00FF_FFFF_FFFF_FFFF), Int(data[off + 7]),
                    Int(data.u64(off + 8)), Int(data.u64(off + 16)))
        }
        let compression: String
        if flags & 0x00040000 != 0 { compression = "LZX" }
        else if flags & 0x00020000 != 0 { compression = "XPRESS" }
        else if flags & 0x00080000 != 0 { compression = "LZMS" }
        else { compression = "未压缩" }

        func readResource(_ rh: (size: Int, flags: Int, offset: Int, original: Int)) -> Data? {
            guard rh.offset + rh.size <= data.count, rh.size > 0 else { return nil }
            let raw = data.subdata(in: rh.offset..<(rh.offset + rh.size))
            let isCompressed = rh.flags & 0x04 != 0 // RESHDR_FLAG_COMPRESSED
            if !isCompressed { return raw }
            // chunk table
            let numChunks = (rh.original + chunkSize - 1) / chunkSize
            let entrySize = rh.original > 0xFFFF_FFFF ? 8 : 4
            let tableSize = (numChunks - 1) * entrySize
            guard raw.count > tableSize else { return nil }
            var offsets: [Int] = [tableSize]
            for i in 0..<(numChunks - 1) {
                let v = entrySize == 8 ? Int(raw.u64(i * 8)) : Int(raw.u32(i * 4))
                offsets.append(tableSize + v)
            }
            offsets.append(raw.count)
            var out = Data()
            var history: [UInt8] = []
            for i in 0..<numChunks {
                let start = offsets[i], end = offsets[i + 1]
                guard start <= end, end <= raw.count else { return nil }
                let chunk = raw.subdata(in: start..<end)
                let expected = min(chunkSize, rh.original - out.count)
                if chunk.count == expected {
                    out.append(chunk)
                    history = Array(out.suffix(1 << 21))
                    continue
                }
                do {
                    let decoded: [UInt8]
                    if compression == "XPRESS" {
                        decoded = try XpressDecoder.decompress(chunk, outputSize: expected)
                    } else if compression == "LZX" {
                        decoded = try LZXDecoder.decompress(chunk, windowBits: 21, outputSize: expected,
                                                            history: history, intelE8: i == 0)
                    } else {
                        return nil // LZMS 暂不支持
                    }
                    out.append(Data(decoded))
                    history = Array(out.suffix(1 << 21))
                } catch {
                    return nil
                }
            }
            return out
        }

        // offset table：资源清单（按 SHA1 索引）
        let tableRH = reshdr(48)
        var resourcesBySHA: [Data: (size: Int, flags: Int, offset: Int, original: Int)] = [:]
        var metadataResources: [(size: Int, flags: Int, offset: Int, original: Int)] = []
        if tableRH.offset + tableRH.size <= data.count {
            var pos = tableRH.offset
            let end = tableRH.offset + tableRH.size
            while pos + 50 <= end {
                let rh = reshdr(pos)
                let sha = data.subdata(in: (pos + 30)..<(pos + 50))
                resourcesBySHA[sha] = rh
                if rh.flags & 0x02 != 0 { metadataResources.append(rh) } // METADATA
                pos += 50
            }
        }
        // XML
        var count = 0
        let xmlRH = reshdr(72)
        if let xmlData = readResource(xmlRH),
           let text = String(data: xmlData, encoding: .utf16LittleEndian) {
            try? text.write(to: dest.appendingPathComponent("wim-info.xml"), atomically: true, encoding: .utf8)
            count += 1
        }
        if compression == "LZMS" {
            return (count, "wim 是 LZMS 压缩，内部文件暂不支持，已导出 wim-info.xml")
        }
        // 每个镜像的元数据 -> 目录树
        var fileCount = 0
        for (imageIndex, metaRH) in metadataResources.enumerated() {
            guard let meta = readResource(metaRH), meta.count > 8 else { continue }
            let securitySize = Int(meta.u32(0))
            let rootOffset = 8 + securitySize
            func parseDentry(_ offset: Int, _ path: String, _ depth: Int) {
                guard depth < 32, offset + 102 <= meta.count else { return }
                let attributes = meta.u32(offset + 8)
                let subdirOffset = Int(meta.u64(offset + 16))
                let sha = meta.subdata(in: (offset + 72)..<(offset + 92))
                let shortNameLen = Int(meta.u16(offset + 100))
                var p = offset + 102 + shortNameLen
                if shortNameLen > 0 { p += 2 }
                p = (p + 7) & ~7
                guard p + 2 <= meta.count else { return }
                let fileNameLen = Int(meta.u16(p))
                p += 2
                guard p + fileNameLen <= meta.count else { return }
                let name = String(data: meta.subdata(in: p..<(p + fileNameLen)), encoding: .utf16LittleEndian) ?? ""
                let isDir = attributes & 0x10 != 0
                let fullPath = path.isEmpty ? name : (name.isEmpty ? path : path + "/" + name)
                if isDir {
                    if subdirOffset > 0 {
                        var child = subdirOffset
                        while child > 0, child + 8 <= meta.count {
                            let length = Int(meta.u64(child))
                            if length == 0 { break }
                            parseDentry(child, fullPath, depth + 1)
                            child += length
                        }
                    }
                } else if !name.isEmpty, let rh = resourcesBySHA[sha],
                          let content = readResource(rh) {
                    let prefix = metadataResources.count > 1 ? "镜像\(imageIndex + 1)/" : ""
                    let outURL = dest.appendingPathComponent(prefix + fullPath)
                    try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    if (try? content.write(to: outURL)) != nil { fileCount += 1 }
                }
            }
            parseDentry(rootOffset, "", 0)
        }
        let total = count + fileCount
        return (total, fileCount > 0
                ? "wim（\(compression)，\(imageCount) 个镜像）已提取 \(fileCount) 个文件"
                : "wim（\(compression)）内部文件提取失败，已导出 wim-info.xml")
    }
}

// MARK: - UDF 提取
extension ArchiveEngine {
    static func udfExtract(_ data: Data, _ dest: URL) -> (Int, String) {
        // 逻辑扇区 2048；AVDP 在扇区 256
        let sector = 2048
        func tag(_ off: Int) -> Int { off + 2 <= data.count ? Int(data.u16(off)) : -1 }
        var partitionStart = 0
        var partitionLength = 0
        var fileSetSector: Int?
        // 扫描卷描述符序列找分区描述符(5)与逻辑卷描述符(6)
        for s in 32..<512 {
            let off = s * sector
            guard off + 512 <= data.count else { break }
            switch tag(off) {
            case 5: // Partition Descriptor
                partitionStart = Int(data.u32(off + 188))
                partitionLength = Int(data.u32(off + 192))
            case 6: // Logical Volume Descriptor: 逻辑块大小在 212，文件集位置在分区映射后
                break
            case 256: // File Set Descriptor 在分区内，稍后找
                break
            default: break
            }
        }
        guard partitionStart > 0 else {
            return (0, "UDF 解析失败：找不到分区描述符（可能扇区大小不是 2048）")
        }
        _ = partitionLength
        // 分区内找 File Set Descriptor（tag 256），通常在逻辑块 0
        for lb in 0..<64 {
            let off = (partitionStart + lb) * sector
            if tag(off) == 256 {
                fileSetSector = lb
                break
            }
        }
        guard let fsdLB = fileSetSector else { return (0, "UDF 解析失败：找不到文件集描述符") }
        let fsdOff = (partitionStart + fsdLB) * sector
        // root directory ICB: long_ad 在偏移 400（length 4 + location 6? extent length 4, lbn 4, partition 2, impl 6）
        let rootLBN = Int(data.u32(fsdOff + 404))
        var count = 0
        func readExtent(_ lbn: Int, _ length: Int) -> Data {
            let off = (partitionStart + lbn) * sector
            guard off + length <= data.count else { return Data() }
            return data.subdata(in: off..<(off + length))
        }
        func parseFileEntry(_ lbn: Int, _ path: String, _ depth: Int) {
            guard depth < 24 else { return }
            let off = (partitionStart + lbn) * sector
            guard off + 176 <= data.count else { return }
            let entryTag = tag(off)
            guard entryTag == 261 || entryTag == 266 else { return } // File Entry / Extended
            let isExtended = entryTag == 266
            let icbFlags = data.u16(off + 34)
            let allocType = icbFlags & 0x7
            let infoLength = Int(data.u64(off + (isExtended ? 56 : 56)))
            let eaLength = Int(data.u32(off + (isExtended ? 168 : 168)))
            let allocLength = Int(data.u32(off + (isExtended ? 172 : 172)))
            let allocStart = off + (isExtended ? 216 : 176) + eaLength
            var content = Data()
            if allocType == 3 {
                // 内嵌数据
                content = data.subdata(in: allocStart..<min(allocStart + allocLength, data.count))
            } else if allocType == 0 {
                // short_ad 列表
                var p = allocStart
                while p + 8 <= allocStart + allocLength {
                    let len = Int(data.u32(p)) & 0x3FFF_FFFF
                    let pos = Int(data.u32(p + 4))
                    if len == 0 { break }
                    content.append(readExtent(pos, len))
                    p += 8
                }
            } else if allocType == 1 {
                var p = allocStart
                while p + 16 <= allocStart + allocLength {
                    let len = Int(data.u32(p)) & 0x3FFF_FFFF
                    let pos = Int(data.u32(p + 4))
                    if len == 0 { break }
                    content.append(readExtent(pos, len))
                    p += 16
                }
            }
            content = Data(content.prefix(infoLength))
            let fileType = data[off + 27]
            if fileType == 4 {
                // 目录：FID 列表
                var p = 0
                while p + 38 <= content.count {
                    guard Int(content.u16(p)) == 257 else { break }
                    let nameLen = Int(content[p + 19])
                    let implLen = Int(content.u16(p + 36))
                    let childLBN = Int(content.u32(p + 24))
                    let nameStart = p + 38 + implLen
                    guard nameStart + nameLen <= content.count else { break }
                    var name = ""
                    if nameLen > 1 {
                        let raw = content.subdata(in: (nameStart + 1)..<(nameStart + nameLen))
                        name = content[nameStart] == 16
                            ? (String(data: raw, encoding: .utf16BigEndian) ?? "")
                            : (String(data: raw, encoding: .utf8) ?? "")
                    }
                    let fidLen = (38 + implLen + nameLen + 3) & ~3
                    if !name.isEmpty, name != ".", name != ".." {
                        parseFileEntry(childLBN, path.isEmpty ? name : path + "/" + name, depth + 1)
                    }
                    p += fidLen
                }
            } else if !path.isEmpty {
                let outURL = dest.appendingPathComponent(path)
                try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                if (try? content.write(to: outURL)) != nil { count += 1 }
            }
        }
        parseFileEntry(rootLBN, "", 0)
        return (count, count > 0 ? "UDF 镜像已提取 \(count) 个文件" : "UDF 里没提取到文件")
    }
}

// MARK: - HFS+ 提取
extension ArchiveEngine {
    static func hfsExtract(_ data: Data, _ dest: URL) -> (Int, String) {
        // 卷头在 1024，签名 H+ (0x482B) 或 HX
        guard data.count > 1536 else { return (0, "hfs 镜像太小") }
        let sig = data.u16be(1024)
        guard sig == 0x482B || sig == 0x4858 else {
            // 旧 HFS
            return hfsInfo(data, dest)
        }
        let blockSize = Int(data.u32be(1024 + 40))
        guard blockSize > 0 else { return (0, "hfs+ 块大小无效") }
        // catalog 文件 fork 在卷头偏移 272（HFSPlusForkData: logicalSize 8, clump 4, totalBlocks 4, extents 8×(start4,count4)）
        func forkExtents(_ off: Int) -> [(Int, Int)] {
            var result: [(Int, Int)] = []
            for i in 0..<8 {
                let start = Int(data.u32be(off + 16 + i * 8))
                let blocks = Int(data.u32be(off + 20 + i * 8))
                if blocks > 0 { result.append((start, blocks)) }
            }
            return result
        }
        func readFork(_ off: Int, size: Int) -> Data {
            var out = Data()
            for (start, blocks) in forkExtents(off) {
                let byteOff = start * blockSize
                let byteLen = blocks * blockSize
                guard byteOff + byteLen <= data.count else { break }
                out.append(data.subdata(in: byteOff..<(byteOff + byteLen)))
            }
            return Data(out.prefix(size))
        }
        let catalogSize = Int(data.u64be(1024 + 272))
        let catalog = readFork(1024 + 272, size: catalogSize)
        guard catalog.count >= 512 else { return (0, "hfs+ catalog 读取失败") }
        // B-tree 头节点
        let nodeSize = Int(catalog.u16be(32))
        guard nodeSize >= 512 else { return (0, "hfs+ 节点大小无效") }
        struct Record { var parent: UInt32; var name: String; var isFolder: Bool; var cnid: UInt32; var dataForkOff: Int }
        var records: [Record] = []
        var nodeIndex = 0
        while (nodeIndex + 1) * nodeSize <= catalog.count {
            let node = catalog.subdata(in: (nodeIndex * nodeSize)..<((nodeIndex + 1) * nodeSize))
            let kind = Int8(bitPattern: node[8])
            let numRecords = Int(node.u16be(10))
            if kind == -1 { // leaf
                for r in 0..<numRecords {
                    let offPos = nodeSize - 2 * (r + 1)
                    let recOff = Int(node.u16be(offPos))
                    guard recOff + 6 <= nodeSize else { continue }
                    let keyLen = Int(node.u16be(recOff))
                    guard keyLen >= 6, recOff + 2 + keyLen <= nodeSize else { continue }
                    let parent = node.u32be(recOff + 2)
                    let nameLen = Int(node.u16be(recOff + 6))
                    var name = ""
                    if recOff + 8 + nameLen * 2 <= nodeSize {
                        name = String(data: node.subdata(in: (recOff + 8)..<(recOff + 8 + nameLen * 2)),
                                      encoding: .utf16BigEndian) ?? ""
                    }
                    let dataOff = recOff + 2 + keyLen
                    guard dataOff + 2 <= nodeSize else { continue }
                    let recordType = Int16(bitPattern: node.u16be(dataOff))
                    if recordType == 1 { // folder
                        let cnid = node.u32be(dataOff + 8)
                        records.append(Record(parent: parent, name: name, isFolder: true, cnid: cnid, dataForkOff: 0))
                    } else if recordType == 2 { // file
                        let cnid = node.u32be(dataOff + 8)
                        // data fork 在文件记录偏移 88
                        records.append(Record(parent: parent, name: name, isFolder: false, cnid: cnid,
                                              dataForkOff: nodeIndex * nodeSize + dataOff + 88))
                    }
                }
            }
            nodeIndex += 1
        }
        // 建路径
        var byCNID: [UInt32: Record] = [:]
        for r in records { byCNID[r.cnid] = r }
        func pathOf(_ record: Record) -> String {
            var parts = [record.name]
            var parent = record.parent
            var guardCount = 0
            while parent > 2, let p = byCNID[parent], guardCount < 32 {
                parts.insert(p.name, at: 0)
                parent = p.parent
                guardCount += 1
            }
            return parts.joined(separator: "/")
        }
        var count = 0
        for record in records where !record.isFolder {
            // dataForkOff 指向 catalog 内的 fork 描述
            let forkOff = record.dataForkOff
            guard forkOff + 80 <= catalog.count else { continue }
            let size = Int(catalog.u64be(forkOff))
            var content = Data()
            for i in 0..<8 {
                let start = Int(catalog.u32be(forkOff + 16 + i * 8))
                let blocks = Int(catalog.u32be(forkOff + 20 + i * 8))
                if blocks == 0 { continue }
                let byteOff = start * blockSize
                let byteLen = blocks * blockSize
                guard byteOff + byteLen <= data.count else { break }
                content.append(data.subdata(in: byteOff..<(byteOff + byteLen)))
            }
            content = Data(content.prefix(size))
            let outURL = dest.appendingPathComponent(pathOf(record))
            try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if (try? content.write(to: outURL)) != nil { count += 1 }
        }
        return (count, count > 0 ? "HFS+ 镜像已提取 \(count) 个文件" : "HFS+ 里没提取到文件")
    }
}

// MARK: - SquashFS 提取
extension ArchiveEngine {
    static func squashfsExtract(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 96, data.u32(0) == 0x73717368 else { return (0, "不是有效的 squashfs") }
        let blockSize = Int(data.u32(12))
        let compression = Int(data.u16(20))
        let inodeTableStart = Int(data.u64(64))
        let directoryTableStart = Int(data.u64(72))
        let fragmentTableStart = Int(data.u64(80))
        let rootInodeRef = data.u64(32)
        guard blockSize > 0 else { return (0, "squashfs 块大小无效") }

        func decompressMeta(_ block: Data, compressed: Bool) -> Data? {
            if !compressed { return block }
            switch compression {
            case 1: // gzip
                return try? gzipDecompress(block)
            case 2: // lzma
                return appleDecompressData(block, COMPRESSION_LZMA)
            case 3: // lzo 不支持
                return nil
            case 4: // xz
                return try? xzDecompress(block)
            case 5: // lz4
                return appleDecompressData(block, COMPRESSION_LZ4)
            case 6: // zstd
                return try? zstdDecompress(block)
            default:
                return nil
            }
        }
        // 元数据块读取器：从 start 起连续解出一段逻辑流
        func readMetadata(from start: Int, length: Int) -> Data {
            var out = Data()
            var pos = start
            while out.count < length, pos + 2 <= data.count {
                let header = Int(data.u16(pos))
                let compressed = header & 0x8000 == 0
                let size = header & 0x7FFF
                pos += 2
                guard pos + size <= data.count else { break }
                let block = data.subdata(in: pos..<(pos + size))
                guard let decoded = decompressMeta(block, compressed: compressed) else { break }
                out.append(decoded)
                pos += size
            }
            return out
        }
        // inode 表与目录表整段读出（上限 64MB）
        let inodeData = readMetadata(from: inodeTableStart, length: 64 << 20)
        let dirData = readMetadata(from: directoryTableStart, length: 64 << 20)
        guard !inodeData.isEmpty, !dirData.isEmpty else {
            return (0, "squashfs 元数据解压失败（压缩方式 \(compression)）")
        }
        // fragment 表
        var fragments: [(start: Int, size: Int)] = []
        if fragmentTableStart > 0, fragmentTableStart < data.count {
            // fragment 数量未知，按表读到 inode 表之前估算
            let fragMeta = readMetadata(from: fragmentTableStart, length: 16 << 20)
            var p = 0
            while p + 16 <= fragMeta.count {
                let start = Int(fragMeta.u64(p))
                let size = Int(fragMeta.u32(p + 8)) & 0x00FF_FFFF
                fragments.append((start, size))
                p += 16
                if fragments.count > 100000 { break }
            }
        }
        func readDataBlock(_ start: Int, _ sizeField: UInt32) -> Data {
            let compressed = sizeField & 0x0100_0000 == 0
            let size = Int(sizeField & 0x00FF_FFFF)
            guard start + size <= data.count, size > 0 else { return Data(repeating: 0, count: blockSize) }
            let block = data.subdata(in: start..<(start + size))
            if !compressed { return block }
            return decompressMeta(block, compressed: true) ?? Data()
        }
        var count = 0
        // inode 引用：高 48 位块偏移（相对 inode 表逻辑流的元数据块序号换算简化：直接用引用定位）
        // 实际引用 = (metadata block start << 16) | offset in block；我们已把整段解开，
        // 用块映射把引用换成逻辑偏移
        func inodeOffset(_ ref: UInt64) -> Int {
            let blockStart = Int(ref >> 16)
            let inBlock = Int(ref & 0xFFFF)
            // 数元数据块：从 inodeTableStart 走到 blockStart
            var pos = inodeTableStart
            var logical = 0
            while pos < blockStart, pos + 2 <= data.count {
                let header = Int(data.u16(pos))
                let size = header & 0x7FFF
                pos += 2 + size
                logical += 8192
            }
            return logical + inBlock
        }
        func dirOffset(_ ref: UInt64) -> Int {
            // 目录引用是相对目录表逻辑流的偏移（start_block 字段已是逻辑偏移）
            Int(ref)
        }
        func parseInode(_ ref: UInt64, _ path: String, _ depth: Int) {
            guard depth < 24 else { return }
            let off = inodeOffset(ref)
            guard off + 16 <= inodeData.count else { return }
            let type = Int(inodeData.u16(off))
            switch type {
            case 1, 8: // 基本/扩展目录
                let startBlock: Int
                let size: Int
                let offsetInDir: Int
                if type == 1 {
                    startBlock = Int(inodeData.u32(off + 16))
                    size = Int(inodeData.u16(off + 24))
                    offsetInDir = Int(inodeData.u16(off + 26))
                } else {
                    startBlock = Int(inodeData.u32(off + 16))
                    size = Int(inodeData.u32(off + 20))
                    offsetInDir = Int(inodeData.u16(off + 28))
                }
                var p = dirOffset(UInt64(startBlock)) + offsetInDir
                let end = p + size - 3
                while p + 12 <= dirData.count, p < end {
                    let entryCount = Int(dirData.u32(p)) + 1
                    let dirStart = Int(dirData.u32(p + 4))
                    p += 12
                    for _ in 0..<entryCount {
                        guard p + 8 <= dirData.count else { break }
                        let childOffset = Int(dirData.u16(p))
                        let nameSize = Int(dirData.u16(p + 6)) + 1
                        guard p + 8 + nameSize <= dirData.count else { break }
                        let name = String(data: dirData.subdata(in: (p + 8)..<(p + 8 + nameSize)), encoding: .utf8) ?? ""
                        p += 8 + nameSize
                        if name != ".", name != "..", !name.isEmpty {
                            let childRef = (UInt64(dirStart) << 16) | UInt64(childOffset)
                            parseInode(childRef, path.isEmpty ? name : path + "/" + name, depth + 1)
                        }
                    }
                }
            case 2, 9: // 基本/扩展文件
                var p = off + 16
                let startBlock = Int(inodeData.u32(p)); p += 4
                let fragment = Int(inodeData.u32(p)); p += 4
                let fragmentOffset = Int(inodeData.u32(p)); p += 4
                let fileSize: Int
                if type == 9 {
                    fileSize = Int(inodeData.u64(p)); p += 8
                    p += 8 // sparse
                    p += 4 // nlink
                    p += 16 // xattr
                } else {
                    fileSize = Int(inodeData.u32(p)); p += 4
                }
                let fullBlocks = fragment == 0xFFFF_FFFF ? (fileSize + blockSize - 1) / blockSize : fileSize / blockSize
                var content = Data()
                var blockPos = startBlock
                for i in 0..<fullBlocks {
                    guard p + 4 <= inodeData.count else { break }
                    let sizeField = inodeData.u32(p); p += 4
                    let blockData = readDataBlock(blockPos, sizeField)
                    content.append(blockData)
                    blockPos += Int(sizeField & 0x00FF_FFFF)
                    _ = i
                }
                if fragment != 0xFFFF_FFFF, fragment < fragments.count {
                    let frag = fragments[fragment]
                    let fragData = readDataBlock(frag.start, UInt32(frag.size))
                    let tail = fileSize - content.count
                    if tail > 0, fragmentOffset + tail <= fragData.count {
                        content.append(fragData.subdata(in: fragmentOffset..<(fragmentOffset + tail)))
                    }
                }
                content = Data(content.prefix(fileSize))
                if !path.isEmpty {
                    let outURL = dest.appendingPathComponent(path)
                    try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    if (try? content.write(to: outURL)) != nil { count += 1 }
                }
            case 3, 4, 5, 6, 7, 10, 11, 12, 13, 14:
                break // 链接/设备等跳过
            default:
                break
            }
        }
        parseInode(rootInodeRef, "", 0)
        return (count, count > 0 ? "SquashFS 已提取 \(count) 个文件" : "SquashFS 里没提取到文件")
    }
}

// MARK: - 解压小包装
extension ArchiveEngine {
    static func gzipDecompress(_ data: Data) throws -> Data {
        // 裸 deflate（squashfs gzip 块无 gzip 头）或带头
        if data.count > 18, data[0] == 0x1F, data[1] == 0x8B {
            return try GzipArchivePreview.decompress(data)
        }
        if let raw = inflateRaw(data, expected: 0) { return raw }
        throw err("gzip 解压失败")
    }
    static func xzDecompress(_ data: Data) throws -> Data {
        try appleDecompress(data, COMPRESSION_LZMA)
    }
    static func appleDecompressData(_ data: Data, _ algo: compression_algorithm) -> Data? {
        try? appleDecompress(data, algo)
    }
}

// MARK: - CHM 提取（ITSF + LZX）
extension ArchiveEngine {
    static func chmExtract(_ data: Data, _ dest: URL) -> (Int, String) {
        guard data.count > 0x60, String(data: data.prefix(4), encoding: .ascii) == "ITSF" else {
            return (0, "不是有效的 chm")
        }
        let dirOffset = Int(data.u64(0x38))
        let dirLength = Int(data.u64(0x40))
        let contentOffset = Int(data.u64(0x48))
        guard dirOffset + dirLength <= data.count else { return (0, "chm 目录损坏") }
        // ITSP 头 0x54 字节
        let itsp = dirOffset
        guard String(data: data.subdata(in: itsp..<(itsp + 4)), encoding: .ascii) == "ITSP" else {
            return (0, "chm 目录头无效")
        }
        let chunkSize = Int(data.u32(itsp + 0x10))
        let chunkCount = dirLength / max(chunkSize, 1)
        struct Entry { var name: String; var section: Int; var offset: Int; var length: Int }
        var entries: [Entry] = []
        func readENCINT(_ chunk: Data, _ pos: inout Int) -> Int {
            var value = 0
            while pos < chunk.count {
                let b = Int(chunk[pos]); pos += 1
                value = (value << 7) | (b & 0x7F)
                if b & 0x80 == 0 { break }
            }
            return value
        }
        for c in 0..<chunkCount {
            let start = dirOffset + c * chunkSize
            guard start + chunkSize <= data.count else { break }
            let chunk = data.subdata(in: start..<(start + chunkSize))
            guard String(data: chunk.prefix(4), encoding: .ascii) == "PMGL" else { continue }
            let freeSpace = Int(chunk.u32(4))
            var pos = 0x14
            let end = chunkSize - freeSpace
            while pos < end {
                let nameLen = readENCINT(chunk, &pos)
                guard nameLen > 0, pos + nameLen <= chunk.count else { break }
                let name = String(data: chunk.subdata(in: pos..<(pos + nameLen)), encoding: .utf8) ?? ""
                pos += nameLen
                let section = readENCINT(chunk, &pos)
                let offset = readENCINT(chunk, &pos)
                let length = readENCINT(chunk, &pos)
                entries.append(Entry(name: name, section: section, offset: offset, length: length))
            }
        }
        // 控制数据：窗口大小
        var windowBits = 16
        var resetInterval = 0
        if let control = entries.first(where: { $0.name == "::DataSpace/Storage/MSCompressed/ControlData" }) {
            let off = contentOffset + control.offset
            if off + 28 <= data.count {
                windowBits = Int(data.u32(off + 8))
                if windowBits > 21 { windowBits = 16 }
                resetInterval = Int(data.u32(off + 12))
            }
        }
        _ = resetInterval
        // 压缩段整体 LZX 解压（按 reset 表分帧，简化为整段连续解）
        var decompressed = Data()
        if let content = entries.first(where: { $0.name == "::DataSpace/Storage/MSCompressed/Content" }) {
            let off = contentOffset + content.offset
            guard off + content.length <= data.count else { return (0, "chm 内容段损坏") }
            let compressed = data.subdata(in: off..<(off + content.length))
            // 未压缩大小 = 所有 section 1 条目最大 offset+length
            let totalSize = entries.filter { $0.section == 1 }.map { $0.offset + $0.length }.max() ?? 0
            // LZX 帧 32768 输出一块，逐帧解并带历史
            var history: [UInt8] = []
            var pos = 0
            var remaining = totalSize
            // reset 表给出每帧压缩偏移
            var frameOffsets: [Int] = []
            if let reset = entries.first(where: { $0.name == "::DataSpace/Storage/MSCompressed/Transform/{7FC28940-9D31-11D0-9B27-00A0C91E9C7C}/InstanceData/ResetTable" }) {
                let roff = contentOffset + reset.offset
                if roff + 40 <= data.count {
                    let entryCount = Int(data.u32(roff + 8))
                    for i in 0..<entryCount {
                        let p = roff + 40 + i * 8
                        guard p + 8 <= data.count else { break }
                        frameOffsets.append(Int(data.u64(p)))
                    }
                }
            }
            if frameOffsets.isEmpty { frameOffsets = [0] }
            for (idx, frameStart) in frameOffsets.enumerated() {
                let frameEnd = idx + 1 < frameOffsets.count ? frameOffsets[idx + 1] : compressed.count
                guard frameStart < frameEnd, frameEnd <= compressed.count, remaining > 0 else { continue }
                let frame = compressed.subdata(in: frameStart..<frameEnd)
                let expected = min(32768, remaining)
                do {
                    let decoded = try LZXDecoder.decompress(frame, windowBits: windowBits,
                                                            outputSize: expected, history: history)
                    decompressed.append(Data(decoded))
                    history = Array(decompressed.suffix(1 << windowBits))
                    remaining -= expected
                } catch {
                    break
                }
                pos = frameEnd
            }
            _ = pos
        }
        var count = 0
        for entry in entries {
            if entry.name.hasPrefix("::") || entry.name.hasPrefix("/#") { continue }
            let content: Data?
            if entry.section == 0 {
                let off = contentOffset + entry.offset
                content = off + entry.length <= data.count
                    ? data.subdata(in: off..<(off + entry.length)) : nil
            } else {
                content = entry.offset + entry.length <= decompressed.count
                    ? decompressed.subdata(in: entry.offset..<(entry.offset + entry.length)) : nil
            }
            guard let content, entry.length > 0 else { continue }
            var name = entry.name
            if name.hasPrefix("/") { name.removeFirst() }
            if name.isEmpty { continue }
            let outURL = dest.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if (try? content.write(to: outURL)) != nil { count += 1 }
        }
        return (count, count > 0 ? "CHM 已提取 \(count) 个文件" : "CHM 提取失败（LZX 解压未成功）")
    }
}

// MARK: - MOBI / AZW 文本提取
enum MobiReader {
    static func extractText(_ data: Data) -> String? {
        guard data.count > 78 else { return nil }
        let recordCount = Int(data.u16be(76))
        guard recordCount > 0 else { return nil }
        var offsets: [Int] = []
        for i in 0..<recordCount {
            let p = 78 + i * 8
            guard p + 4 <= data.count else { break }
            offsets.append(Int(data.u32be(p)))
        }
        guard let first = offsets.first, first + 16 <= data.count else { return nil }
        let compression = data.u16be(first)
        let textLength = Int(data.u32be(first + 4))
        let recordSize = Int(data.u16be(first + 8))
        let textRecords = Int(data.u16be(first + 10))
        var text = Data()
        for i in 1...max(textRecords, 1) {
            guard i < offsets.count else { break }
            let start = offsets[i]
            let end = i + 1 < offsets.count ? offsets[i + 1] : data.count
            guard start < end, end <= data.count else { continue }
            var record = data.subdata(in: start..<end)
            // 去掉尾部多字节标志
            if record.count > recordSize {
                record = Data(record.prefix(recordSize))
            }
            if compression == 2 {
                text.append(palmdocDecompress(record))
            } else if compression == 1 {
                text.append(record)
            } else {
                return nil // HUFF/CDIC 不支持
            }
            if text.count >= textLength { break }
        }
        text = Data(text.prefix(textLength))
        return String(data: text, encoding: .utf8)
            ?? String(data: text, encoding: .windowsCP1252)
    }
    static func palmdocDecompress(_ data: Data) -> Data {
        var out = Data()
        var i = 0
        while i < data.count {
            let b = data[i]; i += 1
            switch b {
            case 0:
                out.append(0)
            case 1...8:
                for _ in 0..<Int(b) where i < data.count {
                    out.append(data[i]); i += 1
                }
            case 9...0x7F:
                out.append(b)
            case 0x80...0xBF:
                guard i < data.count else { break }
                let b2 = data[i]; i += 1
                let value = (Int(b) << 8) | Int(b2)
                let distance = (value >> 3) & 0x7FF
                let length = (value & 0x7) + 3
                guard distance > 0, distance <= out.count else { continue }
                var src = out.count - distance
                for _ in 0..<length {
                    out.append(out[src]); src += 1
                }
            default: // 0xC0...0xFF 空格 + 字符
                out.append(0x20)
                out.append(b ^ 0x80)
            }
        }
        return out
    }
}

// MARK: - 带密码 7z（AES-256）
enum SevenZipAES {
    struct Reader {
        let data: Data
        var pos = 0
        mutating func byte() -> UInt8 {
            defer { pos += 1 }
            return pos < data.count ? data[pos] : 0
        }
        mutating func uint64() -> UInt64 {
            var value: UInt64 = 0
            let first = byte()
            var mask: UInt8 = 0x80
            for i in 0..<8 {
                if first & mask == 0 {
                    value |= UInt64(first & (mask - 1)) << (8 * i)
                    return value
                }
                value |= UInt64(byte()) << (8 * i)
                mask >>= 1
            }
            return value
        }
        mutating func bytes(_ count: Int) -> Data {
            defer { pos += count }
            guard pos + count <= data.count else { return Data() }
            return data.subdata(in: pos..<(pos + count))
        }
        mutating func bitset(_ count: Int) -> [Bool] {
            var result: [Bool] = []
            var current: UInt8 = 0
            var mask: UInt8 = 0
            for _ in 0..<count {
                if mask == 0 { current = byte(); mask = 0x80 }
                result.append(current & mask != 0)
                mask >>= 1
            }
            return result
        }
    }
    struct Coder { var id: Data; var props: Data }
    struct Folder { var coders: [Coder]; var unpackSize: UInt64 }
    struct StreamsInfo {
        var packPos: UInt64 = 0
        var packSizes: [UInt64] = []
        var folders: [Folder] = []
    }
    struct FileInfo { var name: String; var hasStream: Bool; var isDir: Bool }

    static func extract(data: Data, password: String, dest: URL) throws -> (Int, String) {
        guard data.count > 32 else { throw ArchiveEngine.err("7z 太小") }
        var headerReader = Reader(data: data, pos: 32)
        let nextHeaderOffset = data.u64(12)
        let nextHeaderSize = Int(data.u64(20))
        let headerStart = 32 + Int(nextHeaderOffset)
        guard headerStart + nextHeaderSize <= data.count else { throw ArchiveEngine.err("7z 头损坏") }
        var headerData = data.subdata(in: headerStart..<(headerStart + nextHeaderSize))
        // 编码头：先解出真正的头
        for _ in 0..<3 {
            var r = Reader(data: headerData)
            let first = r.byte()
            if first == 0x17 { // encoded header
                let streams = try parseStreamsInfo(&r)
                headerData = try decodeStreams(data, streams, password: password)
                continue
            }
            break
        }
        var r = Reader(data: headerData)
        guard r.byte() == 0x01 else { throw ArchiveEngine.err("7z 头无效") }
        var streams: StreamsInfo?
        var files: [FileInfo] = []
        while r.pos < headerData.count {
            let type = r.byte()
            if type == 0x00 { break }
            if type == 0x04 {
                streams = try parseStreamsInfo(&r)
            } else if type == 0x05 {
                files = try parseFilesInfo(&r)
            } else {
                break
            }
        }
        guard let streams else { throw ArchiveEngine.err("7z 无数据流") }
        let decoded = try decodeStreams(data, streams, password: password)
        // 按文件切分（单 folder 常见情况；多 folder 已在 decodeStreams 拼接）
        var entries: [(String, Data?, Bool)] = []
        var offset = 0
        let folderSizes = streams.folders.map { Int($0.unpackSize) }
        _ = folderSizes
        // 文件大小：从 files 的 stream 大小推导不可靠时平均切分不行，
        // 这里用 folder 总大小与文件数：单文件直接给， 多文件需 substreams 大小（已存入 packSizes 不适用）
        // 实际大小在 parseFilesInfo 时通过全局 sizes 收集
        for file in files {
            if file.isDir || !file.hasStream {
                entries.append((file.name, nil, file.isDir))
                continue
            }
            let size = fileSizes[file.name] ?? 0
            let end = min(offset + size, decoded.count)
            entries.append((file.name, decoded.subdata(in: offset..<end), false))
            offset = end
        }
        if entries.allSatisfy({ $0.1 == nil || $0.1!.isEmpty }), files.count == 1 {
            entries = [(files[0].name, decoded, false)]
        }
        let result = ArchiveEngine.writeEntries(entries, dest, "7z 带密码解压完成")
        if result.0 == 0 { throw ArchiveEngine.err("7z 密码可能不正确或格式不受支持") }
        return result
    }
    static var fileSizes: [String: Int] = [:]

    static func parseStreamsInfo(_ r: inout Reader) throws -> StreamsInfo {
        var info = StreamsInfo()
        while true {
            let type = r.byte()
            if type == 0x00 { break }
            switch type {
            case 0x06: // pack info
                info.packPos = r.uint64()
                let numPack = Int(r.uint64())
                while true {
                    let t = r.byte()
                    if t == 0x00 { break }
                    if t == 0x09 {
                        for _ in 0..<numPack { info.packSizes.append(r.uint64()) }
                    } else if t == 0x0A {
                        let allDefined = r.byte()
                        if allDefined == 0 { _ = r.bitset(numPack) }
                        for _ in 0..<numPack { _ = r.bytes(4) }
                    } else { throw ArchiveEngine.err("7z pack info 未知字段") }
                }
            case 0x07: // unpack info
                while true {
                    let t = r.byte()
                    if t == 0x00 { break }
                    if t == 0x0B {
                        let numFolders = Int(r.uint64())
                        let external = r.byte()
                        guard external == 0 else { throw ArchiveEngine.err("7z 外部 folder 不支持") }
                        for _ in 0..<numFolders {
                            let numCoders = Int(r.uint64())
                            var coders: [Coder] = []
                            var totalIn = 0
                            for _ in 0..<numCoders {
                                let mainByte = r.byte()
                                let idSize = Int(mainByte & 0x0F)
                                let id = r.bytes(idSize)
                                var numIn = 1
                                if mainByte & 0x10 != 0 {
                                    numIn = Int(r.uint64())
                                    _ = r.uint64()
                                }
                                totalIn += numIn
                                var props = Data()
                                if mainByte & 0x20 != 0 {
                                    let propsSize = Int(r.uint64())
                                    props = r.bytes(propsSize)
                                }
                                coders.append(Coder(id: id, props: props))
                            }
                            // bind pairs
                            let bindPairs = totalIn - 1
                            for _ in 0..<max(bindPairs, 0) {
                                _ = r.uint64(); _ = r.uint64()
                            }
                            info.folders.append(Folder(coders: coders, unpackSize: 0))
                        }
                    } else if t == 0x0C {
                        for i in info.folders.indices {
                            // 每个 folder 每个 coder 输出大小，取最后一个
                            var last: UInt64 = 0
                            for _ in info.folders[i].coders { last = r.uint64() }
                            info.folders[i].unpackSize = last
                        }
                    } else if t == 0x0A {
                        let allDefined = r.byte()
                        if allDefined == 0 { _ = r.bitset(info.folders.count) }
                        for _ in info.folders { _ = r.bytes(4) }
                    } else { throw ArchiveEngine.err("7z unpack info 未知字段") }
                }
            case 0x08: // substreams info
                while true {
                    let t = r.byte()
                    if t == 0x00 { break }
                    if t == 0x0D {
                        for _ in info.folders { _ = r.uint64() }
                    } else if t == 0x09 {
                        // sizes: 需要 substream 数，简化读到下一个标记不可靠，抛错走 SWCompression
                        throw ArchiveEngine.err("7z substreams 复杂结构")
                    } else if t == 0x0A {
                        let allDefined = r.byte()
                        if allDefined == 0 { _ = r.bitset(info.folders.count) }
                        for _ in info.folders { _ = r.bytes(4) }
                    } else { throw ArchiveEngine.err("7z substreams 未知字段") }
                }
            default:
                throw ArchiveEngine.err("7z streams 未知字段 \(type)")
            }
        }
        return info
    }

    static func parseFilesInfo(_ r: inout Reader) throws -> [FileInfo] {
        let numFiles = Int(r.uint64())
        var names: [String] = []
        var emptyStreams: [Bool] = []
        var emptyFiles: [Bool] = []
        while true {
            let type = r.byte()
            if type == 0x00 { break }
            let size = Int(r.uint64())
            let start = r.pos
            switch type {
            case 0x11: // name
                let external = r.byte()
                guard external == 0 else { throw ArchiveEngine.err("7z 外部文件名不支持") }
                let raw = r.bytes(size - 1)
                var current = Data()
                var i = 0
                while i + 1 < raw.count {
                    if raw[i] == 0, raw[i + 1] == 0 {
                        names.append(String(data: current, encoding: .utf16LittleEndian) ?? "")
                        current = Data()
                    } else {
                        current.append(raw[i]); current.append(raw[i + 1])
                    }
                    i += 2
                }
            case 0x0F:
                emptyStreams = r.bitset(numFiles)
            case 0x10:
                emptyFiles = r.bitset(emptyStreams.filter { $0 }.count)
            default:
                r.pos = start + size
            }
            if r.pos < start + size { r.pos = start + size }
        }
        var files: [FileInfo] = []
        var emptyIndex = 0
        for i in 0..<numFiles {
            let name = i < names.count ? names[i] : "file\(i)"
            let hasStream = emptyStreams.isEmpty ? true : !emptyStreams[i]
            var isDir = name.hasSuffix("/")
            if !hasStream {
                let isEmptyFile = emptyIndex < emptyFiles.count ? emptyFiles[emptyIndex] : false
                emptyIndex += 1
                if !isEmptyFile { isDir = true }
            }
            files.append(FileInfo(name: name, hasStream: hasStream, isDir: isDir))
        }
        return files
    }

    static func decodeStreams(_ data: Data, _ info: StreamsInfo, password: String) throws -> Data {
        var result = Data()
        var packOffset = 32 + Int(info.packPos)
        for (index, folder) in info.folders.enumerated() {
            let packSize = index < info.packSizes.count ? Int(info.packSizes[index]) : 0
            guard packOffset + packSize <= data.count else { throw ArchiveEngine.err("7z 数据损坏") }
            var stream = data.subdata(in: packOffset..<(packOffset + packSize))
            packOffset += packSize
            // coder 链逆序解码
            for coder in folder.coders.reversed() {
                stream = try applyCoder(coder, stream, password: password,
                                        unpackSize: Int(folder.unpackSize))
            }
            result.append(Data(stream.prefix(Int(folder.unpackSize))))
        }
        return result
    }

    static func applyCoder(_ coder: Coder, _ input: Data, password: String, unpackSize: Int) throws -> Data {
        let id = [UInt8](coder.id)
        switch id {
        case [0x00]: // Copy
            return input
        case [0x06, 0xF1, 0x07, 0x01]: // AES-256
            return try aesDecrypt(input, props: coder.props, password: password)
        case [0x21]: // LZMA2
            return try lzma2Decompress(input)
        case [0x03, 0x01, 0x01]: // LZMA
            return try lzmaDecompress(input, props: coder.props, unpackSize: unpackSize)
        case [0x03, 0x03, 0x01, 0x03]: // BCJ x86（逆变换近似跳过，多数情况仍可读）
            return input
        case [0x03]: // Delta
            let delta = coder.props.first.map { Int($0) + 1 } ?? 1
            var out = [UInt8](input)
            for i in delta..<out.count {
                out[i] = out[i] &+ out[i - delta]
            }
            return Data(out)
        default:
            throw ArchiveEngine.err("7z 不支持的 coder \(id.map { String(format: "%02x", $0) }.joined())")
        }
    }

    static func aesDecrypt(_ input: Data, props: Data, password: String) throws -> Data {
        guard props.count >= 1 else { throw ArchiveEngine.err("7z AES 属性缺失") }
        let first = props[0]
        let cycles = Int(first & 0x3F)
        let saltSize = ((Int(first) >> 7) & 1) + ((Int(first) >> 6) & 1)
        // 实际 salt/iv 大小：props 剩余均分（常见 salt 8 iv 8）
        let rest = props.count - 1
        let saltLen = saltSize > 0 ? min(saltSize * 4, rest) : rest / 2
        let salt = props.subdata(in: 1..<(1 + saltLen))
        var iv = Data(repeating: 0, count: 16)
        let ivLen = min(rest - saltLen, 16)
        if ivLen > 0 {
            iv.replaceSubrange(0..<ivLen, with: props.subdata(in: (1 + saltLen)..<(1 + saltLen + ivLen)))
        }
        // 密钥派生
        let passwordData = password.data(using: .utf16LittleEndian) ?? Data()
        var hasher = SHA256()
        let rounds = 1 << cycles
        for round in 0..<rounds {
            hasher.update(data: salt)
            hasher.update(data: passwordData)
            var counter = UInt64(round).littleEndian
            withUnsafeBytes(of: &counter) { hasher.update(bufferPointer: $0) }
        }
        let key = Data(hasher.finalize())
        // AES-256-CBC 无填充
        let padded = input.count % 16 == 0 ? input : input + Data(repeating: 0, count: 16 - input.count % 16)
        var out = Data(count: padded.count)
        var outLength = 0
        let outCapacity = out.count
        let status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                padded.withUnsafeBytes { inPtr in
                    out.withUnsafeMutableBytes { outPtr in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(0), keyPtr.baseAddress, key.count,
                                ivPtr.baseAddress, inPtr.baseAddress, padded.count,
                                outPtr.baseAddress, outCapacity, &outLength)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw ArchiveEngine.err("7z AES 解密失败") }
        return Data(out.prefix(outLength))
    }

    static func lzmaDecompress(_ input: Data, props: Data, unpackSize: Int) throws -> Data {
        // 拼 LZMA-Alone 头交给 SWCompression
        var alone = Data()
        if props.count >= 5 {
            alone.append(props.prefix(5))
        } else {
            alone.append(Data([0x5D, 0x00, 0x00, 0x80, 0x00]))
        }
        var size = UInt64(unpackSize).littleEndian
        withUnsafeBytes(of: &size) { alone.append(contentsOf: $0) }
        alone.append(input)
        return try ArchiveEngine.lzmaAloneDecompress(alone)
    }

    static func lzma2Decompress(_ input: Data) throws -> Data {
        var out = Data()
        var pos = 0
        var propsByte: UInt8 = 0x5D
        while pos < input.count {
            let control = input[pos]; pos += 1
            if control == 0 { break }
            if control == 1 || control == 2 {
                guard pos + 2 <= input.count else { break }
                let size = Int(input.u16be(pos)) + 1
                pos += 2
                guard pos + size <= input.count else { break }
                out.append(input.subdata(in: pos..<(pos + size)))
                pos += size
                continue
            }
            guard control >= 0x80, pos + 4 <= input.count else {
                throw ArchiveEngine.err("LZMA2 块无效")
            }
            let unpackedSize = ((Int(control) & 0x1F) << 16) + Int(input.u16be(pos)) + 1
            let packedSize = Int(input.u16be(pos + 2)) + 1
            pos += 4
            let resetMode = (control >> 5) & 0x3
            if resetMode >= 1 {
                guard pos < input.count else { break }
                propsByte = input[pos]; pos += 1
            }
            guard pos + packedSize <= input.count else { break }
            let chunk = input.subdata(in: pos..<(pos + packedSize))
            pos += packedSize
            var props = Data([propsByte, 0x00, 0x00, 0x80, 0x00])
            // dict size 编码在 LZMA2 props 中（coder props），这里用 8MB 近似
            props = Data([propsByte, 0x00, 0x00, 0x80, 0x00])
            let decoded = try lzmaDecompress(chunk, props: props, unpackSize: unpackedSize)
            out.append(Data(decoded.prefix(unpackedSize)))
        }
        return out
    }
}

import SWCompression
extension ArchiveEngine {
    static func lzmaAloneDecompress(_ data: Data) throws -> Data {
        try LZMA.decompress(data: data)
    }
}

// MARK: - MP3 导出（LAME）
enum MP3Encoder {
    static func encode(_ url: URL, to out: URL) async -> (URL?, String) {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            let sampleRate = Int32(format.sampleRate)
            let channels = Int(format.channelCount)
            guard let lame = lame_init() else { return (nil, "MP3 编码器初始化失败") }
            defer { lame_close(lame) }
            lame_set_in_samplerate(lame, sampleRate)
            lame_set_num_channels(lame, Int32(channels))
            lame_set_brate(lame, 192)
            lame_set_quality(lame, 2)
            lame_set_mode(lame, channels == 1 ? MONO : JOINT_STEREO)
            guard lame_init_params(lame) >= 0 else { return (nil, "MP3 编码参数失败") }
            var mp3 = Data()
            let frameCapacity: AVAudioFrameCount = 8192
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity) else {
                return (nil, "音频缓冲失败")
            }
            while file.framePosition < file.length {
                try file.read(into: buffer, frameCount: frameCapacity)
                let frames = Int(buffer.frameLength)
                if frames == 0 { break }
                guard let channelData = buffer.floatChannelData else { break }
                var outBuffer = [UInt8](repeating: 0, count: frames * 2 + 7200)
                let written: Int32
                if channels >= 2 {
                    written = lame_encode_buffer_ieee_float(
                        lame, channelData[0], channelData[1], Int32(frames),
                        &outBuffer, Int32(outBuffer.count))
                } else {
                    written = lame_encode_buffer_ieee_float(
                        lame, channelData[0], channelData[0], Int32(frames),
                        &outBuffer, Int32(outBuffer.count))
                }
                if written > 0 { mp3.append(contentsOf: outBuffer.prefix(Int(written))) }
            }
            var flushBuffer = [UInt8](repeating: 0, count: 7200)
            let flushed = lame_encode_flush(lame, &flushBuffer, Int32(flushBuffer.count))
            if flushed > 0 { mp3.append(contentsOf: flushBuffer.prefix(Int(flushed))) }
            try mp3.write(to: out)
            return (out, "已导出 MP3：\(out.lastPathComponent)")
        } catch {
            return (nil, "MP3 导出失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - Lottie / TGS 播放
struct LottiePlayerView: View {
    let url: URL
    @State private var animation: LottieAnimation?
    @State private var failed = false
    var body: some View {
        VStack {
            if let animation {
                LottieView(animation: animation)
                    .playing(loopMode: .loop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if failed {
                ContentUnavailableView("动画解析失败", systemImage: "play.slash")
            } else {
                ProgressView()
            }
        }
        .task { load() }
    }
    func load() {
        guard let data = try? Data(contentsOf: url) else { failed = true; return }
        var jsonData = data
        if url.pathExtension.lowercased() == "tgs",
           let raw = try? GzipArchivePreview.decompress(data) {
            jsonData = raw
        }
        if let anim = try? LottieAnimation.from(data: jsonData) {
            animation = anim
        } else {
            failed = true
        }
    }
}

// MARK: - SVGA 播放（protobuf 解析 + 精灵动画）
struct SVGAPlayerView: View {
    let url: URL
    @State private var movie: SVGAMovie?
    @State private var failed = false
    var body: some View {
        VStack {
            if let movie {
                TimelineView(.animation) { timeline in
                    let elapsed = timeline.date.timeIntervalSinceReferenceDate
                    let frame = Int(elapsed * Double(movie.fps)) % max(movie.frames, 1)
                    ZStack {
                        ForEach(Array(movie.sprites.enumerated()), id: \.offset) { _, sprite in
                            if frame < sprite.frames.count {
                                let f = sprite.frames[frame]
                                if f.alpha > 0.01, let image = movie.images[sprite.imageKey] {
                                    Image(uiImage: image)
                                        .resizable()
                                        .frame(width: max(f.width, 1), height: max(f.height, 1))
                                        .opacity(f.alpha)
                                        .position(x: f.x + f.width / 2, y: f.y + f.height / 2)
                                }
                            }
                        }
                    }
                    .frame(width: movie.width, height: movie.height)
                    .clipped()
                }
            } else if failed {
                ContentUnavailableView("SVGA 解析失败", systemImage: "play.slash")
            } else {
                ProgressView()
            }
        }
        .task {
            if let data = try? Data(contentsOf: url), let parsed = SVGAMovie.parse(data) {
                movie = parsed
            } else {
                failed = true
            }
        }
    }
}

struct SVGAMovie {
    var width: CGFloat = 300
    var height: CGFloat = 300
    var fps = 20
    var frames = 1
    var images: [String: UIImage] = [:]
    var sprites: [Sprite] = []
    struct Sprite {
        var imageKey: String
        var frames: [Frame] = []
    }
    struct Frame {
        var alpha: Double = 1
        var x: CGFloat = 0
        var y: CGFloat = 0
        var width: CGFloat = 100
        var height: CGFloat = 100
    }
    static func parse(_ raw: Data) -> SVGAMovie? {
        var data = raw
        // svga 是 zlib 压缩的 protobuf
        if let inflated = ArchiveEngine.zlibDecompress(raw) {
            data = inflated
        }
        var movie = SVGAMovie()
        var reader = ProtoReader(data: data)
        while let (field, wire) = reader.nextField() {
            switch (field, wire) {
            case (2, 2): // params
                var sub = ProtoReader(data: reader.readLengthDelimited())
                while let (f, w) = sub.nextField() {
                    switch (f, w) {
                    case (1, 5): movie.width = CGFloat(sub.readFloat())
                    case (2, 5): movie.height = CGFloat(sub.readFloat())
                    case (3, 0): movie.fps = max(1, Int(sub.readVarint()))
                    case (4, 0): movie.frames = max(1, Int(sub.readVarint()))
                    default: sub.skip(w)
                    }
                }
            case (3, 2): // images map entry
                var sub = ProtoReader(data: reader.readLengthDelimited())
                var key = ""
                var imageData = Data()
                while let (f, w) = sub.nextField() {
                    if f == 1, w == 2 {
                        key = String(data: sub.readLengthDelimited(), encoding: .utf8) ?? ""
                    } else if f == 2, w == 2 {
                        imageData = sub.readLengthDelimited()
                    } else { sub.skip(w) }
                }
                if let image = UIImage(data: imageData) {
                    movie.images[key] = image
                }
            case (4, 2): // sprite
                var sub = ProtoReader(data: reader.readLengthDelimited())
                var sprite = Sprite(imageKey: "")
                while let (f, w) = sub.nextField() {
                    if f == 1, w == 2 {
                        sprite.imageKey = String(data: sub.readLengthDelimited(), encoding: .utf8) ?? ""
                    } else if f == 2, w == 2 {
                        sprite.frames.append(parseFrame(sub.readLengthDelimited()))
                    } else { sub.skip(w) }
                }
                movie.sprites.append(sprite)
            default:
                reader.skip(wire)
            }
        }
        return movie.sprites.isEmpty && movie.images.isEmpty ? nil : movie
    }
    static func parseFrame(_ data: Data) -> Frame {
        var frame = Frame()
        var reader = ProtoReader(data: data)
        while let (field, wire) = reader.nextField() {
            switch (field, wire) {
            case (1, 5): frame.alpha = Double(reader.readFloat())
            case (2, 2): // layout
                var sub = ProtoReader(data: reader.readLengthDelimited())
                while let (f, w) = sub.nextField() {
                    switch (f, w) {
                    case (1, 5): frame.x = CGFloat(sub.readFloat())
                    case (2, 5): frame.y = CGFloat(sub.readFloat())
                    case (3, 5): frame.width = CGFloat(sub.readFloat())
                    case (4, 5): frame.height = CGFloat(sub.readFloat())
                    default: sub.skip(w)
                    }
                }
            default:
                reader.skip(wire)
            }
        }
        return frame
    }
}

struct ProtoReader {
    let data: Data
    var pos = 0
    mutating func readVarint() -> UInt64 {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while pos < data.count {
            let b = data[pos]; pos += 1
            value |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { break }
            shift += 7
        }
        return value
    }
    mutating func nextField() -> (Int, Int)? {
        guard pos < data.count else { return nil }
        let key = readVarint()
        return (Int(key >> 3), Int(key & 0x7))
    }
    mutating func readLengthDelimited() -> Data {
        let length = Int(readVarint())
        guard pos + length <= data.count else { pos = data.count; return Data() }
        defer { pos += length }
        return data.subdata(in: pos..<(pos + length))
    }
    mutating func readFloat() -> Float {
        guard pos + 4 <= data.count else { pos = data.count; return 0 }
        defer { pos += 4 }
        return Float(bitPattern: data.u32(pos))
    }
    mutating func skip(_ wire: Int) {
        switch wire {
        case 0: _ = readVarint()
        case 1: pos += 8
        case 2: _ = readLengthDelimited()
        case 5: pos += 4
        default: pos = data.count
        }
    }
}

// MARK: - MOBI / DJVU / CDR / CHM 预览
struct EbookPreview: View {
    let url: URL
    @State private var html = ""
    @State private var image: UIImage?
    @State private var info = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().glassCard()
                }
                if !info.isEmpty {
                    Text(info).font(.caption).foregroundStyle(.secondary)
                }
                if !html.isEmpty {
                    Text(attributedText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .glassCard()
            .padding()
        }
        .task { load() }
    }
    var attributedText: AttributedString {
        let stripped = html
            .replacingOccurrences(of: "<br[^>]*>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "</p>", with: "\n\n")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return AttributedString(stripped)
    }
    func load() {
        let ext = url.pathExtension.lowercased()
        guard let data = try? Data(contentsOf: url) else { info = "读取失败"; return }
        switch ext {
        case "mobi", "azw", "azw3":
            if let text = MobiReader.extractText(data) {
                html = text
                info = "MOBI 正文已提取（\(text.count) 字）"
            } else {
                info = "MOBI 解析失败（可能是 HUFF 压缩或加密）"
            }
        case "djvu":
            let parsed = DjvuReader.parse(data)
            info = parsed.info
            html = parsed.text
            image = parsed.thumbnail
        case "cdr":
            let parsed = CdrReader.parse(data)
            info = parsed.info
            image = parsed.thumbnail
        case "chm":
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("chm-preview-\(UUID().uuidString)")
            let result = ArchiveEngine.chmExtract(data, tmp)
            info = result.1
            // 找第一个 html 显示
            if let enumerator = FileManager.default.enumerator(at: tmp, includingPropertiesForKeys: nil) {
                for case let file as URL in enumerator {
                    if ["html", "htm"].contains(file.pathExtension.lowercased()),
                       let text = try? String(contentsOf: file, encoding: .utf8) {
                        html = text
                        break
                    }
                }
            }
        default:
            info = "暂不支持预览"
        }
    }
}

enum DjvuReader {
    static func parse(_ data: Data) -> (info: String, text: String, thumbnail: UIImage?) {
        guard data.count > 16, String(data: data.prefix(4), encoding: .ascii) == "AT&T" else {
            return ("不是有效的 djvu", "", nil)
        }
        var chunks: [String] = []
        var text = ""
        var thumbnail: UIImage?
        var width = 0, height = 0, pages = 0
        func walk(_ start: Int, _ end: Int, _ depth: Int) {
            var pos = start
            while pos + 8 <= end, pos + 8 <= data.count {
                let type = String(data: data.subdata(in: pos..<(pos + 4)), encoding: .ascii) ?? "????"
                let size = Int(data.u32be(pos + 4))
                let bodyStart = pos + 8
                let bodyEnd = min(bodyStart + size, data.count)
                chunks.append(type)
                switch type {
                case "FORM":
                    if bodyStart + 4 <= bodyEnd {
                        let formType = String(data: data.subdata(in: bodyStart..<(bodyStart + 4)), encoding: .ascii) ?? ""
                        if formType == "DJVU" { pages += 1 }
                        walk(bodyStart + 4, bodyEnd, depth + 1)
                    }
                case "INFO":
                    if bodyStart + 4 <= bodyEnd {
                        width = Int(data.u16be(bodyStart))
                        height = Int(data.u16be(bodyStart + 2))
                    }
                case "TXTz", "TXTa":
                    let body = data.subdata(in: bodyStart..<bodyEnd)
                    if let decoded = ArchiveEngine.zlibDecompress(body),
                       let t = String(data: decoded, encoding: .utf8) {
                        text += t + "\n"
                    } else if let t = String(data: body, encoding: .utf8) {
                        text += t + "\n"
                    }
                case "TH44":
                    if thumbnail == nil {
                        thumbnail = UIImage(data: data.subdata(in: bodyStart..<bodyEnd))
                    }
                default:
                    break
                }
                pos = bodyEnd + (size % 2)
            }
        }
        walk(4, data.count, 0)
        let info = "DjVu：\(pages) 页，页面 \(width)×\(height)，块：\(chunks.prefix(20).joined(separator: " "))"
            + (text.isEmpty ? "（无文本层，页面图像为 JB2 编码暂不渲染）" : "")
        return (info, text, thumbnail)
    }
}

enum CdrReader {
    static func parse(_ data: Data) -> (info: String, thumbnail: UIImage?) {
        guard data.count > 12, String(data: data.prefix(4), encoding: .ascii) == "RIFF" else {
            return ("不是有效的 cdr（RIFF）", nil)
        }
        var thumbnail: UIImage?
        var chunks: [String] = []
        func walk(_ start: Int, _ end: Int) {
            var pos = start
            while pos + 8 <= end, pos + 8 <= data.count {
                let type = String(data: data.subdata(in: pos..<(pos + 4)), encoding: .ascii) ?? "????"
                let size = Int(data.u32(pos + 4))
                let bodyStart = pos + 8
                let bodyEnd = min(bodyStart + size, data.count)
                chunks.append(type)
                if type == "DISP" || type == "BMP " || type == "thmb" {
                    // DISP 内嵌 BMP
                    let body = data.subdata(in: bodyStart..<bodyEnd)
                    if let range = body.range(of: Data([0x42, 0x4D])) {
                        thumbnail = UIImage(data: body.subdata(in: range.lowerBound..<body.count))
                    } else {
                        thumbnail = UIImage(data: body)
                    }
                }
                if type == "LIST" || type == "CDR " || type.hasPrefix("cdr") {
                    walk(bodyStart + 4, bodyEnd)
                }
                pos = bodyEnd + (size % 2)
            }
        }
        walk(12, data.count)
        let info = "CDR（CorelDRAW）：块 \(chunks.prefix(20).joined(separator: " "))"
            + (thumbnail == nil ? "，无内嵌预览图（矢量内容暂不渲染）" : "，已提取内嵌预览图")
        return (info, thumbnail)
    }
}
