import SwiftUI
import WebKit
import UIKit
import PDFKit
import AVFoundation
import AVKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import Compression

// MARK: - 内嵌素材 / 多帧提取
enum AssetExtractor {
    static let zipBased: Set<String> = ["epub","docx","xlsx","pptx","odt","ods","odp","sketch","xd","kra","ora","cbz","pages","numbers","key","vsdx","fb2"]
    static let frameBased: Set<String> = ["tiff","tif","gif","apng","webp","avif","avifs","heic","heics","ico"]
    static func canExtract(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return zipBased.contains(ext) || frameBased.contains(ext) || ext == "pdf" || ext == "icns" || ext == "mhtml" || ext == "mht"
    }
    static func extractAssets(_ url: URL, to dest: URL) -> (Int, String) {
        let ext = url.pathExtension.lowercased()
        let fm = FileManager.default
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        if frameBased.contains(ext) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (0, "图片读取失败") }
            let count = CGImageSourceGetCount(src)
            var done = 0
            for i in 0..<count {
                guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
                let out = dest.appendingPathComponent(String(format: "frame-%03d.png", i + 1))
                if writeImage(img, to: out, type: UTType.png) { done += 1 }
            }
            return (done, done > 0 ? "已按帧提取 \(done) 张图片" : "没提取到帧")
        }
        if ext == "icns" {
            guard let data = try? Data(contentsOf: url), data.count > 8 else { return (0, "icns 读取失败") }
            var pos = 8; var done = 0
            while pos + 8 <= data.count {
                let type = String(data: data.subdata(in: pos..<(pos + 4)), encoding: .ascii) ?? "icon"
                let len = Int(data.u32be(pos + 4))
                guard len > 8, pos + len <= data.count else { break }
                let payload = data.subdata(in: (pos + 8)..<(pos + len))
                let isPNG = payload.prefix(4) == Data([0x89,0x50,0x4E,0x47])
                let out = dest.appendingPathComponent("\(type).\(isPNG ? "png" : "bin")")
                if (try? payload.write(to: out)) != nil { done += 1 }
                pos += len
            }
            return (done, "icns 已提取 \(done) 个图标尺寸")
        }
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else { return (0, "PDF 打开失败") }
            var done = 0
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let scale: CGFloat = 2
                let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                let renderer = UIGraphicsImageRenderer(size: size)
                let image = renderer.image { ctx in
                    UIColor.white.setFill()
                    ctx.fill(CGRect(origin: .zero, size: size))
                    ctx.cgContext.translateBy(x: 0, y: size.height)
                    ctx.cgContext.scaleBy(x: scale, y: -scale)
                    page.draw(with: .mediaBox, to: ctx.cgContext)
                }
                let out = dest.appendingPathComponent(String(format: "page-%03d.png", i + 1))
                if let png = image.pngData(), (try? png.write(to: out)) != nil { done += 1 }
            }
            if let text = doc.string, !text.isEmpty {
                try? text.write(to: dest.appendingPathComponent("全文.txt"), atomically: true, encoding: .utf8)
                done += 1
            }
            return (done, "PDF 已提取 \(doc.pageCount) 页图片与全文")
        }
        if ext == "mhtml" || ext == "mht" {
            guard let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                return (0, "mhtml 读取失败")
            }
            var done = 0
            // base64 资源块
            let pattern = #"Content-Type:\s*image/(\w+)[\s\S]*?Content-Transfer-Encoding:\s*base64\s*\r?\n\r?\n([A-Za-z0-9+/=\r\n]+)"#
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let ns = text as NSString
                for (idx, match) in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).enumerated() {
                    let type = ns.substring(with: match.range(at: 1))
                    let b64 = ns.substring(with: match.range(at: 2)).replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
                    if let imgData = Data(base64Encoded: b64) {
                        let out = dest.appendingPathComponent("image-\(idx + 1).\(type)")
                        if (try? imgData.write(to: out)) != nil { done += 1 }
                    }
                }
            }
            try? text.write(to: dest.appendingPathComponent("source.mhtml"), atomically: true, encoding: .utf8)
            return (done + 1, "mhtml 已提取 \(done) 张内嵌图片")
        }
        // zip 类容器：只留素材
        let tmp = dest.appendingPathComponent(".tmp-unzip")
        let r = ArchiveEngine.extract(file: url, password: nil, to: tmp)
        guard r.0 > 0 else { return (0, "容器打开失败：\(r.1)") }
        let mediaExts: Set<String> = ["png","jpg","jpeg","gif","webp","bmp","tiff","svg","mp3","m4a","wav","mp4","mov","ttf","otf","woff","woff2","css","js","html","xhtml","xml","json","txt","md"]
        var done = 0
        if let e = fm.enumerator(at: tmp, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in e {
                guard mediaExts.contains(file.pathExtension.lowercased()) else { continue }
                let rel = String(file.path.dropFirst(tmp.path.count + 1))
                let out = dest.appendingPathComponent(rel)
                try? fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? fm.copyItem(at: file, to: out)) != nil { done += 1 }
            }
        }
        try? fm.removeItem(at: tmp)
        return (done, done > 0 ? "已提取 \(done) 个内嵌素材" : "没找到内嵌素材")
    }
    static func writeImage(_ img: CGImage, to url: URL, type: UTType) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest)
    }
}

