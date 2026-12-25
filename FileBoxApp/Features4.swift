import SwiftUI
import PDFKit
import PhotosUI
import UniformTypeIdentifiers

enum FileClipboard {
    static var url: URL?
    static var isMove = false
}

enum ConvertTools {
    static func convertImage(_ url: URL, to format: String, quality: Double) -> URL? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        let data: Data?
        let ext: String
        switch format {
        case "png":
            data = image.pngData(); ext = "png"
        case "heic":
            data = image.heicData(compressionQuality: quality); ext = "heic"
        default:
            data = image.jpegData(compressionQuality: quality); ext = "jpg"
        }
        guard let data else { return nil }
        let name = url.deletingPathExtension().lastPathComponent + "." + ext
        let dest = FileStore.uniqueURL(in: url.deletingLastPathComponent(), name: name)
        do {
            try data.write(to: dest)
            return dest
        } catch {
            return nil
        }
    }

    static func pdfPagesToImages(_ url: URL) -> Bool {
        guard let doc = PDFDocument(url: url) else { return false }
        let dir = FileStore.uniqueURL(in: url.deletingLastPathComponent(),
                                      name: url.deletingPathExtension().lastPathComponent + " 图片")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let scale: CGFloat = 2
            let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            let image = page.thumbnail(of: size, for: .mediaBox)
            if let data = image.pngData() {
                try? data.write(to: dir.appendingPathComponent("第\(i + 1)页.png"))
            }
        }
        return doc.pageCount > 0
    }

    static func splitPDF(_ url: URL) -> Bool {
        guard let doc = PDFDocument(url: url), doc.pageCount > 1 else { return false }
        let dir = FileStore.uniqueURL(in: url.deletingLastPathComponent(),
                                      name: url.deletingPathExtension().lastPathComponent + " 分割")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let single = PDFDocument()
            single.insert(page, at: 0)
            single.write(to: dir.appendingPathComponent("第\(i + 1)页.pdf"))
        }
        return true
    }

    static func mergePDFs(in dir: URL) -> Bool {
        let pdfs = FileStore.list(dir).filter { $0.url.pathExtension.lowercased() == "pdf" }
        guard pdfs.count > 1 else { return false }
        let merged = PDFDocument()
        var index = 0
        for entry in pdfs {
            guard let doc = PDFDocument(url: entry.url) else { continue }
            for i in 0..<doc.pageCount {
                if let page = doc.page(at: i) {
                    merged.insert(page, at: index)
                    index += 1
                }
            }
        }
        let dest = FileStore.uniqueURL(in: dir, name: "合并.pdf")
        return merged.write(to: dest)
    }
}

extension UIImage {
    func heicData(compressionQuality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.heic.identifier as CFString, 1, nil),
            let cgImage else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: compressionQuality] as CFDictionary
        CGImageDestinationAddImage(destination, cgImage, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
