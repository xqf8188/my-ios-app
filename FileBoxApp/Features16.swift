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

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerLayerView(player: model.player, gravity: model.gravity, aspect: model.aspectRatio)
                .ignoresSafeArea()
                .onTapGesture { withAnimation { showControls.toggle() } }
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
                            Button { } label: {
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
                    if !locked {
                        HStack {
                            Button { locked.toggle() } label: { Image(systemName: locked ? "lock.fill" : "lock.open").font(.title3).foregroundStyle(.white).padding(14).background(.black.opacity(0.4), in: Circle()) }
                            Spacer()
                            Button { model.seek(by: -10) } label: {
                                Image(systemName: "gobackward.10").font(.largeTitle).foregroundStyle(.white)
                                    .padding(12).background(.black.opacity(0.35), in: Circle())
                            }
                            Button { model.togglePlay() } label: {
                                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 36)).foregroundStyle(.white)
                                    .padding(22).background(.black.opacity(0.45), in: Circle())
                            }
                            Button { model.seek(by: 10) } label: {
                                Image(systemName: "goforward.10").font(.largeTitle).foregroundStyle(.white)
                                    .padding(12).background(.black.opacity(0.35), in: Circle())
                            }
                            Spacer()
                            Button { model.screenshot { shotMessage = $0 } } label: { Image(systemName: "camera").font(.title3).foregroundStyle(.white).padding(14).background(.black.opacity(0.4), in: Circle()) }
                        }
                        Spacer()
                        VStack(spacing: 6) {
                            if !model.resolutionText.isEmpty {
                                Text(model.resolutionText)
                                    .font(.footnote).foregroundStyle(.white.opacity(0.9))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            HStack(spacing: 10) {
                                Text(model.timeText(model.currentTime)).font(.caption).foregroundStyle(.white)
                                Slider(value: Binding(get: { model.currentTime },
                                                      set: { model.seek(to: $0) }),
                                       in: 0...max(model.duration, 1))
                                Text("-" + model.timeText(max(model.duration - model.currentTime, 0)))
                                    .font(.caption).foregroundStyle(.white)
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
                                Button {
                                    model.gravity = model.gravity == .resizeAspectFill ? .resizeAspect : .resizeAspectFill
                                    model.aspectRatio = nil
                                } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.title3).foregroundStyle(.white).padding(10)
                                }
                                Button { } label: {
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
                .padding(.horizontal, 16).padding(.top, 56)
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

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.playerLayer.player = player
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
    private var asset: AVURLAsset?
    private var videoURL: URL?
    @Published var audioDelay: Double = 0
    @Published var microDVDFPS: Double = 23.976
    @Published var aiLanguage = "zh-CN"
    @Published var aiWorking = false
    @Published var aiMessage = ""
    @Published var resolutionText = ""

    var currentSubtitle: String? {
        externalSubtitles.first { currentTime >= $0.0 && currentTime <= $0.1 }?.2
    }

    func load(_ url: URL) {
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
        player.play()
        player.rate = rate
        isPlaying = true
    }

    func stop() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }

    func togglePlay() {
        if isPlaying { player.pause() } else { player.play(); player.rate = rate }
        isPlaying.toggle()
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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Label("播放", systemImage: "gauge").tag(0)
                    Label("字幕", systemImage: "captions.bubble").tag(1)
                    Label("音轨", systemImage: "waveform").tag(2)
                    Label("颜色", systemImage: "sun.max").tag(3)
                }
                .pickerStyle(.segmented)
                .padding()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch tab {
                        case 0: playTab
                        case 1: subtitleTab
                        case 2: audioTab
                        default: colorTab
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .background(Color.black.opacity(0.92).ignoresSafeArea())
            .preferredColorScheme(.dark)
            .navigationTitle("视频设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                }
            }
            .sheet(isPresented: $showSubtitlePicker) {
                SubtitleFilePicker { url in
                    model.loadExternalSubtitle(url)
                    showSubtitlePicker = false
                }
            }
        }
    }

    var playTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("速度  \(model.rate, specifier: "%.2f")×").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 3.0], id: \.self) { rate in
                    Button("\(rate, specifier: "%g")×") { model.setRate(Float(rate)) }
                        .buttonStyle(.bordered)
                        .tint(model.rate == Float(rate) ? .blue : .gray)
                }
            }
            Slider(value: Binding(get: { Double(model.rate) },
                                  set: { model.setRate(Float($0)) }), in: 0.25...3)
            Text("长宽比").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 10) {
                Button("适应屏幕") { model.gravity = .resizeAspect; model.aspectRatio = nil }
                    .buttonStyle(.bordered)
                Button("裁剪填充") { model.gravity = .resizeAspectFill; model.aspectRatio = nil }
                    .buttonStyle(.bordered)
                Button("拉伸填充") { model.gravity = .resize; model.aspectRatio = nil }
                    .buttonStyle(.bordered)
            }
            aspectGrid
        }
    }

    var aspectGrid: some View {
        let ratios: [(String, Double)] = [("4:3", 1.333), ("5:4", 1.25), ("16:9", 1.778),
                                          ("16:10", 1.6), ("18:9", 2.0), ("21:9", 2.333),
                                          ("2.39:1", 2.39)]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
            ForEach(ratios, id: \.0) { item in
                Button(item.0) {
                    model.gravity = .resizeAspectFill
                    model.aspectRatio = CGFloat(item.1)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    var subtitleTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("字幕").font(.headline)
            if model.subtitleOptions.isEmpty {
                Text("无字幕轨道").foregroundStyle(.secondary)
            }
            Button {
                model.selectSubtitle(nil)
            } label: {
                HStack { Text("关闭"); Spacer()
                    if model.selectedSubtitle == "关闭" { Image(systemName: "checkmark") } }
            }
            ForEach(model.subtitleOptions, id: \.displayName) { option in
                Button { model.selectSubtitle(option) } label: {
                    HStack { Text(option.displayName); Spacer()
                        if model.selectedSubtitle == option.displayName { Image(systemName: "checkmark") } }
                }
            }
            Divider()
            Text("外挂字幕").font(.headline)
            Button { showSubtitlePicker = true } label: {
                Label("选择字幕文件（Shu 里已导入的 srt）", systemImage: "doc.badge.plus")
            }
            Divider()
            Text("AI").font(.headline)
            Picker("AI 字幕语言", selection: $model.aiLanguage) {
                Text("中文").tag("zh-CN")
                Text("English").tag("en-US")
            }
            Button { model.generateAISubtitles() } label: {
                Label(model.aiWorking ? "生成中…" : "生成实时字幕", systemImage: "sparkles")
            }
            .disabled(model.aiWorking)
            if !model.aiMessage.isEmpty {
                Text(model.aiMessage).font(.footnote).foregroundStyle(.secondary)
            }
            Picker("MicroDVD 帧率", selection: $model.microDVDFPS) {
                Text("自动 23.976").tag(23.976)
                Text("25").tag(25.0)
                Text("29.97").tag(29.97)
                Text("30").tag(30.0)
            }
            if !model.externalSubtitles.isEmpty {
                Text("已加载 \(model.externalSubtitles.count) 条字幕：\(model.selectedSubtitle)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    var audioTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("音轨").font(.headline)
            if model.audioOptions.isEmpty {
                Text("只有 1 条音轨").foregroundStyle(.secondary)
            }
            ForEach(model.audioOptions, id: \.displayName) { option in
                Button { model.selectAudio(option) } label: {
                    HStack { Text(option.displayName); Spacer()
                        if model.selectedAudio == option.displayName { Image(systemName: "checkmark") } }
                }
            }
            Divider()
            Text("音频延迟").font(.headline)
            HStack(spacing: 12) {
                Button("- 0.5s") { model.audioDelay -= 0.5; model.applyAudioDelay() }
                    .buttonStyle(.bordered)
                Text("\(model.audioDelay >= 0 ? "+" : "")\(model.audioDelay, specifier: "%.1f")s")
                Button("+ 0.5s") { model.audioDelay += 0.5; model.applyAudioDelay() }
                    .buttonStyle(.bordered)
                Button("重置") { model.audioDelay = 0; model.applyAudioDelay() }
                    .buttonStyle(.bordered)
            }
            Text("负值让音频提前播放，正值让音频延后播放。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    var colorTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("色彩均衡器").font(.headline)
                Spacer()
                Button("重置") {
                    model.brightness = 0; model.contrast = 1; model.saturation = 1
                    model.hue = 0; model.gamma = 1
                    model.applyColor()
                }
            }
            colorSlider("亮度", value: $model.brightness, range: -0.5...0.5)
            colorSlider("对比", value: $model.contrast, range: 0.5...1.5)
            colorSlider("饱和度", value: $model.saturation, range: 0...2)
            colorSlider("色调", value: $model.hue, range: -180...180)
            colorSlider("伽马", value: $model.gamma, range: 0.5...2)
        }
    }

    func colorSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(title); Spacer(); Text("\(value.wrappedValue, specifier: "%.1f")").foregroundStyle(.secondary) }
            Slider(value: value, in: range) { editing in
                if !editing { model.applyColor() }
            }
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
