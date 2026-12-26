import SwiftUI

// MARK: - 全平台文档格式预览
// ODF(odt/ods/odp)、FB2、XPS、CBZ 提取正文/图片；
// Office 旧格式、iWork、RTF、WPS 交系统 QuickLook 渲染。

struct DocumentPreview: View {
    let url: URL
    @State private var text: String?
    @State private var images: [UIImage] = []

    var ext: String { url.pathExtension.lowercased() }
    var isQuickLook: Bool {
        ["doc","xls","ppt","rtf","pages","numbers","key","wps","et","dps",
         "docx","xlsx","pptx","odt","ods","odp"].contains(ext) && text == nil && images.isEmpty
    }

    var body: some View {
        Group {
            if !images.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                        }
                    }
                    .padding()
                }
            } else if let text {
                ScrollView {
                    Text(text)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
                        .padding()
                }
                .background(Color(.secondarySystemBackground))
            } else if isQuickLook {
                PreviewView(url: url)
            } else {
                ProgressView("读取中…")
            }
        }
        .task(id: url.path) {
            let result = await Task.detached(priority: .userInitiated) {
                Self.extract(url: url)
            }.value
            text = result.0
            images = result.1
        }
    }

    static func extract(url: URL) -> (String?, [UIImage]) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "odt", "ods", "odp", "ott", "ots", "otp":
            return (odfText(url: url), [])
        case "fb2":
            return (xmlText(url: url), [])
        case "xps", "oxps":
            return (xpsText(url: url), [])
        case "cbz":
            return (nil, cbzImages(url: url))
        case "vcf", "ics", "eml", "tex", "org", "rst", "adoc", "wiki", "textile":
            return (FileConverter.readText(url), [])
        default:
            return (nil, [])
        }
    }

    // ODF 是 zip 包，正文在 content.xml
    static func odfText(url: URL) -> String? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shu-odf-\(abs(url.path.hashValue))", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        let result = ArchiveEngine.extract(file: url, password: nil, to: dir)
        guard result.0 > 0,
              let data = try? Data(contentsOf: dir.appendingPathComponent("content.xml")),
              let xml = String(data: data, encoding: .utf8) else { return nil }
        return stripXML(xml)
    }

    static func xpsText(url: URL) -> String? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shu-xps-\(abs(url.path.hashValue))", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        let result = ArchiveEngine.extract(file: url, password: nil, to: dir)
        guard result.0 > 0,
              let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return nil }
        var pages: [String] = []
        for case let file as URL in enumerator where file.pathExtension.lowercased() == "fpage" {
            if let data = try? Data(contentsOf: file),
               let xml = String(data: data, encoding: .utf8) {
                // XPS 文字在 UnicodeString 属性里
                var texts: [String] = []
                var rest = xml[...]
                while let range = rest.range(of: "UnicodeString=\"") {
                    rest = rest[range.upperBound...]
                    if let end = rest.firstIndex(of: "\"") {
                        texts.append(String(rest[..<end]))
                        rest = rest[end...]
                    } else { break }
                }
                if !texts.isEmpty { pages.append(texts.joined()) }
            }
        }
        return pages.isEmpty ? nil : pages.joined(separator: "\n\n")
    }

    static func cbzImages(url: URL) -> [UIImage] {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shu-cbz-\(abs(url.path.hashValue))", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        let result = ArchiveEngine.extract(file: url, password: nil, to: dir)
        guard result.0 > 0,
              let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var files: [URL] = []
        for case let file as URL in enumerator
        where ["jpg","jpeg","png","webp","gif","bmp"].contains(file.pathExtension.lowercased()) {
            files.append(file)
        }
        files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return files.prefix(100).compactMap { UIImage(contentsOfFile: $0.path) }
    }

    static func xmlText(url: URL) -> String? {
        guard let text = FileConverter.readText(url) else { return nil }
        return stripXML(text)
    }

    static func stripXML(_ xml: String) -> String {
        var result = xml
        for tag in ["</text:p>", "</text:h>", "</table:row>", "</p>", "</title>", "<br/>", "<br />"] {
            result = result.replacingOccurrences(of: tag, with: "\n")
        }
        result = result.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, char) in [("&amp;","&"),("&lt;","<"),("&gt;",">"),("&quot;","\""),("&apos;","'"),("&nbsp;"," ")] {
            result = result.replacingOccurrences(of: entity, with: char)
        }
        let lines = result.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }
}
