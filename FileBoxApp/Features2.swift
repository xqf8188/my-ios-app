import SwiftUI
import CryptoKit
import AVFoundation
import Photos
import SWCompression
import UnrarKit

enum ArchiveExtractor {
    static func extract(_ file: URL, to destDir: URL) -> Bool {
        let ext = file.pathExtension.lowercased()
        let fm = FileManager.default
        try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        do {
            switch ext {
            case "zip":
                return ZipArchive.extract(file, to: destDir)
            case "rar":
                let archive = try URKArchive(url: file)
                try archive.extractFiles(to: destDir.path, overwrite: true)
                return true
            case "7z":
                let data = try Data(contentsOf: file)
                let entries = try SevenZipContainer.open(container: data)
                return write(entries: entries.map { ($0.info.name, $0.data, $0.info.name.hasSuffix("/")) }, to: destDir)
            case "tar":
                let data = try Data(contentsOf: file)
                let entries = try TarContainer.open(container: data)
                return write(entries: entries.map { ($0.info.name, $0.data, $0.info.type == .directory) }, to: destDir)
            case "gz", "gzip", "tgz":
                let data = try Data(contentsOf: file)
                let raw = try GzipArchive.unarchive(archive: data)
                if ext == "tgz" || file.lastPathComponent.lowercased().hasSuffix(".tar.gz") {
                    let entries = try TarContainer.open(container: raw)
                    return write(entries: entries.map { ($0.info.name, $0.data, $0.info.type == .directory) }, to: destDir)
                }
                let name = file.deletingPathExtension().lastPathComponent
                try raw.write(to: destDir.appendingPathComponent(name))
                return true
            case "xz":
                let data = try Data(contentsOf: file)
                let raw = try XZArchive.unarchive(archive: data)
                let name = file.deletingPathExtension().lastPathComponent
                try raw.write(to: destDir.appendingPathComponent(name))
                return true
            case "bz2", "bzip2":
                let data = try Data(contentsOf: file)
                let raw = try BZip2.decompress(data: data)
                let name = file.deletingPathExtension().lastPathComponent
                try raw.write(to: destDir.appendingPathComponent(name))
                return true
            default:
                return false
            }
        } catch {
            return false
        }
    }

    private static func write(entries: [(String, Data?, Bool)], to destDir: URL) -> Bool {
        let fm = FileManager.default
        var count = 0
        for (name, data, isDir) in entries {
            if name.isEmpty || name.contains("..") { continue }
            let target = destDir.appendingPathComponent(name)
            if isDir {
                try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else if let data {
                try? fm.createDirectory(at: target.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
                if (try? data.write(to: target)) != nil { count += 1 }
            }
        }
        return count > 0
    }
}

struct ShuFileInfoView: View {
    let url: URL
    @State private var md5 = "计算中…"
    @State private var sha256 = "计算中…"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("文件名", value: url.lastPathComponent)
                LabeledContent("类型", value: url.pathExtension.isEmpty ? "文件夹/未知" : url.pathExtension)
                LabeledContent("大小", value: FileEntry(url: url).sizeText)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
                    if let created = attrs[.creationDate] as? Date {
                        LabeledContent("创建于", value: created.formatted())
                    }
                    if let modified = attrs[.modificationDate] as? Date {
                        LabeledContent("修改于", value: modified.formatted())
                    }
                }
                LabeledContent("路径", value: url.path)
                Section("文件哈希") {
                    VStack(alignment: .leading) {
                        Text("MD5").font(.caption).foregroundStyle(.secondary)
                        Text(md5).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    }
                    VStack(alignment: .leading) {
                        Text("SHA256").font(.caption).foregroundStyle(.secondary)
                        Text(sha256).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("文件信息")
            .toolbar {
                Button("完成") { dismiss() }
            }
            .task {
                let target = url
                let result = await Task.detached(priority: .userInitiated) { () -> (String, String) in
                    guard let data = try? Data(contentsOf: target) else { return ("无法读取", "无法读取") }
                    let md5 = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    return (md5, sha)
                }.value
                md5 = result.0
                sha256 = result.1
            }
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onCode = { code in
            onCode(code)
            dismiss()
        }
        return controller
    }
    func updateUIViewController(_ uiViewController: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var found = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
            DispatchQueue.global(qos: .userInitiated).async { [session] in
                session.startRunning()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning { session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput,
                            didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard !found,
                  let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = object.stringValue else { return }
            found = true
            onCode?(value)
        }
    }
}

enum PhotoSaver {
    static func save(_ url: URL, completion: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                let ext = url.pathExtension.lowercased()
                if ["mp4", "mov"].contains(ext) {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                }
            } completionHandler: { success, _ in
                DispatchQueue.main.async { completion(success) }
            }
        }
    }
}
