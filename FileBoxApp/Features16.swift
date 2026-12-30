import SwiftUI
import AVFoundation
import AVKit
import CoreImage
import Speech
import AVKit

// MARK: - 视频播放（照截图格式：速度/长宽比/字幕/音轨/颜色）

struct ShuVideoPlayerView: View {
    let url: URL
    @StateObject private var model = VideoPlayerModel()
    @State private var showSettings = false
    @State private var tab = 0
    @State private var locked = false
    @State private var showControls = true
    @Environment(\.dismiss) private var dismissPlayer
    @State private var shotMessage = ""
    @State private var videoScale: CGFloat = 1
    @State private var lastVideoScale: CGFloat = 1
    @State private var videoOffset: CGSize = .zero
    @State private var lastVideoOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                let rotated = model.rotationSteps % 2 != 0
                PlayerLayerView(player: model.player, gravity: model.gravity, aspect: model.aspectRatio,
                                onLayer: { model.playerLayerRef = $0 })
                    .frame(width: rotated ? geo.size.height : geo.size.width,
                           height: rotated ? geo.size.width : geo.size.height)
                    .scaleEffect(videoScale)
                    .rotationEffect(.degrees(Double(model.rotationSteps * 90)))
                    .offset(videoOffset)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .ignoresSafeArea()
            .onTapGesture { withAnimation { showControls.toggle() } }
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        videoScale = min(max(lastVideoScale * pow(value.magnification, 1.4), 0.5), 4)
                    }
                    .onEnded { _ in
                        lastVideoScale = videoScale
                        if videoScale <= 1 {
                            withAnimation { videoOffset = .zero }
                            lastVideoOffset = .zero
                        }
                    }
            )
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard videoScale > 1 else { return }
                        let maxX = (videoScale - 1) * UIScreen.main.bounds.width / 2
                        let maxY = (videoScale - 1) * UIScreen.main.bounds.height / 2
                        videoOffset = CGSize(
                            width: min(max(lastVideoOffset.width + value.translation.width, -maxX), maxX),
                            height: min(max(lastVideoOffset.height + value.translation.height, -maxY), maxY))
                    }
                    .onEnded { _ in lastVideoOffset = videoOffset }
            )
            if let text = model.currentSubtitle, !text.isEmpty {
                VStack {
                    Spacer()
                    Text(text)
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.bottom, 110)
                }
                .allowsHitTesting(false)
            }
            if showControls || locked {
                VStack {
                    HStack {
                        Button { dismissPlayer() } label: {
                            Image(systemName: "chevron.down").font(.title3).foregroundStyle(.white)
                                .padding(10).background(.black.opacity(0.45), in: Circle())
                        }
                        Text(url.lastPathComponent).font(.headline).foregroundStyle(.white)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if !locked {
                            Button { model.togglePiP { shotMessage = $0 } } label: {
                                Image(systemName: "pip.enter").font(.title3).foregroundStyle(.white)
                                    .padding(10)
                            }
                            Button { tab = 1; showSettings = true } label: {
                                Image(systemName: "captions.bubble").font(.title3).foregroundStyle(.white)
                                    .padding(10)
                            }
                            Button { showSettings = true } label: {
                                Image(systemName: "slider.horizontal.3").font(.title3).foregroundStyle(.white)
                                    .padding(10)
                            }
                        }
                    }
                    Spacer()
                    if locked {
                        HStack {
                            Button { locked.toggle() } label: {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 20)).foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                                    .background(.black.opacity(0.45), in: Circle())
                            }
                            Spacer()
                        }
                        .padding(.bottom, 18)
                    } else {
                        // 播放控制条照图：一整块毛玻璃圆角条，上排时间+进度+总时长，
                        // 下排 7 个白色描边图标键，按键功能不变。
                        VStack(spacing: 14) {
                            HStack(spacing: 14) {
                                Text(model.timeText(model.currentTime))
                                    .font(.system(size: 17)).foregroundStyle(.white)
                                    .monospacedDigit()
                                Slider(value: Binding(get: { model.currentTime },
                                                      set: { model.seek(to: $0) }),
                                       in: 0...max(model.duration, 1))
                                    .tint(.white)
                                Text(model.timeText(model.duration))
                                    .font(.system(size: 17)).foregroundStyle(.white)
                                    .monospacedDigit()
                            }
                            HStack {
                                Button { model.screenshot { shotMessage = $0 } } label: {
                                    Image(systemName: "camera")
                                        .font(.system(size: 26)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                }
                                Button { locked.toggle() } label: {
                                    Image(systemName: "record.circle")
                                        .font(.system(size: 26)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                }
                                Button { model.seek(by: -10) } label: {
                                    Image(systemName: "gobackward.10")
                                        .font(.system(size: 30)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                }
                                Button { model.togglePlay() } label: {
                                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 36)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                }
                                Button { model.seek(by: 10) } label: {
                                    Image(systemName: "goforward.10")
                                        .font(.system(size: 30)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                }
                                Button { model.togglePiP { shotMessage = $0 } } label: {
                                    Image(systemName: "pip.enter")
                                        .font(.system(size: 26)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                }
                                Button {
                                    model.gravity = model.gravity == .resizeAspectFill ? .resizeAspect : .resizeAspectFill
                                    model.aspectRatio = nil
                                } label: {
                                    Image(systemName: "rectangle.inset.filled")
                                        .font(.system(size: 24)).foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                }
                            }
                        }
                        .padding(.horizontal, 22).padding(.vertical, 18)
                        .background(.ultraThinMaterial.opacity(0.85),
                                    in: RoundedRectangle(cornerRadius: 28))
                        .overlay(RoundedRectangle(cornerRadius: 28)
                            .stroke(.white.opacity(0.25), lineWidth: 1))
                        .padding(.bottom, 14)
                        VStack(spacing: 6) {
                            if !model.resolutionText.isEmpty {
                                Text(model.resolutionText)
                                    .font(.footnote).foregroundStyle(.white.opacity(0.9))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            HStack {
                                Menu {
                                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0], id: \.self) { rate in
                                        Button("\(rate, specifier: "%g")×") { model.setRate(Float(rate)) }
                                    }
                                } label: {
                                    Text("\(model.rate, specifier: "%g")×")
                                        .font(.headline).foregroundStyle(.white)
                                        .padding(.horizontal, 18).padding(.vertical, 8)
                                        .background(.white.opacity(0.18), in: Capsule())
                                        .overlay(Capsule().stroke(.white.opacity(0.35)))
                                }
                                Spacer()
                                Button { withAnimation { model.rotate() } } label: {
                                    Image(systemName: "rectangle.portrait.rotate")
                                        .font(.title3).foregroundStyle(.white).padding(10)
                                }
                                AirPlayButton()
                                    .frame(width: 44, height: 44)
                            }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 20)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 6)
            }
        }
        .alert("提示", isPresented: Binding(get: { !shotMessage.isEmpty },
                                           set: { if !$0 { shotMessage = "" } })) {
            Button("好", role: .cancel) { shotMessage = "" }
        } message: { Text(shotMessage) }
        .onAppear { model.load(url) }
        .onDisappear { model.stop() }
        .sheet(isPresented: $showSettings) {
            VideoSettingsView(model: model, tab: $tab)
                .presentationDetents([.medium, .large])
        }
    }
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let gravity: AVLayerVideoGravity
    let aspect: CGFloat?
    var onLayer: ((AVPlayerLayer) -> Void)? = nil

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.playerLayer.player = player
        onLayer?(view.playerLayer)
        return view
    }
    func updateUIView(_ view: PlayerUIView, context: Context) {
        view.playerLayer.videoGravity = gravity
        view.aspect = aspect
        view.setNeedsLayout()
    }
}