// MARK: - 转换
enum FileConverter {
    static func formats(for url: URL) -> [String] {
        let ext = url.pathExtension.lowercased()
        let image: Set<String> = ["png","jpg","jpeg","gif","webp","bmp","tiff","tif","heic","avif","ico","psd"]
        let video: Set<String> = ["mp4","mov","m4v","3gp","mkv","avi","webm"]
        let audio: Set<String> = ["mp3","m4a","wav","caf","flac","aac","aiff","ogg"]
        let doc: Set<String> = ["txt","md","html","htm","rtf","docx","xlsx","pptx","pages","numbers","key","ipynb"]
        if image.contains(ext) { return ["png","jpg","tiff","bmp","gif","webp","pdf"] }
        if video.contains(ext) { return ["mp4","mov","m4v","提取音频 m4a","转 GIF 动图","转实况照片"] }
        if audio.contains(ext) { return ["mp3","m4a","wav","caf"] }
        if doc.contains(ext) { return ["pdf","html","txt"] }
        if ["der","cer","crt","pem","p12","pfx"].contains(ext) { return ["pem","der","base64 txt"] }
        if ["json","plist","xml","yaml","yml"].contains(ext) { return ["json","plist","xml","yaml"] }
        if ["txt","srt","csv","log"].contains(ext) { return ["转 UTF-8","转 GBK"] }
        return []
    }

