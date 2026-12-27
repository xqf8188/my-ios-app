import SwiftUI
import Vision
import ImageIO
import UniformTypeIdentifiers

// MARK: - 图片编辑（查看图片时点编辑，9 个功能照截图排版）

struct ImageEditView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var ocrText: String?
    @State private var showResize = false
    @State private var resizePercent = 50.0
    @State private var showGrid = false
    @State private var gridRows = 3
    @State private var gridCols = 3
    @State private var showWatermark = false
    @State private var watermarkText = ""
    @State private var working = false
    @State private var pickMode: String?

    let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    editCard("去背景", icon: "wand.and.stars", color: .purple) { removeBackground() }
                    editCard("去除位置信息", icon: "location.slash", color: .green) { stripLocation() }
                    editCard("调整图片大小", icon: "arrow.up.left.and.arrow.down.right", color: .blue) { showResize = true }
                    editCard("拼接图片", icon: "rectangle.stack", color: .teal) { pickMode = "stitch" }
                    editCard("网格切分", icon: "grid", color: .blue) { showGrid = true }
                    editCard("图片转 GIF", icon: "photo.stack", color: .pink) { pickMode = "gif" }
                    editCard("GIF 转图片", icon: "rectangle.split.3x1", color: .red) { gifToImages() }
                    editCard("图片转文字", icon: "text.viewfinder", color: .gray) { ocr() }
                    editCard("图片水印", icon: "c.circle", color: .cyan) { showWatermark = true }
                }
                .padding(16)
                if working {
                    HStack { ProgressView(); Text("处理中…") }
                        .padding(.bottom, 20)
                }
            }
            .navigationTitle("图片编辑")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: Binding(get: { pickMode != nil }, set: { if !$0 { pickMode = nil } })) {
                InAppImagePicker(exclude: url) { urls in
                    let mode = pickMode
                    pickMode = nil
                    if mode == "stitch" { stitch(with: urls) }
                    else if mode == "gif" { imagesToGIF(with: urls) }
                }
            }
            .alert("提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
            .sheet(isPresented: Binding(get: { ocrText != nil }, set: { if !$0 { ocrText = nil } })) {
                NavigationStack {
                    ScrollView {
                        Text(ocrText ?? "")
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .navigationTitle("图片转文字")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存为 txt") {
                                if let ocrText {
                                    let dest = uniqueDest(name: baseName + "-文字", ext: "txt")
                                    try? ocrText.write(to: dest, atomically: true, encoding: .utf8)
                                    message = "已保存「\(dest.lastPathComponent)」到 Shu 文件"
            notifyFilesChanged()
                                }
                                ocrText = nil
                            }
                        }
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { ocrText = nil }
                        }
                    }
                }
            }
            .alert("调整图片大小", isPresented: $showResize) {
                TextField("缩放百分比 10-200", value: $resizePercent, format: .number)
                    .keyboardType(.decimalPad)
                Button("生成") { resize() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("填百分比，比如 50 就是缩小一半，200 就是放大一倍")
            }
            .alert("网格切分", isPresented: $showGrid) {
                TextField("行数", value: $gridRows, format: .number)
                    .keyboardType(.numberPad)
                TextField("列数", value: $gridCols, format: .number)
                    .keyboardType(.numberPad)
                Button("切分") { gridSplit() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("比如行 3 列 3，切成 9 张")
            }
            .alert("图片水印", isPresented: $showWatermark) {
                TextField("水印文字", text: $watermarkText)
                Button("生成") { watermark() }
                Button("取消", role: .cancel) {}
            }
        }
    }

    func editCard(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 22))
                    .foregroundStyle(color)
                    .frame(width: 48, height: 48)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                Text(title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
            }
            .padding(14)
            .background(.background, in: RoundedRectangle(cornerRadius: 22))
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(working)
    }

    var baseName: String { url.deletingPathExtension().lastPathComponent }

    func uniqueDest(name: String, ext: String) -> URL {
        FileStore.uniqueURL(in: FileStore.documents, name: "\(name).\(ext)")
    }

    func loadImage() -> UIImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    func savePNG(_ image: UIImage, name: String) {
        guard let data = image.pngData() else {
            message = "生成失败"
            return
        }
        let dest = uniqueDest(name: name, ext: "png")
        do {
            try data.write(to: dest)
            message = "已保存「\(dest.lastPathComponent)」到 Shu 文件"
            notifyFilesChanged()
        } catch {
            message = "保存失败：\(error.localizedDescription)"
        }
    }

    // 去背景：系统前景主体蒙版
    func removeBackground() {
        guard let image = loadImage(), let cg = image.cgImage else {
            message = "图片读不了"
            return
        }
        working = true
        Task.detached(priority: .userInitiated) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cg)
            var result: UIImage?
            var errorText: String?
            do {
                try handler.perform([request])
                if let observation = request.results?.first {
                    let buffer = try observation.generateMaskedImage(
                        ofInstances: observation.allInstances,
                        from: handler,
                        croppedToInstancesExtent: false)
                    let ci = CIImage(cvPixelBuffer: buffer)
                    let context = CIContext()
                    if let out = context.createCGImage(ci, from: ci.extent) {
                        result = UIImage(cgImage: out)
                    }
                }
                if result == nil { errorText = "没识别到主体，换一张主体清楚的图试试" }
            } catch {
                errorText = "去背景失败：\(error.localizedDescription)"
            }
            await MainActor.run {
                working = false
                if let result {
                    savePNG(result, name: baseName + "-去背景")
                } else {
                    message = errorText
                }
            }
        }
    }

    // 去除位置信息：重写图片去掉 EXIF/GPS
    func stripLocation() {
        guard let image = loadImage() else {
            message = "图片读不了"
            return
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        let clean = renderer.image { _ in
            image.draw(at: .zero)
        }
        guard let data = clean.jpegData(compressionQuality: 0.95) else {
            message = "生成失败"
            return
        }
        let dest = uniqueDest(name: baseName + "-无位置", ext: "jpg")
        do {
            try data.write(to: dest)
            message = "已保存「\(dest.lastPathComponent)」，位置和拍摄信息已去除"
            notifyFilesChanged()
        } catch {
            message = "保存失败：\(error.localizedDescription)"
        }
    }

    func resize() {
        guard let image = loadImage() else {
            message = "图片读不了"
            return
        }
        let percent = min(max(resizePercent, 5), 400)
        let newSize = CGSize(width: image.size.width * percent / 100,
                             height: image.size.height * percent / 100)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        savePNG(resized, name: baseName + "-\(Int(percent))%")
    }

    // 拼接图片：当前图 + 再选几张，竖向拼
    func stitch(with urls: [URL]) {
        do {
            guard !urls.isEmpty else { return }
            var images: [UIImage] = []
            if let first = loadImage() { images.append(first) }
            for picked in urls {
                if let data = try? Data(contentsOf: picked), let img = UIImage(data: data) {
                    images.append(img)
                }
            }
            guard images.count > 1 else {
                message = "选的图片读不了"
                return
            }
            let width = images.map { $0.size.width }.max() ?? 0
            var totalHeight: CGFloat = 0
            var scaled: [(UIImage, CGSize)] = []
            for img in images {
                let h = img.size.height * width / max(img.size.width, 1)
                scaled.append((img, CGSize(width: width, height: h)))
                totalHeight += h
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: totalHeight), format: format)
            let result = renderer.image { _ in
                var y: CGFloat = 0
                for (img, size) in scaled {
                    img.draw(in: CGRect(x: 0, y: y, width: size.width, height: size.height))
                    y += size.height
                }
            }
            savePNG(result, name: baseName + "-拼接")
        }
    }

    func gridSplit() {
        guard let image = loadImage(), let cg = image.cgImage else {
            message = "图片读不了"
            return
        }
        let rows = min(max(gridRows, 1), 10)
        let cols = min(max(gridCols, 1), 10)
        let folder = FileStore.uniqueURL(in: FileStore.documents, name: baseName + "-切分")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tileW = cg.width / cols
        let tileH = cg.height / rows
        var count = 0
        for row in 0..<rows {
            for col in 0..<cols {
                let rect = CGRect(x: col * tileW, y: row * tileH, width: tileW, height: tileH)
                if let tile = cg.cropping(to: rect),
                   let data = UIImage(cgImage: tile).pngData() {
                    let dest = folder.appendingPathComponent("\(baseName)-\(row + 1)-\(col + 1).png")
                    if (try? data.write(to: dest)) != nil { count += 1 }
                }
            }
        }
        message = "已切成 \(count) 张，保存在「\(folder.lastPathComponent)」文件夹"
        notifyFilesChanged()
    }

    // 图片转 GIF：当前图 + 再选几张做帧
    func imagesToGIF(with urls: [URL]) {
        do {
            var images: [UIImage] = []
            if let first = loadImage() { images.append(first) }
            for picked in urls {
                if let data = try? Data(contentsOf: picked), let img = UIImage(data: data) {
                    images.append(img)
                }
            }
            guard images.count > 1 else {
                message = "再选至少 1 张图片做 GIF 帧"
                return
            }
            let dest = uniqueDest(name: baseName + "-动图", ext: "gif")
            guard let destination = CGImageDestinationCreateWithURL(
                dest as CFURL, UTType.gif.identifier as CFString, images.count, nil) else {
                message = "GIF 生成失败"
                return
            }
            let gifProps: [String: Any] = [
                kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFLoopCount as String: 0]
            ]
            CGImageDestinationSetProperties(destination, gifProps as CFDictionary)
            let frameProps: [String: Any] = [
                kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFDelayTime as String: 0.5]
            ]
            for img in images {
                if let cg = img.cgImage {
                    CGImageDestinationAddImage(destination, cg, frameProps as CFDictionary)
                }
            }
            if CGImageDestinationFinalize(destination) {
                message = "已保存「\(dest.lastPathComponent)」，共 \(images.count) 帧"
                notifyFilesChanged()
            } else {
                message = "GIF 生成失败"
            }
        }
    }

    func gifToImages() {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            message = "图片读不了"
            return
        }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else {
            message = "没有读到帧"
            return
        }
        let folder = FileStore.uniqueURL(in: FileStore.documents, name: baseName + "-帧")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var saved = 0
        for index in 0..<count {
            if let cg = CGImageSourceCreateImageAtIndex(src, index, nil),
               let data = UIImage(cgImage: cg).pngData() {
                let dest = folder.appendingPathComponent("\(baseName)-\(index + 1).png")
                if (try? data.write(to: dest)) != nil { saved += 1 }
            }
        }
        message = "已提取 \(saved) 帧，保存在「\(folder.lastPathComponent)」文件夹"
        notifyFilesChanged()
    }

    func ocr() {
        guard let image = loadImage(), let cg = image.cgImage else {
            message = "图片读不了"
            return
        }
        working = true
        Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cg)
            var text = ""
            do {
                try handler.perform([request])
                text = (request.results ?? [])
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n")
            } catch {
                text = ""
            }
            await MainActor.run {
                working = false
                ocrText = text.isEmpty ? "没识别到文字" : text
            }
        }
    }

    func watermark() {
        let text = watermarkText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        guard let image = loadImage() else {
            message = "图片读不了"
            return
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        let result = renderer.image { _ in
            image.draw(at: .zero)
            let fontSize = max(image.size.width / 18, 16)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: fontSize),
                .foregroundColor: UIColor.white.withAlphaComponent(0.85),
                .strokeColor: UIColor.black.withAlphaComponent(0.4),
                .strokeWidth: -2
            ]
            let textSize = (text as NSString).size(withAttributes: attrs)
            let point = CGPoint(x: image.size.width - textSize.width - fontSize * 0.6,
                                y: image.size.height - textSize.height - fontSize * 0.6)
            (text as NSString).draw(at: point, withAttributes: attrs)
        }
        savePNG(result, name: baseName + "-水印")
    }
}


// 读取 app 已导入的图片（不跳系统文件夹）
struct InAppImagePicker: View {
    let exclude: URL
    var onPick: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []

    var images: [URL] {
        Categories.allFiles().filter {
            ["jpg","jpeg","png","gif","heic","heif","webp","bmp","tiff","tif","avif"]
                .contains($0.pathExtension.lowercased()) && $0.path != exclude.path
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if images.isEmpty {
                    Text("Shu 里还没有其它导入的图片，先回首页导入图片再来。")
                        .foregroundStyle(.secondary)
                }
                ForEach(images, id: \.path) { url in
                    Button {
                        if selected.contains(url.path) { selected.remove(url.path) }
                        else { selected.insert(url.path) }
                    } label: {
                        HStack(spacing: 12) {
                            FileThumbnail(entry: FileEntry(url: url), size: 40)
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            if selected.contains(url.path) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("选 Shu 里的图片")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定（\(selected.count)）") {
                        onPick(images.filter { selected.contains($0.path) })
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
    }
}
