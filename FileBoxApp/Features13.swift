import SwiftUI
import AVFoundation

// MARK: - 视频编辑（查看视频时点编辑，7 个功能照截图排版）

struct VideoEditView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?
    @State private var working = false
    @State private var showSpeed = false
    @State private var speed = 2.0
    @State private var showFPS = false
    @State private var fps = 30.0

    let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    editCard("合并视频", icon: "film.stack", color: .indigo) { merge() }
                    editCard("视频速度", icon: "gauge.with.dots.needle.67percent", color: .orange) { showSpeed = true }
                    editCard("Video Frame Rate", icon: "film", color: .blue) { showFPS = true }
                    editCard("旋转视频", icon: "rotate.right", color: .teal) { rotate() }
                    editCard("去除声音", icon: "speaker.slash", color: .red) { mute() }
                    editCard("倒放视频", icon: "backward.fill", color: .purple) { reverse() }
                    editCard("视频转图片", icon: "photo.stack", color: .indigo) { frames() }
                }
                .padding(16)
                if working {
                    HStack { ProgressView(); Text("处理中，视频长会慢一点…") }
                        .padding(.bottom, 20)
                }
            }
            .navigationTitle("视频编辑")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .alert("提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
            .alert("视频速度", isPresented: $showSpeed) {
                TextField("倍速 0.25-4", value: $speed, format: .number)
                    .keyboardType(.decimalPad)
                Button("生成") { changeSpeed() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("2 是快一倍，0.5 是慢一倍")
            }
            .alert("Video Frame Rate", isPresented: $showFPS) {
                TextField("帧率 fps", value: $fps, format: .number)
                    .keyboardType(.decimalPad)
                Button("生成") { changeFPS() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("比如 24、30、60")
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
                    .lineLimit(2)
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

    func destURL(_ suffix: String) -> URL {
        FileStore.uniqueURL(in: FileStore.documents, name: "\(baseName)-\(suffix).mp4")
    }

    func export(_ composition: AVMutableComposition,
                videoComposition: AVMutableVideoComposition? = nil,
                suffix: String) {
        let dest = destURL(suffix)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            message = "导出器创建失败"
            return
        }
        session.outputURL = dest
        session.outputFileType = .mp4
        session.videoComposition = videoComposition
        working = true
        Task {
            await session.export()
            working = false
            if session.status == .completed {
                message = "已保存「\(dest.lastPathComponent)」到 Shu 文件"
                notifyFilesChanged()
            } else {
                message = "处理失败：\(session.error?.localizedDescription ?? "未知错误")"
            }
        }
    }

    func makeComposition(includeAudio: Bool = true) async -> (AVMutableComposition, AVAsset, CMTime)? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let composition = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: duration)
        if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first,
           let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? compVideo.insertTimeRange(range, of: videoTrack, at: .zero)
            if let transform = try? await videoTrack.load(.preferredTransform) {
                compVideo.preferredTransform = transform
            }
        }
        if includeAudio,
           let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first,
           let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? compAudio.insertTimeRange(range, of: audioTrack, at: .zero)
        }
        return (composition, asset, duration)
    }

    func merge() {
        DocPicker.present(types: [.movie], multiple: true) { urls in
            guard !urls.isEmpty else { return }
            working = true
            Task {
                let composition = AVMutableComposition()
                guard let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    working = false
                    message = "合并失败"
                    return
                }
                let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                var cursor = CMTime.zero
                for file in [url] + urls {
                    let asset = AVURLAsset(url: file)
                    guard let duration = try? await asset.load(.duration) else { continue }
                    let range = CMTimeRange(start: .zero, duration: duration)
                    if let track = try? await asset.loadTracks(withMediaType: .video).first {
                        try? compVideo.insertTimeRange(range, of: track, at: cursor)
                    }
                    if let track = try? await asset.loadTracks(withMediaType: .audio).first {
                        try? compAudio?.insertTimeRange(range, of: track, at: cursor)
                    }
                    cursor = cursor + duration
                }
                working = false
                export(composition, suffix: "合并")
            }
        }
    }

    func changeSpeed() {
        let rate = min(max(speed, 0.1), 8)
        Task {
            guard let (composition, _, duration) = await makeComposition() else {
                message = "视频读不了"
                return
            }
            let scaled = CMTimeMultiplyByFloat64(duration, multiplier: 1.0 / rate)
            composition.scaleTimeRange(CMTimeRange(start: .zero, duration: duration), toDuration: scaled)
            export(composition, suffix: "\(rate)x")
        }
    }

    func changeFPS() {
        let target = min(max(fps, 1), 120)
        Task {
            guard let (composition, asset, _) = await makeComposition(),
                  let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let size = try? await track.load(.naturalSize) else {
                message = "视频读不了"
                return
            }
            let videoComposition = AVMutableVideoComposition()
            videoComposition.renderSize = size
            videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(target))
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
            if let compTrack = composition.tracks(withMediaType: .video).first {
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: compTrack)
                instruction.layerInstructions = [layer]
            }
            videoComposition.instructions = [instruction]
            export(composition, videoComposition: videoComposition, suffix: "\(Int(target))fps")
        }
    }

    func rotate() {
        Task {
            guard let (composition, asset, _) = await makeComposition(),
                  let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let size = try? await track.load(.naturalSize),
                  let transform = try? await track.load(.preferredTransform) else {
                message = "视频读不了"
                return
            }
            let rotated = transform.concatenating(CGAffineTransform(rotationAngle: .pi / 2))
            let renderSize = CGSize(width: size.height, height: size.width)
            let videoComposition = AVMutableVideoComposition()
            videoComposition.renderSize = renderSize
            videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
            if let compTrack = composition.tracks(withMediaType: .video).first {
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: compTrack)
                let fixed = rotated.concatenating(CGAffineTransform(translationX: renderSize.width, y: 0))
                layer.setTransform(fixed, at: .zero)
                instruction.layerInstructions = [layer]
            }
            videoComposition.instructions = [instruction]
            export(composition, videoComposition: videoComposition, suffix: "旋转")
        }
    }

    func mute() {
        Task {
            guard let (composition, _, _) = await makeComposition(includeAudio: false) else {
                message = "视频读不了"
                return
            }
            export(composition, suffix: "无声")
        }
    }

    func frames() {
        working = true
        Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let duration = (try? await asset.load(.duration)) ?? .zero
            let seconds = max(Int(duration.seconds), 1)
            let folder = FileStore.uniqueURL(in: FileStore.documents, name: baseName + "-图片")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var saved = 0
            for second in 0..<seconds {
                let time = CMTime(seconds: Double(second), preferredTimescale: 600)
                if let cg = try? generator.copyCGImage(at: time, actualTime: nil),
                   let data = UIImage(cgImage: cg).pngData() {
                    let dest = folder.appendingPathComponent("\(baseName)-\(second + 1).png")
                    if (try? data.write(to: dest)) != nil { saved += 1 }
                }
            }
            await MainActor.run {
                working = false
                message = "已提取 \(saved) 张图片，保存在「\(folder.lastPathComponent)」文件夹"
                notifyFilesChanged()
            }
        }
    }

    // 倒放：抽帧逆序写回，无声音
    func reverse() {
        working = true
        Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
            let duration = (try? await asset.load(.duration)) ?? .zero
            let total = duration.seconds
            let fpsValue = 15.0
            let frameCount = min(Int(total * fpsValue), 900)
            var images: [CGImage] = []
            for index in 0..<frameCount {
                let time = CMTime(seconds: Double(index) / fpsValue, preferredTimescale: 600)
                if let cg = try? generator.copyCGImage(at: time, actualTime: nil) {
                    images.append(cg)
                }
            }
            guard let first = images.first else {
                await MainActor.run {
                    working = false
                    message = "倒放失败，抽不到帧"
                }
                return
            }
            let dest = FileStore.uniqueURL(in: FileStore.documents, name: "\(baseName)-倒放.mp4")
            let size = CGSize(width: first.width, height: first.height)
            var errorText: String?
            do {
                let writer = try AVAssetWriter(outputURL: dest, fileType: .mp4)
                let settings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: size.width,
                    AVVideoHeightKey: size.height
                ]
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                input.expectsMediaDataInRealTime = false
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                    assetWriterInput: input,
                    sourcePixelBufferAttributes: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                        kCVPixelBufferWidthKey as String: size.width,
                        kCVPixelBufferHeightKey as String: size.height
                    ])
                writer.add(input)
                writer.startWriting()
                writer.startSession(atSourceTime: .zero)
                for (index, cg) in images.reversed().enumerated() {
                    while !input.isReadyForMoreMediaData {
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                    var buffer: CVPixelBuffer?
                    CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height),
                                        kCVPixelFormatType_32ARGB, nil, &buffer)
                    if let buffer {
                        CVPixelBufferLockBaseAddress(buffer, [])
                        let context = CGContext(
                            data: CVPixelBufferGetBaseAddress(buffer),
                            width: Int(size.width), height: Int(size.height),
                            bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
                        context?.draw(cg, in: CGRect(origin: .zero, size: size))
                        CVPixelBufferUnlockBaseAddress(buffer, [])
                        let time = CMTime(seconds: Double(index) / fpsValue, preferredTimescale: 600)
                        adaptor.append(buffer, withPresentationTime: time)
                    }
                }
                input.markAsFinished()
                await writer.finishWriting()
                if writer.status != .completed {
                    errorText = writer.error?.localizedDescription ?? "写入失败"
                }
            } catch {
                errorText = error.localizedDescription
            }
            await MainActor.run {
                working = false
                if let errorText {
                    message = "倒放失败：\(errorText)"
                } else {
                    message = "已保存「\(dest.lastPathComponent)」到 Shu 文件，倒放版没有声音"
                    notifyFilesChanged()
                }
            }
        }
    }
}