    static func convert(_ url: URL, to format: String, in dir: URL) async -> (URL?, String) {
        let ext = url.pathExtension.lowercased()
        let base = ArchiveEngine.stripExt(url.lastPathComponent)
        func outURL(_ suffix: String) -> URL {
            FileStore.uniqueURL(in: dir, name: base + "." + suffix)
        }
        // 图片
        if ["png","jpg","tiff","bmp","gif","webp"].contains(format) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                return (nil, "图片读取失败")
            }
            let typeMap: [String: UTType] = ["png": .png, "jpg": .jpeg, "tiff": .tiff, "bmp": .bmp, "gif": .gif, "webp": .webP]
            guard let type = typeMap[format] else { return (nil, "不支持的格式") }
            let out = outURL(format)
            // gif 多帧
            if format == "gif", CGImageSourceGetCount(src) > 1 {
                guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString,
                                                                  CGImageSourceGetCount(src), nil) else {
                    return (nil, "GIF 创建失败")
                }
                for i in 0..<CGImageSourceGetCount(src) {
                    if let frame = CGImageSourceCreateImageAtIndex(src, i, nil) {
                        CGImageDestinationAddImage(dest, frame, nil)
                    }
                }
                return CGImageDestinationFinalize(dest) ? (out, "已转换为 \(out.lastPathComponent)") : (nil, "转换失败")
            }
            return AssetExtractor.writeImage(img, to: out, type: type)
                ? (out, "已转换为 \(out.lastPathComponent)") : (nil, "转换失败（系统可能不支持写 \(format)）")
        }
        if format == "pdf" {
            return await docToPDF(url, out: outURL("pdf"))
        }
        // 视频
        if ["mp4","mov","m4v"].contains(format) || format == "提取音频 m4a" {
            let asset = AVURLAsset(url: url)
            let preset = format == "提取音频 m4a" ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
                return (nil, "视频读取失败")
            }
            let out = outURL(format == "提取音频 m4a" ? "m4a" : format)
            session.outputURL = out
            session.outputFileType = format == "mov" ? .mov : (format == "提取音频 m4a" ? .m4a : .mp4)
            session.shouldOptimizeForNetworkUse = true
            await session.export()
            return session.status == .completed
                ? (out, "已转换为 \(out.lastPathComponent)")
                : (nil, "转换失败：\(session.error?.localizedDescription ?? "未知错误")")
        }
        if format == "转 GIF 动图" {
            return await videoToGIF(url, out: outURL("gif"))
        }
        if format == "转实况照片" {
            return await videoToLivePhoto(url, in: dir, base: base)
        }
        // 音频
        if format == "mp3" {
            return await MP3Encoder.encode(url, to: outURL("mp3"))
        }
        if ["m4a","wav","caf"].contains(format), ["mp3","m4a","wav","caf","flac","aac","aiff","ogg"].contains(ext) {
            return await audioConvert(url, format: format, out: outURL(format))
        }
        // 文档
        if format == "html" {
            return docToHTML(url, out: outURL("html"))
        }
        if format == "txt" {
            guard let text = readText(url) else { return (nil, "文本读取失败") }
            let out = outURL("txt")
            try? text.write(to: out, atomically: true, encoding: .utf8)
            return (out, "已转换为 \(out.lastPathComponent)")
        }
        // 证书
        if ["pem","der","base64 txt"].contains(format) {
            return certConvert(url, format: format, out: outURL(format == "base64 txt" ? "txt" : format))
        }
        // 数据格式
        if ["json","plist","xml","yaml"].contains(format), ["json","plist","xml","yaml","yml"].contains(ext) {
            return dataConvert(url, format: format, out: outURL(format))
        }
        // 编码
        if format == "转 UTF-8" || format == "转 GBK" {
            guard let data = try? Data(contentsOf: url) else { return (nil, "读取失败") }
            let gbk = String.Encoding(rawValue: 0x80000631)
            if format == "转 UTF-8" {
                guard let text = String(data: data, encoding: gbk) ?? String(data: data, encoding: .utf8) else {
                    return (nil, "解码失败")
                }
                let out = FileStore.uniqueURL(in: dir, name: base + "-utf8." + ext)
                try? text.write(to: out, atomically: true, encoding: .utf8)
                return (out, "已转 UTF-8：\(out.lastPathComponent)")
            } else {
                guard let text = String(data: data, encoding: .utf8),
                      let gbkData = text.data(using: gbk) else { return (nil, "转 GBK 失败") }
                let out = FileStore.uniqueURL(in: dir, name: base + "-gbk." + ext)
                try? gbkData.write(to: out)
                return (out, "已转 GBK：\(out.lastPathComponent)")
            }
        }
        return (nil, "该转换暂不支持")
    }

    static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: String.Encoding(rawValue: 0x80000631))
            ?? String(data: data, encoding: .utf16)
    }

    static func docToPDF(_ url: URL, out: URL) async -> (URL?, String) {
        let ext = url.pathExtension.lowercased()
        // 图片转 PDF
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
           ["png","jpg","jpeg","gif","webp","bmp","tiff","heic"].contains(ext) {
            let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
            let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
            let data = renderer.pdfData { ctx in
                ctx.beginPage()
                let image = UIImage(cgImage: img)
                let scale = min(pageRect.width / image.size.width, pageRect.height / image.size.height)
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: (pageRect.width - size.width) / 2,
                                      y: (pageRect.height - size.height) / 2,
                                      width: size.width, height: size.height))
            }
            try? data.write(to: out)
            return (out, "已转换为 \(out.lastPathComponent)")
        }
        // 文本/HTML 转 PDF
        let html: String
        if ext == "html" || ext == "htm" {
            html = readText(url) ?? ""
        } else if ext == "md" || ext == "ipynb" {
            html = markdownToHTML(readText(url) ?? "", isNotebook: ext == "ipynb")
        } else {
            let text = readText(url) ?? ""
            html = "<html><body><pre style='white-space:pre-wrap;font-family:-apple-system'>\(escapeHTML(text))</pre></body></html>"
        }
        let formatter = UIMarkupTextPrintFormatter(markupText: html)
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        renderer.setValue(pageRect, forKey: "paperRect")
        renderer.setValue(pageRect.insetBy(dx: 36, dy: 36), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, pageRect, nil)
        for i in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        try? (data as Data).write(to: out)
        return (out, "已转换为 \(out.lastPathComponent)")
    }

    static func docToHTML(_ url: URL, out: URL) -> (URL?, String) {
        let ext = url.pathExtension.lowercased()
        let html: String
        if ext == "md" || ext == "ipynb" {
            html = markdownToHTML(readText(url) ?? "", isNotebook: ext == "ipynb")
        } else {
            html = "<html><body><pre style='white-space:pre-wrap'>\(escapeHTML(readText(url) ?? ""))</pre></body></html>"
        }
        try? html.write(to: out, atomically: true, encoding: .utf8)
        return (out, "已转换为 \(out.lastPathComponent)")
    }

    static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func markdownToHTML(_ md: String, isNotebook: Bool) -> String {
        var source = md
        if isNotebook, let data = md.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cells = obj["cells"] as? [[String: Any]] {
            var parts: [String] = []
            for cell in cells {
                let type = cell["cell_type"] as? String ?? ""
                let lines = (cell["source"] as? [String])?.joined() ?? (cell["source"] as? String ?? "")
                if type == "code" {
                    parts.append("```\n\(lines)\n```")
                } else {
                    parts.append(lines)
                }
            }
            source = parts.joined(separator: "\n\n")
        }
        var html = "<html><head><meta charset='utf-8'><style>body{font-family:-apple-system;padding:20px;line-height:1.6}pre{background:#f2f2f7;padding:12px;border-radius:10px;overflow:auto}code{background:#f2f2f7;padding:2px 5px;border-radius:5px}</style></head><body>"
        var inCode = false
        for line in source.components(separatedBy: "\n") {
            if line.hasPrefix("```") {
                html += inCode ? "</pre>" : "<pre>"
                inCode.toggle()
                continue
            }
            if inCode { html += escapeHTML(line) + "\n"; continue }
            if line.hasPrefix("### ") { html += "<h3>\(escapeHTML(String(line.dropFirst(4))))</h3>" }
            else if line.hasPrefix("## ") { html += "<h2>\(escapeHTML(String(line.dropFirst(3))))</h2>" }
            else if line.hasPrefix("# ") { html += "<h1>\(escapeHTML(String(line.dropFirst(2))))</h1>" }
            else if line.hasPrefix("- ") || line.hasPrefix("* ") { html += "<li>\(escapeHTML(String(line.dropFirst(2))))</li>" }
            else if line.trimmingCharacters(in: .whitespaces).isEmpty { html += "<br>" }
            else { html += "<p>\(escapeHTML(line))</p>" }
        }
        if inCode { html += "</pre>" }
        html += "</body></html>"
        return html
    }

    static func videoToGIF(_ url: URL, out: URL) async -> (URL?, String) {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return (nil, "视频读取失败") }
        let seconds = min(CMTimeGetSeconds(duration), 10)
        let quality = UserDefaults.standard.string(forKey: "gifQuality") ?? "质量高"
        let fps = quality == "质量高" ? 12.0 : (quality == "质量中" ? 8.0 : 5.0)
        let frameCount = max(1, Int(seconds * fps))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = quality == "质量高" ? CGSize(width: 640, height: 640) : CGSize(width: 360, height: 360)
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, frameCount, nil) else {
            return (nil, "GIF 创建失败")
        }
        let gifProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(dest, gifProps)
        var added = 0
        for i in 0..<frameCount {
            let time = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            if var img = try? await generator.image(at: time).image {
                let colorMode = UserDefaults.standard.string(forKey: "gifColor") ?? "全彩"
                if colorMode == "灰度" || colorMode == "黑白" {
                    let ci = CIImage(cgImage: img)
                    let filter = CIFilter(name: "CIPhotoEffectMono")!
                    filter.setValue(ci, forKey: kCIInputImageKey)
                    if let out = filter.outputImage,
                       let gray = CIContext().createCGImage(out, from: out.extent) {
                        img = gray
                    }
                }
                let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / fps]] as CFDictionary
                CGImageDestinationAddImage(dest, img, frameProps)
                added += 1
            }
        }
        return added > 0 && CGImageDestinationFinalize(dest)
            ? (out, "已转 GIF 动图（前 \(Int(seconds)) 秒）：\(out.lastPathComponent)")
            : (nil, "转 GIF 失败")
    }

    static func videoToLivePhoto(_ url: URL, in dir: URL, base: String) async -> (URL?, String) {
        // 导出配对的 jpg + mov（同名），可导入相册组成实况照片
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        guard let img = try? await generator.image(at: .zero).image else { return (nil, "视频读取失败") }
        let jpg = FileStore.uniqueURL(in: dir, name: base + "-live.jpg")
        guard AssetExtractor.writeImage(img, to: jpg, type: .jpeg) else { return (nil, "封面导出失败") }
        let mov = FileStore.uniqueURL(in: dir, name: base + "-live.mov")
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            return (nil, "视频导出失败")
        }
        session.outputURL = mov
        session.outputFileType = .mov
        await session.export()
        return session.status == .completed
            ? (mov, "已导出实况照片配对文件：\(jpg.lastPathComponent) + \(mov.lastPathComponent)")
            : (nil, "视频导出失败")
    }

    static func audioConvert(_ url: URL, format: String, out: URL) async -> (URL?, String) {
        if format == "m4a" {
            let asset = AVURLAsset(url: url)
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                return (nil, "音频读取失败")
            }
            session.outputURL = out
            session.outputFileType = .m4a
            await session.export()
            return session.status == .completed ? (out, "已转换为 \(out.lastPathComponent)")
                : (nil, "转换失败：\(session.error?.localizedDescription ?? "")")
        }
        // wav / caf 用 AVAudioFile 重写
        do {
            let file = try AVAudioFile(forReading: url)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: file.fileFormat.sampleRate,
                AVNumberOfChannelsKey: file.fileFormat.channelCount,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
            let outFile = try AVAudioFile(forWriting: out, settings: settings,
                                          commonFormat: .pcmFormatInt16, interleaved: true)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                          frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            try outFile.write(from: buffer)
            return (out, "已转换为 \(out.lastPathComponent)")
        } catch {
            return (nil, "音频转换失败：\(error.localizedDescription)")
        }
    }

    static func certConvert(_ url: URL, format: String, out: URL) -> (URL?, String) {
        guard let data = try? Data(contentsOf: url) else { return (nil, "读取失败") }
        var der = data
        if let text = String(data: data, encoding: .utf8), text.contains("BEGIN CERTIFICATE") {
            let b64 = text.components(separatedBy: "\n")
                .filter { !$0.contains("-----") }
                .joined()
            guard let decoded = Data(base64Encoded: b64) else { return (nil, "PEM 解码失败") }
            der = decoded
        }
        switch format {
        case "der":
            try? der.write(to: out)
            return (out, "已转换为 DER：\(out.lastPathComponent)")
        case "pem":
            let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            let pem = "-----BEGIN CERTIFICATE-----\n\(b64)\n-----END CERTIFICATE-----\n"
            try? pem.write(to: out, atomically: true, encoding: .utf8)
            return (out, "已转换为 PEM：\(out.lastPathComponent)")
        default:
            try? der.base64EncodedString().write(to: out, atomically: true, encoding: .utf8)
            return (out, "已导出 base64：\(out.lastPathComponent)")
        }
    }

    static func dataConvert(_ url: URL, format: String, out: URL) -> (URL?, String) {
        guard let data = try? Data(contentsOf: url) else { return (nil, "读取失败") }
        let ext = url.pathExtension.lowercased()
        var object: Any?
        if ext == "json" {
            object = try? JSONSerialization.jsonObject(with: data)
        } else if ext == "plist" {
            object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } else if ext == "yaml" || ext == "yml" {
            object = parseSimpleYAML(String(data: data, encoding: .utf8) ?? "")
        } else if ext == "xml" {
            // XML 转 JSON/plist 用简易标签提取
            object = ["xml": String(data: data, encoding: .utf8) ?? ""]
        }
        guard let object else { return (nil, "解析失败") }
        switch format {
        case "json":
            guard let json = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
                return (nil, "转 JSON 失败")
            }
            try? json.write(to: out)
        case "plist":
            guard let plist = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0) else {
                return (nil, "转 plist 失败")
            }
            try? plist.write(to: out)
        case "xml":
            guard let plist = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0) else {
                return (nil, "转 XML 失败")
            }
            try? plist.write(to: out)
        case "yaml":
            try? toYAML(object, indent: 0).write(to: out, atomically: true, encoding: .utf8)
        default:
            return (nil, "不支持")
        }
        return (out, "已转换为 \(out.lastPathComponent)")
    }

    static func parseSimpleYAML(_ text: String) -> [String: Any] {
        var result: [String: Any] = [:]
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count > 1 {
                value = String(value.dropFirst().dropLast())
            }
            if let n = Double(value), !value.isEmpty {
                result[key] = n
            } else if value == "true" || value == "false" {
                result[key] = value == "true"
            } else if !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    static func toYAML(_ object: Any, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        if let dict = object as? [String: Any] {
            return dict.keys.sorted().map { key in
                let value = dict[key]!
                if value is [String: Any] || value is [Any] {
                    return "\(pad)\(key):\n\(toYAML(value, indent: indent + 1))"
                }
                return "\(pad)\(key): \(value)"
            }.joined(separator: "\n") + "\n"
        }
        if let array = object as? [Any] {
            return array.map { item in
                if item is [String: Any] || item is [Any] {
                    return "\(pad)-\n\(toYAML(item, indent: indent + 1))"
                }
                return "\(pad)- \(item)"
            }.joined(separator: "\n") + "\n"
        }
        return "\(pad)\(object)\n"
    }
}

