import AVFoundation
import AVKit
import KSPlayer
import MediaPlayer
import SwiftUI

@main
struct KoyomiApp: App {
    init() {
        PlaybackEngine.configureGlobalDefaults()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

enum EnginePreference: String, CaseIterable, Identifiable {
    case automatic = "自動"
    case avPlayer = "AVPlayer 優先"
    case ffmpeg = "FFmpeg 優先"

    var id: String { rawValue }
}

enum PreferredEngine {
    case avPlayer
    case ffmpeg
}

struct TestSample: Identifiable, Hashable {
    let id: String
    let format: String
    let title: String
    let detail: String
    let url: URL
    let preferredEngine: PreferredEngine
    let isAudio: Bool

    static let all: [TestSample] = [
        TestSample(
            id: "mp4",
            format: "MP4",
            title: "Tears of Steel 1080p",
            detail: "Internet Archive · H.264 · 約 73 MB",
            url: URL(string: "https://archive.org/download/Tears-of-Steel/tears_of_steel_1080p.mp4")!,
            preferredEngine: .avPlayer,
            isAudio: false
        ),
        TestSample(
            id: "mkv",
            format: "MKV",
            title: "Tears of Steel 720p",
            detail: "Internet Archive · Matroska · 約 365 MB",
            url: URL(string: "https://archive.org/download/Tears-of-Steel/tears_of_steel_720p.mkv")!,
            preferredEngine: .ffmpeg,
            isAudio: false
        ),
        TestSample(
            id: "webm",
            format: "WebM",
            title: "Tears of Steel 1080p",
            detail: "Internet Archive · WebM · 約 545 MB",
            url: URL(string: "https://archive.org/download/Tears-of-Steel/tears_of_steel_1080p.webm")!,
            preferredEngine: .ffmpeg,
            isAudio: false
        ),
        TestSample(
            id: "flac",
            format: "FLAC",
            title: "Tears of Steel 立體聲配樂",
            detail: "Internet Archive · 24-bit FLAC · 約 80 MB",
            url: URL(string: "https://archive.org/download/Tears-of-Steel/tearsofsteel-stereo.flac")!,
            preferredEngine: .ffmpeg,
            isAudio: true
        ),
        TestSample(
            id: "ogg",
            format: "OGG",
            title: "Elephants Dream 立體聲配樂",
            detail: "Internet Archive · Ogg Vorbis · 約 8 MB",
            url: URL(string: "https://archive.org/download/ElephantsDream/ED-CM-St-16bit.ogg")!,
            preferredEngine: .ffmpeg,
            isAudio: true
        ),
    ]
}

final class KoyomiOptions: KSOptions {
    override init() {
        super.init()
        // KSPlayer 2.3.4 的 interlace detector 已知有整數溢出問題。
        // 關閉自動偵測及 idet filter；串流本身標示隔行時仍可由 yadif 處理。
        autoDeInterlace = false
        videoFilters.removeAll { $0 == "idet" || $0.hasPrefix("idet=") }
        preferredForwardBufferDuration = 3
        maxBufferDuration = 30
        isAccurateSeek = true
        isSeekedAutoPlay = true
        autoSelectEmbedSubtitle = true
        canStartPictureInPictureAutomaticallyFromInline = true
        userAgent = "Koyomi-Test/0.1"
    }

    override func filter(log: String) {
        // 不執行 2.3.4 的 interlace detector。
    }
}

enum PlaybackEngine {
    static func configureGlobalDefaults() {
        KSOptions.deInterlaceAddIdet = false
        KSOptions.canBackgroundPlay = true
        KSOptions.firstPlayerType = KSAVPlayer.self
        KSOptions.secondPlayerType = KSMEPlayer.self
    }

    static func configure(sample: TestSample, preference: EnginePreference) {
        configureGlobalDefaults()
        let useFFmpegFirst: Bool
        switch preference {
        case .automatic:
            useFFmpegFirst = sample.preferredEngine == .ffmpeg
        case .avPlayer:
            useFFmpegFirst = false
        case .ffmpeg:
            useFFmpegFirst = true
        }

        if useFFmpegFirst {
            KSOptions.firstPlayerType = KSMEPlayer.self
            KSOptions.secondPlayerType = KSAVPlayer.self
        } else {
            KSOptions.firstPlayerType = KSAVPlayer.self
            KSOptions.secondPlayerType = KSMEPlayer.self
        }
    }
}

struct ContentView: View {
    @State private var selectedSample = TestSample.all[0]
    @State private var enginePreference: EnginePreference = .automatic
    @State private var reloadToken = UUID()
    @State private var customURLText = ""
    @State private var customSample: TestSample?

    private var activeSample: TestSample { customSample ?? selectedSample }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    PlayerHost(sample: activeSample, enginePreference: enginePreference)
                        .id("\(activeSample.id)-\(enginePreference.rawValue)-\(reloadToken.uuidString)")

                    samplePicker
                    enginePicker
                    customURLSection
                    checklist
                }
                .padding()
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Koyomi 測試")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("播放核心測試")
                .font(.title2.bold())
            Text("KSPlayer 2.3.4 · iPhone／iPad · 最低 iOS 17")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("此版本只驗證播放核心，並非完整 Koyomi。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var samplePicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Internet Archive 樣本")
                .font(.headline)
            ForEach(TestSample.all) { sample in
                Button {
                    customSample = nil
                    selectedSample = sample
                    reloadToken = UUID()
                } label: {
                    HStack(spacing: 12) {
                        Text(sample.format)
                            .font(.caption.bold())
                            .frame(width: 52)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sample.title)
                                .foregroundStyle(.primary)
                            Text(sample.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if customSample == nil && selectedSample.id == sample.id {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
            }
        }
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private var enginePicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("播放引擎")
                .font(.headline)
            Picker("播放引擎", selection: $enginePreference) {
                ForEach(EnginePreference.allCases) { preference in
                    Text(preference.rawValue).tag(preference)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: enginePreference) { _, _ in
                reloadToken = UUID()
            }
            Text("自動模式：MP4 先用 AVPlayer；MKV、WebM、FLAC、OGG 先用 FFmpeg。首選引擎失敗時，KSPlayer 會嘗試另一引擎。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private var customURLSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("自訂網址")
                .font(.headline)
            TextField("貼上 Internet Archive 檔案網址", text: $customURLText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textFieldStyle(.roundedBorder)
            Button("載入自訂網址") {
                guard let url = URL(string: customURLText.trimmingCharacters(in: .whitespacesAndNewlines)),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
                let ext = url.pathExtension.uppercased()
                customSample = TestSample(
                    id: "custom-\(url.absoluteString)",
                    format: ext.isEmpty ? "自訂" : ext,
                    title: url.lastPathComponent.isEmpty ? "自訂媒體" : url.lastPathComponent,
                    detail: url.host ?? "自訂網址",
                    url: url,
                    preferredEngine: ["MP4", "MOV", "M4V", "MP3", "M4A", "AAC"].contains(ext) ? .avPlayer : .ffmpeg,
                    isAudio: ["MP3", "M4A", "AAC", "FLAC", "OGG", "WAV"].contains(ext)
                )
                reloadToken = UUID()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("實機測試清單")
                .font(.headline)
            Text("1. 逐一播放 MP4、MKV、WebM、FLAC、OGG，記錄引擎及錯誤。")
            Text("2. 測試暫停、續播、拖動進度、後退及前進 15 秒、播放速度。")
            Text("3. 開啟外掛測試字幕，確認畫面底部有字幕。")
            Text("4. 音樂播放時返回主畫面或鎖屏，確認聲音及控制中心。")
            Text("5. 影片播放時按子母畫面，確認可離開 app 繼續播放。")
            Text("6. 按 AirPlay 選擇裝置；FFmpeg 引擎如只有聲音，請記錄樣本及引擎。")
        }
        .font(.subheadline)
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct PlayerHost: View {
    let sample: TestSample
    let enginePreference: EnginePreference

    @StateObject private var coordinator = KSVideoPlayer.Coordinator()
    @State private var snapshot = PlaybackSnapshot()
    @State private var errorText: String?
    @State private var noticeText: String?
    @State private var seekValue: Double = 0
    @State private var isSeeking = false
    @State private var subtitleEnabled = false
    @State private var bundledSubtitleInfo: (any SubtitleInfo)?

    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    init(sample: TestSample, enginePreference: EnginePreference) {
        self.sample = sample
        self.enginePreference = enginePreference
        PlaybackEngine.configure(sample: sample, preference: enginePreference)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .bottom) {
                KSVideoPlayer(coordinator: coordinator, url: sample.url, options: KoyomiOptions())
                    .onStateChanged { layer, state in
                        snapshot.state = state.description
                        snapshot.engine = String(describing: type(of: layer.player))
                        if state == .readyToPlay {
                            errorText = nil
                            updateNowPlaying()
                        }
                    }
                    .onFinish { _, error in
                        if let error {
                            errorText = error.localizedDescription
                        }
                    }
                    .background(Color.black)

                if subtitleEnabled {
                    subtitleOverlay
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                }

                if sample.isAudio {
                    VStack(spacing: 8) {
                        Image(systemName: "music.note")
                            .font(.system(size: 44))
                        Text(sample.title)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.72))
                    .allowsHitTesting(false)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16))

            controls
            statusPanel
        }
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
        .onAppear {
            updateSnapshot()
            updateNowPlaying()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                installBundledSubtitle()
            }
        }
        .onDisappear {
            coordinator.playerLayer?.pause()
        }
        .onReceive(timer) { _ in
            updateSnapshot()
        }
    }

    private var subtitleOverlay: some View {
        let texts = coordinator.subtitleModel.parts.compactMap { $0.text?.string }
        return Group {
            if texts.isEmpty {
                Text("外掛測試字幕已開啟")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                        Text(text)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .shadow(color: .black, radius: 2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .allowsHitTesting(false)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack {
                Text(formatTime(snapshot.currentTime))
                    .font(.caption.monospacedDigit())
                Slider(
                    value: Binding(
                        get: { isSeeking ? seekValue : snapshot.currentTime },
                        set: { seekValue = $0 }
                    ),
                    in: 0...max(snapshot.duration, 1),
                    onEditingChanged: { editing in
                        if editing {
                            isSeeking = true
                            seekValue = snapshot.currentTime
                        } else {
                            coordinator.seek(time: seekValue)
                            isSeeking = false
                        }
                    }
                )
                .disabled(snapshot.duration <= 0)
                Text(formatTime(snapshot.duration))
                    .font(.caption.monospacedDigit())
            }

            HStack(spacing: 18) {
                Button {
                    coordinator.skip(interval: -15)
                } label: {
                    Image(systemName: "gobackward.15")
                }
                .accessibilityLabel("後退 15 秒")

                Button {
                    if coordinator.state.isPlaying {
                        coordinator.playerLayer?.pause()
                    } else {
                        coordinator.playerLayer?.play()
                    }
                    updateSnapshot()
                } label: {
                    Image(systemName: coordinator.state.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 42))
                }
                .accessibilityLabel(coordinator.state.isPlaying ? "暫停" : "播放")

                Button {
                    coordinator.skip(interval: 15)
                } label: {
                    Image(systemName: "goforward.15")
                }
                .accessibilityLabel("前進 15 秒")

                Spacer()

                Menu {
                    ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Button {
                            coordinator.playbackRate = rate
                            noticeText = "播放速度：\(rate.formatted()) 倍"
                        } label: {
                            if coordinator.playbackRate == rate {
                                Label("\(rate.formatted()) 倍", systemImage: "checkmark")
                            } else {
                                Text("\(rate.formatted()) 倍")
                            }
                        }
                    }
                } label: {
                    Label("\(coordinator.playbackRate.formatted()) 倍", systemImage: "speedometer")
                }

                Button {
                    toggleSubtitle()
                } label: {
                    Image(systemName: subtitleEnabled ? "captions.bubble.fill" : "captions.bubble")
                }
                .accessibilityLabel("外掛測試字幕")

                Button {
                    togglePictureInPicture()
                } label: {
                    Image(systemName: "rectangle.on.rectangle")
                }
                .accessibilityLabel("子母畫面")

                RoutePickerView()
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("AirPlay")
            }
            .font(.title3)
        }
    }

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("狀態")
                .font(.headline)
            statusRow("樣本", "\(sample.format) · \(sample.title)")
            statusRow("引擎", snapshot.engine)
            statusRow("播放狀態", snapshot.state)
            statusRow("緩衝", "\(snapshot.bufferingProgress)% · 可播至 \(formatTime(snapshot.playableTime))")
            statusRow("輸出裝置", snapshot.route)
            statusRow("音軌", snapshot.audioTracks)
            statusRow("視訊軌", snapshot.videoTracks)
            statusRow("字幕軌", snapshot.subtitleTracks)
            if let noticeText {
                Text(noticeText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let errorText {
                Text("錯誤：\(errorText)")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            Text(sample.url.absoluteString)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
                .font(.caption.bold())
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func installBundledSubtitle() {
        guard bundledSubtitleInfo == nil,
              let url = Bundle.main.url(forResource: "KoyomiTest", withExtension: "srt") else {
            if bundledSubtitleInfo == nil {
                noticeText = "找不到內置測試字幕檔。"
            }
            return
        }
        let dataSource = URLSubtitleDataSouce(urls: [url])
        coordinator.subtitleModel.addSubtitle(dataSouce: dataSource)
        bundledSubtitleInfo = dataSource.infos.first
    }

    private func toggleSubtitle() {
        installBundledSubtitle()
        subtitleEnabled.toggle()
        if subtitleEnabled {
            coordinator.subtitleModel.selectedSubtitleInfo = bundledSubtitleInfo
            noticeText = "外掛測試字幕已開啟；字幕每 10 秒更新一次。"
        } else {
            coordinator.subtitleModel.selectedSubtitleInfo = nil
            noticeText = "外掛測試字幕已關閉。"
        }
    }

    private func togglePictureInPicture() {
        guard let layer = coordinator.playerLayer else {
            noticeText = "播放器尚未準備好。"
            return
        }
        guard layer.player.pipController != nil else {
            noticeText = "目前引擎未提供子母畫面控制器。"
            return
        }
        layer.isPipActive.toggle()
        noticeText = layer.isPipActive ? "正在開啟子母畫面。" : "正在關閉子母畫面。"
    }

    private func updateSnapshot() {
        guard let layer = coordinator.playerLayer else {
            snapshot.route = currentRouteDescription()
            return
        }
        let player = layer.player
        snapshot.state = layer.state.description
        snapshot.engine = String(describing: type(of: player))
        snapshot.currentTime = max(0, player.currentPlaybackTime)
        snapshot.duration = max(0, player.duration)
        snapshot.playableTime = max(0, player.playableTime)
        snapshot.bufferingProgress = layer.bufferingProgress
        snapshot.route = currentRouteDescription()
        snapshot.audioTracks = trackDescription(player.tracks(mediaType: .audio))
        snapshot.videoTracks = trackDescription(player.tracks(mediaType: .video))
        snapshot.subtitleTracks = trackDescription(player.tracks(mediaType: .subtitle))
        if layer.state == .error && errorText == nil {
            errorText = "播放器進入錯誤狀態，請記錄樣本、引擎及上方狀態。"
        }
    }

    private func trackDescription(_ tracks: [MediaPlayerTrack]) -> String {
        if tracks.isEmpty { return "無" }
        return tracks.map { track in
            "\(track.isEnabled ? "使用中" : "未使用")：\(track.name.isEmpty ? "軌 \(track.trackID)" : track.name)"
        }.joined(separator: "；")
    }

    private func currentRouteDescription() -> String {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if outputs.isEmpty { return "未知" }
        return outputs.map { "\($0.portName)（\($0.portType.rawValue)）" }.joined(separator: "、")
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: sample.title,
            MPMediaItemPropertyArtist: "Koyomi 測試",
            MPMediaItemPropertyPlaybackDuration: snapshot.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.currentTime,
        ]
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

struct PlaybackSnapshot {
    var state = "initialized"
    var engine = "尚未建立"
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var playableTime: TimeInterval = 0
    var bufferingProgress = 0
    var route = "未知"
    var audioTracks = "尚未載入"
    var videoTracks = "尚未載入"
    var subtitleTracks = "尚未載入"
}


struct RoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .systemBlue
        view.activeTintColor = .systemBlue
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
