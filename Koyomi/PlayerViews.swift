import AVKit
import KSPlayer
import SwiftUI

// MARK: - 播放畫面（手勢層）

struct PlayerSurfaceView: View {
    @EnvironmentObject private var player: PlayerController
    @State private var originalBrightness: CGFloat?
    @State private var dragMode: DragMode?
    @State private var dragStartValue: CGFloat = 0
    @State private var dragStartTime: TimeInterval = 0

    private enum DragMode { case brightness, volume, seek }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.black
                if let url = player.sourceURL, let options = player.options {
                    KSVideoPlayer(coordinator: player.coordinator, url: url, options: options)
                        .onStateChanged { layer, state in
                            player.handleStateChanged(layer: layer, state: state)
                        }
                        .onFinish { _, error in
                            player.handleFinish(error: error)
                        }
                }
                if let track = player.currentTrack, !track.isVideo {
                    ZStack {
                        Color.black.opacity(0.35)
                        CoverImage(url: track.coverURL, fallbackURL: URL(string: "https://archive.org/services/img/\(track.identifier)"), size: player.isExpanded ? 180 : 44)
                            .shadow(radius: 12)
                    }
                    .allowsHitTesting(false)
                }
                if player.subtitlesEnabled {
                    subtitleOverlay
                        .padding(.horizontal, 12)
                        .padding(.bottom, player.isExpanded && player.controlsVisible ? 92 : 14)
                        .animation(.easeInOut(duration: 0.25), value: player.controlsVisible)
                }
                if player.isBuffering && player.isExpanded {
                    ProgressView()
                        .tint(.white)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
                if let hud = player.hudText, player.isExpanded {
                    VStack(spacing: 6) {
                        Image(systemName: player.hudSymbol).font(.title2)
                        Text(hud).font(.subheadline.bold().monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .environment(\.colorScheme, .dark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .modifier(SurfaceGestures(enabled: player.isExpanded && (player.currentTrack?.isVideo ?? false),
                                      tap: tapGestures(width: geometry.size.width),
                                      drag: dragGesture(size: geometry.size)))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius(size: geometry.size)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(player.currentTrack.map { "正在播放 \($0.title)" } ?? "播放器")
        .onChange(of: player.isExpanded) { _, expanded in
            if expanded {
                originalBrightness = UIScreen.main.brightness
            } else {
                restoreBrightness()
            }
        }
        .onDisappear { restoreBrightness() }
    }

    private func cornerRadius(size: CGSize) -> CGFloat {
        if !player.isExpanded { return 8 }
        // 橫向全屏不裁圓角，影片填滿畫面。
        return size.width > size.height ? 0 : 16
    }

    private func restoreBrightness() {
        if let originalBrightness {
            UIScreen.main.brightness = originalBrightness
            self.originalBrightness = nil
        }
    }

    /// 單擊顯示／隱藏控制；雙擊左退 10 秒、右進 10 秒、中間暫停／播放。
    private func tapGestures(width: CGFloat) -> some Gesture {
        let double = SpatialTapGesture(count: 2).onEnded { value in
            if value.location.x < width * 0.35 {
                player.doubleTapSkip(forward: false)
            } else if value.location.x > width * 0.65 {
                player.doubleTapSkip(forward: true)
            } else {
                player.togglePlayPause()
                player.showHUD(symbol: player.isPlaying ? "play.fill" : "pause.fill",
                               text: player.isPlaying ? "播放" : "暫停")
            }
        }
        let single = SpatialTapGesture(count: 1).onEnded { _ in
            withAnimation(.easeInOut(duration: 0.25)) {
                player.controlsVisible.toggle()
            }
        }
        return double.exclusively(before: single)
    }

    /// 左側上下滑亮度、右側上下滑音量、左右拖進度。
    private func dragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if dragMode == nil {
                    if abs(dx) > abs(dy) * 1.4 {
                        dragMode = .seek
                        dragStartTime = player.currentTime
                    } else if value.startLocation.x < size.width * 0.4 {
                        dragMode = .brightness
                        dragStartValue = UIScreen.main.brightness
                    } else if value.startLocation.x > size.width * 0.6 {
                        dragMode = .volume
                        dragStartValue = CGFloat(player.systemVolume)
                    } else {
                        dragMode = .seek
                        dragStartTime = player.currentTime
                    }
                }
                switch dragMode {
                case .brightness:
                    let next = min(max(dragStartValue - dy / max(size.height, 1), 0.02), 1)
                    UIScreen.main.brightness = next
                    player.showHUD(symbol: "sun.max.fill", text: "亮度 \(Int(next * 100))%")
                case .volume:
                    let next = min(max(dragStartValue - dy / max(size.height, 1), 0), 1)
                    player.setSystemVolume(Float(next))
                    player.showHUD(symbol: next == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   text: "音量 \(Int(next * 100))%")
                case .seek:
                    let duration = max(player.displayDuration, 1)
                    let delta = Double(dx / max(size.width, 1)) * min(duration, 600)
                    let target = min(max(dragStartTime + delta, 0), duration)
                    player.showHUD(symbol: delta >= 0 ? "goforward" : "gobackward",
                                   text: "\(Formatters.duration(target)) / \(Formatters.duration(duration))")
                case nil:
                    break
                }
            }
            .onEnded { value in
                if dragMode == .seek {
                    let duration = max(player.displayDuration, 1)
                    let delta = Double(value.translation.width / max(size.width, 1)) * min(duration, 600)
                    player.seek(to: dragStartTime + delta)
                }
                dragMode = nil
            }
    }

    private var subtitleOverlay: some View {
        let texts = player.coordinator.subtitleModel.parts.compactMap { $0.text?.string }
        return Group {
            if !texts.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                        Text(text)
                            .font(player.isExpanded ? .headline : .caption2)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .shadow(color: .black, radius: 2)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .allowsHitTesting(false)
    }
}

/// 只在全屏影片時掛手勢，避免迷你播放器誤觸。
private struct SurfaceGestures<Tap: Gesture, Drag: Gesture>: ViewModifier {
    var enabled: Bool
    var tap: Tap
    var drag: Drag
    func body(content: Content) -> some View {
        if enabled {
            content.gesture(tap).simultaneousGesture(drag)
        } else {
            content
        }
    }
}

// MARK: - OSD 資訊列

/// 十分細的長駐資訊：左上時間＋加載速度，右上進度＋電量。
/// 控制介面隱藏時仍顯示（設定可關）。
struct PlayerOSDView: View {
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            HStack(alignment: .top) {
                osdCapsule {
                    Text(clockText)
                    Text(speedText)
                }
                Spacer()
                osdCapsule {
                    Text("\(Formatters.duration(player.currentTime)) / \(Formatters.duration(player.displayDuration))")
                    batteryView
                }
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
        }
        .allowsHitTesting(false)
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
    }

    private func osdCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.38), in: Capsule())
    }

    private var clockText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date())
    }

    private var speedText: String {
        let speed = player.downloadSpeed
        if speed >= 1024 * 1024 {
            return String(format: "%.1f MB/s", speed / 1024 / 1024)
        }
        return "\(Int(speed / 1024)) KB/s"
    }

    private var batteryView: some View {
        let level = UIDevice.current.batteryLevel
        let percent = level >= 0 ? Int((level * 100).rounded()) : -1
        let state = UIDevice.current.batteryState
        let color: Color = {
            if state == .charging || state == .full { return .green }
            if ProcessInfo.processInfo.isLowPowerModeEnabled { return .yellow }
            if percent >= 0 && percent <= 10 { return .red }
            return .white
        }()
        return HStack(spacing: 3) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .stroke(color.opacity(0.9), lineWidth: 1)
                    .frame(width: 24, height: 11)
                if percent >= 0 {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: max(2, 20 * CGFloat(percent) / 100), height: 7)
                        .offset(x: 2)
                }
            }
            Text(percent >= 0 ? "\(percent)%" : "—%")
                .foregroundStyle(color)
        }
    }
}