// MARK: - 丰富预览
struct RichPreviewView: View {
    let url: URL
    var ext: String { url.pathExtension.lowercased() }
    static let codeExts: Set<String> = ["html","xml","json","plist","rb","js","ts","pl","py","swift","java","c","cpp","h","css","sh","lua","php","go","rs","kt","dart","sql","yaml","yml","toml","ini","conf","cfg","md","txt","log","csv","srt"]
    static let imageExts: Set<String> = ["png","jpg","jpeg","gif","webp","bmp","tiff","tif","heic","avif","avifs","ico","svg"]
    static func supports(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return codeExts.contains(ext) || imageExts.contains(ext)
            || ["pdf","epub","mobi","azw","azw3","chm","djvu","sketch","xd","psd","kra","ora","ai","eps","ps",
                "lottie","json","svga","tgs","flif","cdr","mindnode","ipynb","ttf","otf","woff","woff2",
                "cer","crt","der","pem","p12","mp4","mov","m4v","mp3","m4a","wav","flac","docx","xlsx","pptx","mhtml","mht",
                "doc","xls","ppt","rtf","pages","numbers","key","wps","et","dps","odt","ods","odp","ott","ots","otp",
                "fb2","xps","oxps","cbz","vcf","ics","eml","tex","org","rst","adoc"].contains(ext)
    }
    var isLottieJSON: Bool {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data.prefix(2000), encoding: .utf8) else { return false }
        return text.contains("\"layers\"") && text.contains("\"fr\"")
    }
    var body: some View {
        Group {
            if Self.imageExts.contains(ext) {
                ImagePreview(url: url)
            } else if ext == "pdf" || ext == "ai" {
                PDFPreview(url: url)
            } else if ["mp4","mov","m4v","mp3","m4a","wav","flac"].contains(ext) {
                MediaPreview(url: url)
            } else if ["sketch","xd","kra","ora","mindnode"].contains(ext) {
                ContainerPreview(url: url)
            } else if ext == "epub" {
                ContainerPreview(url: url)
            } else if ["ttf","otf","woff","woff2"].contains(ext) {
                FontPreview(url: url)
            } else if ["cer","crt","der","pem"].contains(ext) {
                CertPreview(url: url)
            } else if ext == "psd" {
                PSDPreview(url: url)
            } else if ext == "lottie" || ext == "tgs" || (ext == "json" && isLottieJSON) {
                LottiePlayerView(url: url)
            } else if ext == "svga" {
                SVGAPlayerView(url: url)
            } else if ["mobi","azw","azw3","djvu","cdr","chm"].contains(ext) {
                EbookPreview(url: url)
            } else if ext == "html" || ext == "htm",
                      UserDefaults.standard.string(forKey: "htmlPreview") == "网页" {
                WebPreview(url: url)
            } else if ["doc","xls","ppt","rtf","pages","numbers","key","wps","et","dps","docx","xlsx","pptx",
                        "odt","ods","odp","ott","ots","otp","fb2","xps","oxps","cbz","vcf","ics","eml",
                        "tex","org","rst","adoc"].contains(ext) {
                DocumentPreview(url: url)
            } else if Self.codeExts.contains(ext) || ["ipynb","mhtml","mht","eps","ps","djvu","chm","mobi","azw","azw3","cdr","flif","p12"].contains(ext) {
                TextPreview(url: url)
            } else {
                PreviewView(url: url)
            }
        }
        .liquidGlassBackground()
    }
}