final class PlayerUIView: UIView {
    let playerLayer = AVPlayerLayer()
    var aspect: CGFloat?
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        if let aspect, aspect > 0 {
            var w = bounds.width
            var h = w / aspect
            if h > bounds.height { h = bounds.height; w = h * aspect }
            playerLayer.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2,
                                       width: w, height: h)
        } else {
            playerLayer.frame = bounds
        }
    }
}

@MainActor
final class VideoPlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Float = 1
    @Published var gravity: AVLayerVideoGravity = .resizeAspectFill
    @Published var aspectRatio: CGFloat?
    @Published var subtitleOptions: [AVMediaSelectionOption] = []
    @Published var audioOptions: [AVMediaSelectionOption] = []
    @Published var selectedSubtitle: String = "关闭"
    @Published var selectedAudio: String = ""
    @Published var externalSubtitles: [(Double, Double, String)] = []
    @Published var brightness: Double = 0
    @Published var contrast: Double = 1
    @Published var saturation: Double = 1
    @Published var hue: Double = 0
    @Published var gamma: Double = 1
    private var observer: Any?
    private var endObserver: NSObjectProtocol?
    private var asset: AVURLAsset?
    private var videoURL: URL?
    @Published var audioDelay: Double = 0
    @Published var microDVDFPS: Double = 23.976
    @Published var aiLanguage = "zh-CN"
    @Published var aiWorking = false
    @Published var aiMessage = ""
    @Published var resolutionText = ""
    @Published var rotationSteps = 0
    var playerLayerRef: AVPlayerLayer?
    private var pipController: AVPictureInPictureController?

    func rotate() { rotationSteps = (rotationSteps + 1) % 4 }

    func togglePiP(_ message: @escaping (String) -> Void) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            message("这台设备不支持画中画")
            return
        }
        if pipController == nil, let layer = playerLayerRef {
            pipController = AVPictureInPictureController(playerLayer: layer)
        }
        guard let pip = pipController else {
            message("画中画还没准备好，稍后再点")
            return
        }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        } else {
            message("画中画暂时开不了，先播放视频再点")
        }
    }

    var currentSubtitle: String? {
        externalSubtitles.first { currentTime >= $0.0 && currentTime <= $0.1 }?.2
    }

    func load(_ url: URL) {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let asset = AVURLAsset(url: url)
        self.asset = asset
        self.videoURL = url
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        Task {
            if let d = try? await asset.load(.duration) { duration = d.seconds }
            if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
                subtitleOptions = group.options
            }
            if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
                audioOptions = group.options
                selectedAudio = group.defaultOption?.displayName ?? group.options.first?.displayName ?? ""
            }
        }
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in self?.currentTime = time.seconds }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.currentTime = self?.duration ?? 0
            }
        }
        player.play()
        player.rate = rate
        isPlaying = true
    }

    func stop() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if duration > 0, currentTime >= duration - 0.2 {
                player.seek(to: .zero)
                currentTime = 0
            }
            player.play(); player.rate = rate
            isPlaying = true
        }
    }

    func seek(by seconds: Double) { seek(to: currentTime + seconds) }
    func seek(to seconds: Double) {
        let target = min(max(seconds, 0), max(duration, 0))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        currentTime = target
    }

    func setRate(_ value: Float) {
        rate = value
        if isPlaying { player.rate = value }
    }

    func timeText(_ seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    func selectSubtitle(_ option: AVMediaSelectionOption?) {
        guard let item = player.currentItem, let asset else { return }
        Task {
            if let group = try? await asset.loadMediaSelectionGroup(for: .legible) {
                item.select(option, in: group)
            }
        }
        selectedSubtitle = option?.displayName ?? "关闭"
        if option != nil { externalSubtitles = [] }
    }

    func selectAudio(_ option: AVMediaSelectionOption) {
        guard let item = player.currentItem, let asset else { return }
        Task {
            if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
                item.select(option, in: group)
            }
        }
        selectedAudio = option.displayName
    }

    func loadExternalSubtitle(_ url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8)
                ?? String(contentsOf: url, encoding: .init(rawValue: 0x80000632)) else { return }
        if url.pathExtension.lowercased() == "sub" {
            externalSubtitles = Self.parseMicroDVD(text, fps: microDVDFPS)
        } else {
            externalSubtitles = Self.parseSRT(text)
        }
        selectedSubtitle = url.lastPathComponent
    }

    static func parseSRT(_ text: String) -> [(Double, Double, String)] {
        var result: [(Double, Double, String)] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
            guard let timeLine = lines.first(where: { $0.contains("-->") }) else { continue }
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = parseTime(parts[0]), let end = parseTime(parts[1]) else { continue }
            let body = lines.filter { $0 != timeLine && Int($0.trimmingCharacters(in: .whitespaces)) == nil }
                .joined(separator: "\n")
            if !body.isEmpty { result.append((start, end, body)) }
        }
        return result
    }

    static func parseMicroDVD(_ text: String, fps: Double) -> [(Double, Double, String)] {
        var result: [(Double, Double, String)] = []
        for line in text.components(separatedBy: "\n") {
            let parts = line.components(separatedBy: "}")
            guard parts.count >= 3,
                  let start = Double(parts[0].replacingOccurrences(of: "{", with: "")),
                  let end = Double(parts[1].replacingOccurrences(of: "{", with: "")) else { continue }
            let body = parts[2...].joined(separator: "}")
                .replacingOccurrences(of: "|", with: "\n")
            result.append((start / fps, end / fps, body))
        }
        return result
    }

    static func parseTime(_ raw: String) -> Double? {
        let t = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    func screenshot(done: @escaping (String) -> Void) {
        guard let asset else { done("截图失败"); return }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let time = CMTime(seconds: currentTime, preferredTimescale: 600)
        generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, _, _, _ in
            Task { @MainActor in
                guard let image, let data = UIImage(cgImage: image).pngData() else {
                    done("截图失败"); return
                }
                let dest = FileStore.uniqueURL(in: FileStore.documents,
                                               name: "视频截图-\(Int(Date().timeIntervalSince1970)).png")
                if (try? data.write(to: dest)) != nil {
                    notifyFilesChanged()
                    done("已保存截图「\(dest.lastPathComponent)」到 Shu 文件")
                } else { done("截图保存失败") }
            }
        }
    }

    // 音频延迟：重建合成，音频轨整体平移
    func applyAudioDelay() {
        guard let asset else { return }
        let time = currentTime
        Task {
            let composition = AVMutableComposition()
            guard let videoTrack = try? await asset.loadTracks(withMediaType: .video).first,
                  let compVideo = composition.addMutableTrack(withMediaType: .video,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid),
                  let duration = try? await asset.load(.duration) else { return }
            try? compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                           of: videoTrack, at: .zero)
            compVideo.preferredTransform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            if let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first,
               let compAudio = composition.addMutableTrack(withMediaType: .audio,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid) {
                let start = CMTime(seconds: max(audioDelay, 0), preferredTimescale: 600)
                let trim = CMTime(seconds: max(-audioDelay, 0), preferredTimescale: 600)
                let range = CMTimeRange(start: trim,
                                        duration: CMTimeSubtract(duration, trim))
                try? compAudio.insertTimeRange(range, of: audioTrack, at: start)
            }
            let item = AVPlayerItem(asset: composition)
            player.replaceCurrentItem(with: item)
            seek(to: time)
            if isPlaying { player.play(); player.rate = rate }
            applyColor()
        }
    }

    // AI 字幕：提取音频后用系统语音识别生成带时间字幕
    func generateAISubtitles() {
        guard let asset, !aiWorking else { return }
        aiWorking = true
        aiMessage = "正在生成 AI 字幕…"
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.aiWorking = false
                    self.aiMessage = "没有语音识别权限，去设置里打开后再试"
                    return
                }
                let temp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("shu-ai-audio-\(Int(Date().timeIntervalSince1970)).m4a")
                guard let export = AVAssetExportSession(asset: asset,
                                                        presetName: AVAssetExportPresetAppleM4A) else {
                    self.aiWorking = false; self.aiMessage = "音频提取失败"; return
                }
                export.outputURL = temp
                export.outputFileType = .m4a
                await export.export()
                guard export.status == .completed,
                      let recognizer = SFSpeechRecognizer(locale: Locale(identifier: self.aiLanguage)) else {
                    self.aiWorking = false; self.aiMessage = "音频提取失败"; return
                }
                let request = SFSpeechURLRecognitionRequest(url: temp)
                request.shouldReportPartialResults = false
                recognizer.recognitionTask(with: request) { [weak self] result, error in
                    Task { @MainActor in
                        guard let self else { return }
                        if let result, result.isFinal {
                            self.externalSubtitles = result.bestTranscription.segments.map {
                                ($0.timestamp, $0.timestamp + $0.duration, $0.substring)
                            }
                            self.selectedSubtitle = "AI 字幕"
                            self.aiMessage = "AI 字幕已生成 \(self.externalSubtitles.count) 条，播放时显示"
                            self.aiWorking = false
                        } else if error != nil {
                            self.aiMessage = "AI 字幕生成失败：\(error!.localizedDescription)"
                            self.aiWorking = false
                        }
                    }
                }
            }
        }
    }

    // 颜色：用视频合成滤镜实时应用
    func applyColor() {
        guard let item = player.currentItem, let asset else { return }
        if brightness == 0 && contrast == 1 && saturation == 1 && hue == 0 && gamma == 1 {
            item.videoComposition = nil
            return
        }
        let composition = AVMutableVideoComposition(asset: asset) { [brightness, contrast, saturation, hue, gamma] request in
            var image = request.sourceImage
            if let filter = CIFilter(name: "CIColorControls", parameters: [
                kCIInputImageKey: image,
                kCIInputBrightnessKey: brightness,
                kCIInputContrastKey: contrast,
                kCIInputSaturationKey: saturation]) {
                image = filter.outputImage ?? image
            }
            if hue != 0, let filter = CIFilter(name: "CIHueAdjust", parameters: [
                kCIInputImageKey: image, kCIInputAngleKey: hue * .pi / 180]) {
                image = filter.outputImage ?? image
            }
            if gamma != 1, let filter = CIFilter(name: "CIGammaAdjust", parameters: [
                kCIInputImageKey: image, "inputPower": gamma]) {
                image = filter.outputImage ?? image
            }
            request.finish(with: image.cropped(to: request.sourceImage.extent), context: nil)
        }
        item.videoComposition = composition
    }
}