// MARK: - 迷你播放器

struct MiniPlayerView: View {
    @EnvironmentObject private var player: PlayerController
    @State private var showOutput = false

    var body: some View {
        if let track = player.currentTrack, !player.isExpanded {
            HStack(spacing: 10) {
                Color.clear.frame(width: 84, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline.bold()).lineLimit(1)
                    Text(player.isBuffering ? player.bufferStatusText : (track.creator ?? track.itemTitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
                .onTapGesture { player.isExpanded = true }
                Spacer(minLength: 4)
                Button { showOutput = true } label: {
                    Image(systemName: player.outputSymbol)
                }
                .accessibilityLabel("輸出裝置：\(player.outputDescription)")
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 34))
                }
                .accessibilityLabel(player.isPlaying ? "暫停" : "播放")
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                }
                .accessibilityLabel("下一首／集")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.18), lineWidth: 0.5))
            .shadow(radius: 8, y: 2)
            .sheet(isPresented: $showOutput) { OutputDeviceView() }
        }
    }
}

// MARK: - 全屏播放器

struct ExpandedPlayerView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: LibraryStore
    @State private var seekValue: Double = 0
    @State private var isSeeking = false
    @State private var showOutput = false
    @State private var showQueue = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            if let track = player.currentTrack, player.isExpanded {
                let isLandscape = geometry.size.width > geometry.size.height
                ZStack(alignment: .top) {
                    if isLandscape && track.isVideo {
                        landscapeLayout(track)
                    } else {
                        portraitLayout(track)
                    }
                    if library.settings.playerOSDEnabled {
                        PlayerOSDView()
                            .padding(.horizontal, 14)
                            .padding(.top, isLandscape && track.isVideo ? 10 : 6)
                    }
                }
            }
        }
        .sheet(isPresented: $showOutput) { OutputDeviceView() }
        .sheet(isPresented: $showQueue) { QueueView() }
        .onAppear { scheduleAutoHide() }
        .onChange(of: player.controlsVisible) { _, _ in scheduleAutoHide() }
        .onChange(of: player.isPlaying) { _, _ in scheduleAutoHide() }
        .onChange(of: showQueue) { _, _ in scheduleAutoHide() }
        .onChange(of: showOutput) { _, _ in scheduleAutoHide() }
    }

    /// 播放中約 3 秒無操作自動隱藏控制；暫停／緩衝／開選單時保留。
    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard player.controlsVisible, player.isPlaying, !player.isBuffering,
              !showQueue, !showOutput, !isSeeking else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if player.isPlaying && !showQueue && !showOutput && !isSeeking {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        player.controlsVisible = false
                    }
                }
            }
        }
    }

    private func pokeControls() {
        if !player.controlsVisible {
            withAnimation(.easeInOut(duration: 0.25)) { player.controlsVisible = true }
        }
        scheduleAutoHide()
    }

    // MARK: - 直向

    private func portraitLayout(_ track: PlayableTrack) -> some View {
        ZStack {
            // 影片直向用黑底，控制隱藏時畫面仍然乾淨，不透出底層內容。
            (track.isVideo ? Color.black : Color(.systemBackground)).ignoresSafeArea()
            portraitContent(track)
                .opacity(player.controlsVisible || !track.isVideo ? 1 : 0)
                .animation(.easeInOut(duration: 0.3), value: player.controlsVisible)
        }
        .foregroundStyle(track.isVideo ? Color.white : Color.primary)
        .tint(track.isVideo ? .white : .accentColor)
    }

    private func portraitContent(_ track: PlayableTrack) -> some View {
        VStack(spacing: 14) {
            topBar(track, onVideo: track.isVideo)
            Color.clear
                .frame(maxWidth: 900)
                .aspectRatio(16 / 9, contentMode: .fit)
            VStack(spacing: 4) {
                Text(track.title).font(.title3.bold()).multilineTextAlignment(.center).lineLimit(2)
                Text(track.creator ?? track.itemTitle)
                    .foregroundStyle(track.isVideo ? Color.white.opacity(0.7) : Color.secondary)
                    .lineLimit(1)
                errorBanner
            }
            seekBar(onVideo: track.isVideo)
            mainControls(onVideo: track.isVideo)
            secondaryControls(track, onVideo: track.isVideo)
            Spacer(minLength: 0)
        }
        .padding()
        .padding(.top, library.settings.playerOSDEnabled ? 18 : 0)
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - 橫向全屏（影片，玻璃膠囊控制）

    private func landscapeLayout(_ track: PlayableTrack) -> some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.45), .clear, .clear, .black.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .opacity(player.controlsVisible ? 1 : 0)
            VStack {
                topBar(track, onVideo: true)
                Spacer()
                VStack(spacing: 12) {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.headline).lineLimit(1)
                            Text(track.itemTitle).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                        }
                        Spacer()
                        errorBanner
                    }
                    seekBar(onVideo: true)
                    HStack {
                        mainControls(onVideo: true)
                        Spacer()
                        secondaryControls(track, onVideo: true)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                .environment(\.colorScheme, .dark)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .padding(.top, library.settings.playerOSDEnabled ? 16 : 0)
            .opacity(player.controlsVisible ? 1 : 0)
            .animation(.easeInOut(duration: 0.3), value: player.controlsVisible)
        }
        .foregroundStyle(.white)
        .tint(.white)
    }

    private func topBar(_ track: PlayableTrack, onVideo: Bool) -> some View {
        HStack {
            glassButton(onVideo: onVideo) { player.isExpanded = false } label: {
                Image(systemName: "chevron.down")
            }
            .accessibilityLabel("收起播放器")
            Spacer()
            Text("\(player.engineName) · \(track.format ?? "")\(track.isDerivative ? " · 衍生版" : " · 原檔")")
                .font(.caption2)
                .foregroundStyle(onVideo ? Color.white.opacity(0.8) : Color.secondary)
            Spacer()
            glassButton(onVideo: onVideo) { library.toggleFavorite(track: track) } label: {
                Image(systemName: library.isFavorite(trackID: track.id) ? "heart.fill" : "heart")
            }
            .accessibilityLabel("收藏目前檔案")
            if track.isVideo {
                glassButton(onVideo: onVideo) { toggleOrientation() } label: {
                    Image(systemName: onVideo ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(onVideo ? "退出全屏" : "橫向全屏")
            }
        }
    }

    private func glassButton<Label: View>(onVideo: Bool, action: @escaping () -> Void,
                                          @ViewBuilder label: () -> Label) -> some View {
        Button {
            pokeControls()
            action()
        } label: {
            label()
                .font(.body.weight(.semibold))
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
                .environment(\.colorScheme, onVideo ? .dark : .light)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let error = player.errorText {
            HStack(spacing: 10) {
                Text(error).font(.caption).foregroundStyle(.red)
                Button("重試") { player.retryPlayback() }
                    .font(.caption.bold())
            }
        }
    }

    private func toggleOrientation() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        let isLandscape = scene.interfaceOrientation.isLandscape
        let target: UIInterfaceOrientationMask = isLandscape ? .portrait : .landscape
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in }
        player.controlsVisible = true
    }

    private func seekBar(onVideo: Bool) -> some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(get: { isSeeking ? seekValue : player.currentTime }, set: { seekValue = $0 }),
                in: 0...max(player.displayDuration, 1),
                onEditingChanged: { editing in
                    if editing {
                        isSeeking = true
                        seekValue = player.currentTime
                        hideTask?.cancel()
                    } else {
                        player.seek(to: seekValue)
                        isSeeking = false
                        scheduleAutoHide()
                    }
                }
            )
            .tint(onVideo ? .white : .accentColor)
            .disabled(player.displayDuration <= 0)
            .accessibilityLabel("播放進度")
            HStack {
                Text(Formatters.duration(isSeeking ? seekValue : player.currentTime))
                Spacer()
                // 緩衝文字只留一處。
                if player.isBuffering {
                    Text("正在緩衝")
                } else if player.playableTime > 0 {
                    Text("已緩衝至 \(Formatters.duration(player.playableTime))")
                }
                Spacer()
                Text(player.displayDuration > 0 ? Formatters.duration(player.displayDuration) : "--:--")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(onVideo ? Color.white.opacity(0.85) : Color.secondary)
        }
    }

    private func mainControls(onVideo: Bool) -> some View {
        HStack(spacing: onVideo ? 30 : 26) {
            Button { pokeControls(); player.previous() } label: { Image(systemName: "backward.fill") }
                .accessibilityLabel("上一首／集")
            Button { pokeControls(); player.skip(seconds: -15) } label: { Image(systemName: "gobackward.15") }
                .accessibilityLabel("後退 15 秒")
            Button { pokeControls(); player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: onVideo ? 40 : 44))
                    .frame(width: 64, height: 64)
                    .background(.ultraThinMaterial, in: Circle())
                    .environment(\.colorScheme, onVideo ? .dark : .light)
            }
            .accessibilityLabel(player.isPlaying ? "暫停" : "播放")
            Button { pokeControls(); player.skip(seconds: 15) } label: { Image(systemName: "goforward.15") }
                .accessibilityLabel("前進 15 秒")
            Button { pokeControls(); player.next() } label: { Image(systemName: "forward.fill") }
                .accessibilityLabel("下一首／集")
        }
        .font(.title2)
        .buttonStyle(.plain)
    }

    /// 圖示控制：常用直接按，次要功能收進「更多」選單。
    private func secondaryControls(_ track: PlayableTrack, onVideo: Bool) -> some View {
        HStack(spacing: 20) {
            Button { pokeControls(); showOutput = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: player.outputSymbol)
                    Text(player.outputDescription).font(.caption).lineLimit(1)
                }
            }
            .accessibilityLabel("輸出裝置：\(player.outputDescription)")
            Button { pokeControls(); player.setSubtitlesEnabled(!player.subtitlesEnabled) } label: {
                Image(systemName: player.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble")
            }
            .accessibilityLabel("字幕開關")
            Button { pokeControls(); showQueue = true } label: {
                Image(systemName: "list.bullet")
            }
            .accessibilityLabel("播放隊列")
            Menu {
                Button {
                    player.toggleShuffle()
                } label: {
                    Label("隨機播放", systemImage: player.shuffleEnabled ? "checkmark" : "shuffle")
                }
                Button {
                    player.cycleRepeat()
                } label: {
                    Label("重複：\(player.repeatMode.rawValue)",
                          systemImage: player.repeatMode == .one ? "repeat.1" : "repeat")
                }
                Menu {
                    ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Button {
                            player.setRate(rate)
                        } label: {
                            if player.playbackRate == rate {
                                Label("\(rate.formatted()) 倍", systemImage: "checkmark")
                            } else {
                                Text("\(rate.formatted()) 倍")
                            }
                        }
                    }
                } label: {
                    Label("播放速度 \(player.playbackRate.formatted()) 倍", systemImage: "speedometer")
                }
                trackMenuContent
                Button {
                    player.togglePictureInPicture()
                } label: {
                    Label("子母畫面", systemImage: "rectangle.on.rectangle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("更多")
        }
        .font(.title3)
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var trackMenuContent: some View {
        if !player.audioTracks.isEmpty {
            Menu {
                ForEach(player.audioTracks) { track in
                    Button {
                        player.selectAudioTrack(id: track.id)
                    } label: {
                        if track.isEnabled { Label(track.name, systemImage: "checkmark") } else { Text(track.name) }
                    }
                }
            } label: {
                Label("音軌", systemImage: "waveform")
            }
        }
        Menu {
            Button {
                player.selectSubtitleTrack(id: nil)
            } label: {
                if !player.subtitlesEnabled { Label("關閉字幕", systemImage: "checkmark") } else { Text("關閉字幕") }
            }
            ForEach(player.subtitleTracks) { track in
                Button {
                    player.selectSubtitleTrack(id: track.id)
                } label: {
                    if track.isEnabled && player.subtitlesEnabled { Label(track.name, systemImage: "checkmark") } else { Text(track.name) }
                }
            }
            if player.subtitleTracks.isEmpty {
                Text(player.currentTrack?.subtitleURL == nil ? "沒有內嵌或外掛字幕" : "使用外掛字幕檔")
            }
        } label: {
            Label("字幕軌", systemImage: "captions.bubble")
        }
    }
}

// MARK: - 隊列／輸出

struct QueueView: View {
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                // 用位置做 identity，避免重複 track id 令行重疊殘影；
                // 行高固定、停用動畫，捲動不疊字。
                ForEach(Array(player.queue.enumerated()), id: \.offset) { index, track in
                    queueRow(index: index, track: track)
                        .frame(height: 56)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
                .onDelete(perform: deleteTracks)
                .onMove(perform: moveTracks)
            }
            .listStyle(.plain)
            .transaction { $0.animation = nil }
            .navigationTitle("播放隊列")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
        }
    }

    private func queueRow(index: Int, track: PlayableTrack) -> some View {
        HStack(spacing: 12) {
            CoverImage(url: track.coverURL, size: 44)
            VStack(alignment: .leading) {
                Text(track.title).lineLimit(1)
                Text(track.creator ?? track.itemTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if index == player.currentIndex {
                Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "pause.circle.fill")
                    .foregroundStyle(Color.accentColor)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            player.play(tracks: player.queue, startIndex: index)
            dismiss()
        }
    }

    private func deleteTracks(at offsets: IndexSet) {
        var queue = player.queue
        let currentID = player.currentTrack?.id
        queue.remove(atOffsets: offsets)
        if queue.isEmpty {
            player.stopAndClear()
        } else if let currentID, let index = queue.firstIndex(where: { $0.id == currentID }) {
            player.queue = queue
            player.currentIndex = index
        } else {
            player.play(tracks: queue, startIndex: min(player.currentIndex, queue.count - 1))
        }
    }

    private func moveTracks(from offsets: IndexSet, to destination: Int) {
        let currentID = player.currentTrack?.id
        player.queue.move(fromOffsets: offsets, toOffset: destination)
        if let currentID, let index = player.queue.firstIndex(where: { $0.id == currentID }) {
            player.currentIndex = index
        }
    }
}

struct OutputDeviceView: View {
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("目前輸出") {
                    HStack(spacing: 12) {
                        Image(systemName: player.outputSymbol).frame(width: 32)
                        VStack(alignment: .leading) {
                            Text(player.outputDescription)
                            Text("由 iOS 音訊路線決定").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
                Section("AirPlay") {
                    HStack(spacing: 12) {
                        Image(systemName: "airplayaudio").frame(width: 32)
                        VStack(alignment: .leading) {
                            Text("選擇 AirPlay 裝置")
                            Text("同一網絡的 Apple TV、HomePod、揚聲器或電視").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        RoutePickerView(prioritizesVideo: player.currentTrack?.isVideo ?? false)
                            .frame(width: 44, height: 44)
                    }
                }
                Section {
                    Text("有線耳機、USB DAC 及藍牙裝置連接後會自動成為目前輸出。iOS 不容許 app 直接列出或強制切換所有藍牙／AirPlay 裝置，因此 AirPlay 使用系統選擇器。DLNA 將於後續階段加入同一清單。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .transaction { $0.animation = nil }
            .navigationTitle("輸出裝置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct RoutePickerView: UIViewRepresentable {
    var prioritizesVideo: Bool
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .systemBlue
        view.activeTintColor = .systemBlue
        view.prioritizesVideoDevices = prioritizesVideo
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.prioritizesVideoDevices = prioritizesVideo
    }
}