struct ImagePreview: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failed = false
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                } else if failed {
                    ContentUnavailableView("图片无法预览", systemImage: "photo")
                } else {
                    ProgressView()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .scaleEffect(scale)
            .offset(offset)
            .highPriorityGesture(
                MagnifyGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * pow(value.magnification, 1.4), 1), 6)
                    }
                    .onEnded { _ in
                        lastScale = scale
                        if scale <= 1 {
                            offset = .zero
                            lastOffset = .zero
                        }
                    }
                    .simultaneously(with:
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard scale > 1 else { return }
                                let maxX = (scale - 1) * geo.size.width / 2
                                let maxY = (scale - 1) * geo.size.height / 2
                                offset = CGSize(
                                    width: min(max(lastOffset.width + value.translation.width, -maxX), maxX),
                                    height: min(max(lastOffset.height + value.translation.height, -maxY), maxY))
                            }
                            .onEnded { _ in lastOffset = offset }
                    )
            )
            .onTapGesture(count: 2) {
                withAnimation {
                    if scale > 1 {
                        scale = 1
                        lastScale = 1
                        offset = .zero
                        lastOffset = .zero
                    } else {
                        scale = 2.5
                        lastScale = 2.5
                    }
                }
            }
        }
        .clipped()
        .task(id: url.path) {
            // 后台降采样到屏幕尺寸，左右滑动不卡
            let loaded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1600,
                    kCGImageSourceCreateThumbnailWithTransform: true
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
                return UIImage(cgImage: cg)
            }.value
            image = loaded
            failed = loaded == nil
        }
    }
}