struct VideoSettingsView: View {
    @ObservedObject var model: VideoPlayerModel
    @Binding var tab: Int
    @Environment(\.dismiss) private var dismiss
    @State private var showSubtitlePicker = false
    @State private var showAISettings = false
    @State private var aiOn = false

    private let card = Color.white.opacity(0.08)
    private let chip = Color.white.opacity(0.12)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    tabButton(0, "gauge.with.dots.needle.33percent", "播放")
                    tabButton(1, "captions.bubble", "字幕")
                    tabButton(2, "waveform", "音轨")
                    tabButton(3, "sun.max", "颜色")
                }
                .padding(5)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 22))
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
            }
            .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 14)
            Divider().background(Color.white.opacity(0.15))
            ScrollView {
                VStack(spacing: 16) {
                    switch tab {
                    case 0: playTab
                    case 1: subtitleTab
                    case 2: audioTab
                    default: colorTab
                    }
                }
                .padding(16)
            }
        }
        .background(Color(red: 0.09, green: 0.09, blue: 0.10).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSubtitlePicker) {
            SubtitleFilePicker { url in
                model.loadExternalSubtitle(url)
                showSubtitlePicker = false
            }
        }
        .confirmationDialog("AI 字幕设置", isPresented: $showAISettings) {
            Button("中文") { model.aiLanguage = "zh-CN" }
            Button("English") { model.aiLanguage = "en-US" }
            Button("取消", role: .cancel) {}
        } message: { Text("识别语言：\(model.aiLanguage == "zh-CN" ? "中文" : "English")") }
    }

    func tabButton(_ index: Int, _ icon: String, _ title: String) -> some View {
        Button { tab = index } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption.bold())
            }
            .foregroundStyle(tab == index ? .black : .white.opacity(0.75))
            .frame(maxWidth: .infinity).padding(.vertical, 9)
            .background(tab == index ? Color.white : Color.clear,
                        in: RoundedRectangle(cornerRadius: 17))
        }
    }

    func cardView<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) { content() }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(card, in: RoundedRectangle(cornerRadius: 24))
    }

    func header(_ icon: String, _ title: String) -> some View {
        Label(title, systemImage: icon).font(.title3.bold()).foregroundStyle(.white)
    }

    var playTab: some View {
        VStack(spacing: 16) {
            cardView {
                HStack {
                    header("gauge.with.dots.needle.33percent", "速度")
                    Spacer()
                    Text("\(model.rate, specifier: "%.2f")×")
                        .font(.subheadline.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(chip, in: Capsule())
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0], id: \.self) { rate in
                        Button { model.setRate(Float(rate)) } label: {
                            Text("\(rate, specifier: "%g")×")
                                .font(.headline)
                                .foregroundStyle(model.rate == Float(rate) ? .black : .white)
                                .frame(maxWidth: .infinity).padding(.vertical, 15)
                                .background(model.rate == Float(rate) ? Color.white : chip,
                                            in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                }
                HStack(spacing: 12) {
                    Image(systemName: "tortoise").foregroundStyle(.white.opacity(0.6))
                    Slider(value: Binding(get: { Double(model.rate) },
                                          set: { model.setRate(Float($0)) }), in: 0.25...3)
                        .tint(.white)
                    Image(systemName: "hare").foregroundStyle(.white.opacity(0.6))
                }
            }
            cardView {
                header("rectangle.on.rectangle", "长宽比")
                HStack(spacing: 10) {
                    modeButton("适应屏幕", "rectangle.inset.filled", selected: model.gravity == .resizeAspect && model.aspectRatio == nil) {
                        model.gravity = .resizeAspect; model.aspectRatio = nil
                    }
                    modeButton("裁剪填充", "arrow.up.left.and.arrow.down.right", selected: model.gravity == .resizeAspectFill && model.aspectRatio == nil) {
                        model.gravity = .resizeAspectFill; model.aspectRatio = nil
                    }
                    modeButton("拉伸填充", "arrow.left.and.right", selected: model.gravity == .resize && model.aspectRatio == nil) {
                        model.gravity = .resize; model.aspectRatio = nil
                    }
                }
                Divider().background(Color.white.opacity(0.15))
                aspectGrid
            }
        }
    }

    func modeButton(_ title: String, _ icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.subheadline.bold())
            }
            .foregroundStyle(selected ? .black : .white)
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .background(selected ? Color.white : chip, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    var aspectGrid: some View {
        let ratios: [(String, Double)] = [("4:3", 1.333), ("5:4", 1.25), ("16:9", 1.778),
                                          ("16:10", 1.6), ("18:9", 2.0), ("21:9", 2.333),
                                          ("2.39:1", 2.39)]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            ForEach(ratios, id: \.0) { item in
                Button {
                    model.gravity = .resizeAspectFill
                    model.aspectRatio = CGFloat(item.1)
                } label: {
                    VStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(model.aspectRatio == CGFloat(item.1) ? Color.black : Color.white.opacity(0.8), lineWidth: 2)
                            .frame(width: 38, height: 38 / CGFloat(item.1))
                        Text(item.0).font(.subheadline.bold())
                    }
                    .foregroundStyle(model.aspectRatio == CGFloat(item.1) ? .black : .white)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(model.aspectRatio == CGFloat(item.1) ? Color.white : chip,
                                in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    var subtitleTab: some View {
        VStack(spacing: 16) {
            cardView {
                header("captions.bubble", "字幕")
                if model.subtitleOptions.isEmpty {
                    Label("无字幕轨道", systemImage: "captions.bubble")
                        .foregroundStyle(.white.opacity(0.55))
                }
                ForEach(model.subtitleOptions, id: \.displayName) { option in
                    Button { model.selectSubtitle(option) } label: {
                        HStack {
                            Text(option.displayName).foregroundStyle(.white)
                            Spacer()
                            if model.selectedSubtitle == option.displayName {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.white)
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 15)
                        .background(chip, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                if !model.subtitleOptions.isEmpty {
                    Button { model.selectSubtitle(nil) } label: {
                        HStack {
                            Text("关闭").foregroundStyle(.white)
                            Spacer()
                            if model.selectedSubtitle == "关闭" {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.white)
                            }
                        }
                    }
                }
            }
            cardView {
                Label("AI", systemImage: "sparkles").font(.title3.bold()).foregroundStyle(.white)
                HStack {
                    Label("生成实时字幕", systemImage: "waveform.and.mic")
                        .foregroundStyle(.white)
                    Spacer()
                    Toggle("", isOn: Binding(get: { aiOn }, set: { on in
                        aiOn = on
                        if on { model.generateAISubtitles() }
                    }))
                    .labelsHidden().tint(.white)
                }
                if model.aiWorking {
                    Text("生成中…").font(.footnote).foregroundStyle(.white.opacity(0.6))
                }
                if !model.aiMessage.isEmpty {
                    Text(model.aiMessage).font(.footnote).foregroundStyle(.white.opacity(0.6))
                }
                Button { showAISettings = true } label: {
                    HStack {
                        Label("AI 字幕设置", systemImage: "gearshape").foregroundStyle(.white)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 16)
                    .background(chip, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            cardView {
                header("doc.badge.plus", "外挂字幕")
                Button { showSubtitlePicker = true } label: {
                    HStack {
                        Label("选择字幕文件", systemImage: "doc.badge.plus").foregroundStyle(.white)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 16)
                    .background(chip, in: RoundedRectangle(cornerRadius: 14))
                }
                if !model.externalSubtitles.isEmpty {
                    Text("已加载 \(model.externalSubtitles.count) 条字幕：\(model.selectedSubtitle)")
                        .font(.footnote).foregroundStyle(.white.opacity(0.6))
                }
                Divider().background(Color.white.opacity(0.15))
                Menu {
                    Button("自动") { model.microDVDFPS = 23.976 }
                    Button("23.976") { model.microDVDFPS = 23.976 }
                    Button("25") { model.microDVDFPS = 25 }
                    Button("29.97") { model.microDVDFPS = 29.97 }
                    Button("30") { model.microDVDFPS = 30 }
                } label: {
                    HStack {
                        Label("MicroDVD 帧率", systemImage: "clock.arrow.circlepath").foregroundStyle(.white)
                        Spacer()
                        Text(model.microDVDFPS == 23.976 ? "自动" : "\(model.microDVDFPS, specifier: "%g")")
                            .foregroundStyle(.white.opacity(0.6))
                        Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 16)
                    .background(chip, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    var audioTab: some View {
        cardView {
            header("waveform", "音轨")
            if model.audioOptions.isEmpty {
                HStack {
                    Text("音轨 1").font(.headline).foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.white)
                }
                .padding(.horizontal, 16).padding(.vertical, 16)
                .background(chip, in: RoundedRectangle(cornerRadius: 14))
            }
            ForEach(model.audioOptions, id: \.displayName) { option in
                Button { model.selectAudio(option) } label: {
                    HStack {
                        Text(option.displayName).font(.headline).foregroundStyle(.white)
                        Spacer()
                        if model.selectedAudio == option.displayName {
                            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 16)
                    .background(model.selectedAudio == option.displayName ? chip : Color.clear,
                                in: RoundedRectangle(cornerRadius: 14))
                }
            }
            Text("关闭").foregroundStyle(.white)
            Divider().background(Color.white.opacity(0.15))
            header("clock.arrow.circlepath", "音频延迟")
            HStack(spacing: 0) {
                Button { model.audioDelay -= 0.5; model.applyAudioDelay() } label: {
                    Text("− 0.5s").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                }
                Divider().frame(height: 26).background(Color.white.opacity(0.2))
                Button { model.audioDelay = 0; model.applyAudioDelay() } label: {
                    Text("\(model.audioDelay >= 0 ? "+" : "")\(model.audioDelay, specifier: "%.1f")s")
                        .font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                }
                Divider().frame(height: 26).background(Color.white.opacity(0.2))
                Button { model.audioDelay += 0.5; model.applyAudioDelay() } label: {
                    Text("+ 0.5s").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                }
            }
            .background(chip, in: RoundedRectangle(cornerRadius: 14))
            Text("负值让音频提前播放，正值让音频延后播放。仅对此文件生效并保存。")
                .font(.footnote).foregroundStyle(.white.opacity(0.55))
        }
    }

    var colorTab: some View {
        cardView {
            HStack {
                header("slider.horizontal.3", "色彩均衡器")
                Spacer()
                Button("重置") {
                    model.brightness = 0; model.contrast = 1; model.saturation = 1
                    model.hue = 0; model.gamma = 1
                    model.applyColor()
                }
                .font(.subheadline.bold()).foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(chip, in: Capsule())
            }
            colorSlider("亮度", "sun.max", value: Binding(get: { model.brightness + 1 },
                set: { model.brightness = $0 - 1 }), range: 0.5...1.5)
            colorSlider("对比", "circle.lefthalf.filled", value: $model.contrast, range: 0.5...1.5)
            colorSlider("饱和度", "drop", value: $model.saturation, range: 0...2)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("色调", systemImage: "paintpalette").foregroundStyle(.white)
                    Spacer()
                    Text("\(Int(model.hue))°").font(.subheadline.bold()).foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .background(chip, in: Capsule())
                }
                ZStack {
                    LinearGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(height: 6).clipShape(Capsule())
                    Slider(value: $model.hue, in: -180...180) { editing in
                        if !editing { model.applyColor() }
                    }
                    .tint(.clear)
                }
            }
            colorSlider("伽马", "chart.line.uptrend.xyaxis", value: $model.gamma, range: 0.5...2)
        }
    }

    func colorSlider(_ title: String, _ icon: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: icon).foregroundStyle(.white)
                Spacer()
                Text("\(value.wrappedValue, specifier: "%.1f")")
                    .font(.subheadline.bold()).foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .background(chip, in: Capsule())
            }
            Slider(value: value, in: range) { editing in
                if !editing { model.applyColor() }
            }
            .tint(.white)
        }
    }
}

struct SubtitleFilePicker: View {
    var onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    var files: [URL] {
        Categories.allFiles().filter { ["srt", "vtt", "ass", "sub"].contains($0.pathExtension.lowercased()) }
    }
    var body: some View {
        NavigationStack {
            List {
                if files.isEmpty {
                    Text("Shu 里还没有字幕文件，先导入 srt 字幕再来。").foregroundStyle(.secondary)
                }
                ForEach(files, id: \.path) { url in
                    Button(url.lastPathComponent) { onPick(url) }
                }
            }
            .navigationTitle("选字幕文件")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}