struct PDFPreview: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = PDFDocument(url: url)
        view.autoScales = true
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}

struct MediaPreview: View {
    let url: URL
    var body: some View {
        if ["mp4","mov","m4v","mkv","avi","webm"].contains(url.pathExtension.lowercased()) {
            ShuVideoPlayerView(url: url)
        } else {
            AudioPreviewView(url: url)
        }
    }
}

struct AudioPreviewView: View {
    let url: URL
    @State private var player: AVPlayer?
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "music.note").font(.system(size: 64)).foregroundStyle(.purple)
            Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
            if let player {
                VideoPlayerView(player: player).frame(height: 80)
            }
        }
        .onAppear {
            player = AVPlayer(url: url)
            player?.play()
        }
        .onDisappear { player?.pause() }
    }
}

struct VideoPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        return vc
    }
    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}
}

struct ContainerPreview: View {
    let url: URL
    @State private var image: UIImage?
    @State private var text = "加载中…"
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .glassCard()
                }
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .glassCard()
            }
            .padding()
        }
        .task { load() }
    }
    func load() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("preview-\(UUID().uuidString)")
        let r = ArchiveEngine.extract(file: url, password: nil, to: tmp)
        guard r.0 > 0 else { text = "打开失败：\(r.1)"; return }
        var names: [String] = []
        var previewImage: UIImage?
        if let e = FileManager.default.enumerator(at: tmp, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in e {
                names.append(String(file.path.dropFirst(tmp.path.count + 1)))
                let name = file.lastPathComponent.lowercased()
                if previewImage == nil,
                   name.contains("preview") || name.contains("mergedimage") || name.contains("thumbnail") || name.hasSuffix(".png") {
                    previewImage = UIImage(contentsOfFile: file.path)
                }
            }
        }
        image = previewImage
        text = "内部文件（\(names.count) 个）：\n" + names.prefix(200).joined(separator: "\n")
    }
}

struct FontPreview: View {
    let url: URL
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let font = loadFont() {
                    Text("Shu FileBox 1234567890")
                        .font(Font(font as CTFont))
                    Text("永和九年，岁在癸丑，暮春之初，会于会稽山阴之兰亭。")
                        .font(Font(font as CTFont))
                    Text("ABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz")
                        .font(Font(font as CTFont))
                } else {
                    Text("字体加载失败")
                }
            }
            .padding()
            .glassCard()
            .padding()
        }
    }
    func loadFont() -> CTFont? {
        guard let data = try? Data(contentsOf: url),
              let provider = CGDataProvider(data: data as CFData),
              let cgFont = CGFont(provider) else { return nil }
        return CTFontCreateWithGraphicsFont(cgFont, 28, nil, nil)
    }
}

struct CertPreview: View {
    let url: URL
    var body: some View {
        ScrollView {
            Text(certInfo())
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .glassCard()
                .padding()
        }
    }
    func certInfo() -> String {
        guard var data = try? Data(contentsOf: url) else { return "读取失败" }
        if let text = String(data: data, encoding: .utf8), text.contains("BEGIN CERTIFICATE") {
            let b64 = text.components(separatedBy: "\n").filter { !$0.contains("-----") }.joined()
            if let decoded = Data(base64Encoded: b64) { data = decoded }
        }
        guard let cert = SecCertificateCreateWithData(nil, data as CFData) else {
            return "证书解析失败（可能是 p12 需要密码）"
        }
        var info = ""
        if let subject = SecCertificateCopySubjectSummary(cert) as String? {
            info += "主题: \(subject)\n"
        }
        let fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        info += "SHA256 指纹:\n\(fingerprint)\n"
        info += "大小: \(data.count) 字节\n"
        return info
    }
}

struct PSDPreview: View {
    let url: URL
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let image = compositeImage() {
                    Image(uiImage: image).resizable().scaledToFit().glassCard()
                }
                Text(psdInfo())
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().glassCard()
            }
            .padding()
        }
    }
    func psdInfo() -> String {
        guard let data = try? Data(contentsOf: url), data.count > 26,
              String(data: data.prefix(4), encoding: .ascii) == "8BPS" else { return "不是有效的 psd" }
        let channels = data.u16be(12)
        let height = data.u32be(14)
        let width = data.u32be(18)
        let depth = data.u16be(22)
        let colorMode = data.u16be(24)
        return "PSD\n尺寸: \(width) × \(height)\n通道: \(channels)\n位深: \(depth)\n颜色模式: \(colorMode)"
    }
    func compositeImage() -> UIImage? {
        // ImageIO 可读 psd 合成图
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct AnimationPreview: View {
    let url: URL
    var body: some View {
        TextPreview(url: url, note: "动画 JSON 已解析（lottie/svga/tgs 完整播放需动画库，这里显示结构）")
    }
}

struct TextPreview: View {
    let url: URL
    var note: String?
    @State private var content: AttributedString?
    @State private var truncated = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if truncated {
                    Text("文件较大，只显示前面部分，点右上角编辑看全文")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text(content ?? AttributedString("读取中…"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
            .padding()
        }
        .background(Color(.secondarySystemBackground))
        .task(id: url.path) {
            let result = await Task.detached(priority: .userInitiated) {
                Self.makeContent(url: url)
            }.value
            content = result.0
            truncated = result.1
        }
    }

    // 大文件不做逐词高亮（会卡死空白），只显示纯文本；超长截断显示
    static func makeContent(url: URL) -> (AttributedString, Bool) {
        var text = loadText(url: url)
        var truncated = false
        if text.count > 120000 {
            text = String(text.prefix(120000))
            truncated = true
        }
        var result = AttributedString(text)
        result.foregroundColor = .primary
        guard text.count <= 20000 else { return (result, truncated) }
        let keywords = ["func","var","let","class","struct","import","return","if","else","for","while",
                        "function","const","def","public","private","static","void","int","string","true","false","null","nil"]
        for keyword in keywords {
            var searchRange = result.startIndex..<result.endIndex
            while let range = result[searchRange].range(of: keyword) {
                result[range].foregroundColor = .purple
                result[range].font = .system(.caption, design: .monospaced).bold()
                searchRange = range.upperBound..<result.endIndex
            }
        }
        var searchRange = result.startIndex..<result.endIndex
        var guardCount = 0
        while let open = result[searchRange].range(of: "\""), guardCount < 2000 {
            guardCount += 1
            let after = open.upperBound..<result.endIndex
            guard let close = result[after].range(of: "\"") else { break }
            result[open.lowerBound..<close.upperBound].foregroundColor = .orange
            searchRange = close.upperBound..<result.endIndex
        }
        return (result, truncated)
    }

    static func loadText(url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        guard let data = try? Data(contentsOf: url) else { return "读取失败" }
        if ext == "tgs" {
            if let raw = try? GzipArchivePreview.decompress(data),
               let text = String(data: raw, encoding: .utf8) { return text }
        }
        if ext == "plist" {
            if let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
               let json = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: json, encoding: .utf8) { return text }
        }
        if ext == "json" || ext == "lottie" {
            if data.count <= 200000,
               let obj = try? JSONSerialization.jsonObject(with: data),
               let json = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: json, encoding: .utf8) { return text }
        }
        if let text = FileConverter.readText(url) { return text }
        var hex = "二进制数据（\(data.count) 字节）\n"
        for offset in stride(from: 0, to: min(data.count, 4096), by: 16) {
            let chunk = data.subdata(in: offset..<min(offset + 16, data.count))
            let hexPart = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = chunk.map { (32...126).contains($0) ? String(UnicodeScalar($0)) : "." }.joined()
            hex += String(format: "%08x  %@  %@\n", offset, hexPart, ascii)
        }
        return hex
    }
}

enum GzipArchivePreview {
    static func decompress(_ data: Data) throws -> Data {
        // tgs 是 gzip 的 lottie json
        var pos = 10
        guard data.count > 18, data[0] == 0x1F, data[1] == 0x8B else { throw ArchiveEngine.err("不是 gzip") }
        let flg = data[3]
        if flg & 4 != 0 { pos += 2 + Int(data.u16(pos)) }
        if flg & 8 != 0 { while pos < data.count, data[pos] != 0 { pos += 1 }; pos += 1 }
        if flg & 16 != 0 { while pos < data.count, data[pos] != 0 { pos += 1 }; pos += 1 }
        if flg & 2 != 0 { pos += 2 }
        guard pos < data.count - 8 else { throw ArchiveEngine.err("gzip 损坏") }
        return try ArchiveEngine.appleDecompress(data.subdata(in: pos..<(data.count - 8)), COMPRESSION_ZLIB)
    }
}

struct WebPreview: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
