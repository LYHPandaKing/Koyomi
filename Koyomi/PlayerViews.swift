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
    @EnvironmentObject private var progress: PlayerProgress

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            HStack(alignment: .top) {
                osdCapsule {
                    Text(clockText)
                    Text(speedText)
                }
                Spacer()
                osdCapsule {
                    Text("\(Formatters.duration(progress.currentTime)) / \(Formatters.duration(player.displayDuration))")
                    batteryView
                }
            }
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
        }
        .allowsHitTesting(false)
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
    }

    private func osdCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .background(Color.black.opacity(0.45), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1) }
            .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
            .environment(\.colorScheme, .dark)
    }

    private var clockText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date())
    }

    private var speedText: String {
        let speed = progress.downloadSpeed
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
            .frame(height: 64)
            .contentShape(RoundedRectangle(cornerRadius: 22))
            .onTapGesture { player.isExpanded = true }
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
    @EnvironmentObject private var progress: PlayerProgress
    @EnvironmentObject private var library: LibraryStore
    var safeInsets: EdgeInsets = EdgeInsets()
    @State private var seekValue: Double = 0
    @State private var isSeeking = false
    @State private var showOutput = false
    @State private var showQueue = false
    @State private var hideTask: Task<Void, Never>?
    @State private var lastLandscape = false

    var body: some View {
        GeometryReader { geometry in
            if let track = player.currentTrack, player.isExpanded {
                let isLandscape = geometry.size.width > geometry.size.height
                ZStack(alignment: .top) {
                    if isLandscape && track.isVideo {
                        landscapeLayout(track)
                    } else {
                        portraitLayout(track, size: geometry.size)
                    }
                    if library.settings.playerOSDEnabled {
                        PlayerOSDView()
                            .padding(.horizontal, isLandscape ? max(16, safeInsets.leading + 8) : 12)
                            .padding(.top, isLandscape && track.isVideo ? 10 : 64)
                    }
                }
                .onChange(of: geometry.size) { _, newSize in
                    handleSizeChange(newSize, track: track)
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
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            // 截圖不可改變方向／全螢幕狀態：裝置仍橫置時重新要求橫向，
            // 播放位置與狀態完全不動。
            guard player.isExpanded, player.currentTrack?.isVideo == true,
                  player.isLandscapeFullscreen || lastLandscape,
                  UIDevice.current.orientation.isLandscape else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if player.isExpanded, UIDevice.current.orientation.isLandscape {
                    requestOrientations(.landscape)
                }
            }
        }
    }

    /// 方向處理：全螢幕鎖定橫向期間，介面被系統 overlay（截圖預覽等）
    /// 暫時壓回直向而裝置仍橫置時，重新要求橫向；用戶真的旋轉裝置
    /// 至直向則解除鎖定，跟隨系統旋轉。
    private func handleSizeChange(_ size: CGSize, track: PlayableTrack) {
        guard track.isVideo else { return }
        if size.width > size.height {
            lastLandscape = true
            if player.isLandscapeFullscreen {
                // 已到橫向後放寬方向遮罩，用戶旋轉裝置可自然退出；
                // 截圖等 overlay 不會因此把介面轉回直向（裝置仍橫置）。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if player.isLandscapeFullscreen, UIDevice.current.orientation.isLandscape {
                        requestOrientations(.all)
                    }
                }
            }
        } else if player.isLandscapeFullscreen {
            if UIDevice.current.orientation.isLandscape {
                requestOrientations(.landscape)
            } else {
                player.isLandscapeFullscreen = false
                lastLandscape = false
            }
        } else {
            lastLandscape = false
        }
    }

    private func requestOrientations(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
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

    // MARK: - 直向（影片置頂全闊、玻璃控制卡錨定底部）

    private func portraitLayout(_ track: PlayableTrack, size: CGSize) -> some View {
        let videoWidth = min(size.width, 900)
        return ZStack {
            blurredBackdrop(track)
            VStack(spacing: 0) {
                topBar(track)
                    .frame(height: 56)
                    .padding(.horizontal, 16)
                // 影片畫面由 RootView 的 PlayerSurfaceView 覆蓋在此位置
                // （全闊、y = 56），此處只留空位對齊。
                Color.clear
                    .frame(width: videoWidth, height: videoWidth * 9 / 16)
                Spacer(minLength: 10)
                controlCard(track)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(player.controlsVisible ? 1 : 0)
            .allowsHitTesting(player.controlsVisible)
            .animation(.easeInOut(duration: 0.3), value: player.controlsVisible)
        }
        .simultaneousGesture(TapGesture().onEnded {
            if !player.controlsVisible { pokeControls() }
        })
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
    }

    private func blurredBackdrop(_ track: PlayableTrack) -> some View {
        ZStack {
            Color.black
            CoverImage(url: track.coverURL,
                       fallbackURL: URL(string: "https://archive.org/services/img/\(track.identifier)"),
                       size: 700)
                .blur(radius: 70)
                .opacity(0.55)
            LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.78)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .clipped()
        .allowsHitTesting(false)
    }

    private func controlCard(_ track: PlayableTrack) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.title2.bold())
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text([track.itemTitle, track.creator].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                errorBanner
            }
            seekBar
            mainControls
                .frame(maxWidth: .infinity)
            secondaryControls(track)
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28))
        .background(Color.black.opacity(0.34), in: RoundedRectangle(cornerRadius: 28))
        .overlay {
            RoundedRectangle(cornerRadius: 28)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
    }

    // MARK: - 橫向全屏（真貼邊、玻璃膠囊控制）

    private func landscapeLayout(_ track: PlayableTrack) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            LinearGradient(colors: [.black.opacity(0.5), .clear, .clear, .black.opacity(0.6)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .opacity(player.controlsVisible ? 1 : 0)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    topBar(track)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title).font(.headline).lineLimit(1)
                        Text(track.itemTitle).font(.caption)
                            .foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.3), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1) }
                    Spacer()
                    errorBanner
                }
                .padding(.top, library.settings.playerOSDEnabled ? 38 : 8)
                Spacer()
                mainControls
                Spacer()
                VStack(spacing: 10) {
                    seekBar
                    secondaryControls(track)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                .background(Color.black.opacity(0.34), in: RoundedRectangle(cornerRadius: 24))
                .overlay {
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                }
            }
            .padding(.horizontal, max(20, safeInsets.leading + 10))
            .padding(.bottom, max(12, safeInsets.bottom + 4))
            .opacity(player.controlsVisible ? 1 : 0)
            .allowsHitTesting(player.controlsVisible)
            .animation(.easeInOut(duration: 0.3), value: player.controlsVisible)
        }
        .simultaneousGesture(TapGesture().onEnded {
            if !player.controlsVisible { pokeControls() }
        })
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
    }

    /// 頂部只留收起、收藏、全螢幕玻璃圓掣；引擎文字收進「更多」選單。
    private func topBar(_ track: PlayableTrack) -> some View {
        HStack(spacing: 10) {
            glassButton {
                player.isExpanded = false
                if player.isLandscapeFullscreen {
                    player.isLandscapeFullscreen = false
                    requestOrientations(.all)
                }
            } label: {
                Image(systemName: "chevron.down")
            }
            .accessibilityLabel("收起播放器")
            Spacer()
            glassButton { library.toggleFavorite(track: track) } label: {
                Image(systemName: library.isFavorite(trackID: track.id) ? "heart.fill" : "heart")
            }
            .accessibilityLabel("收藏目前檔案")
            if track.isVideo {
                glassButton { toggleOrientation() } label: {
                    Image(systemName: player.isLandscapeFullscreen
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(player.isLandscapeFullscreen ? "退出全屏" : "橫向全屏")
            }
        }
    }

    private func glassButton<Label: View>(action: @escaping () -> Void,
                                          @ViewBuilder label: () -> Label) -> some View {
        Button {
            pokeControls()
            action()
        } label: {
            label()
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
                .background(Color.black.opacity(0.3), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1) }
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
        if player.isLandscapeFullscreen {
            player.isLandscapeFullscreen = false
            lastLandscape = false
            requestOrientations(.portrait)
        } else {
            player.isLandscapeFullscreen = true
            requestOrientations(.landscape)
        }
        player.controlsVisible = true
    }

    // MARK: - 幼身 scrubber（緩衝段淺色、細圓點、拖動放大）

    private var seekBar: some View {
        let duration = max(player.displayDuration, 1)
        let current = isSeeking ? seekValue : progress.currentTime
        return VStack(spacing: 5) {
            GeometryReader { geo in
                let width = geo.size.width
                let played = min(max(current / duration, 0), 1)
                let buffered = min(max(progress.playableTime / duration, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                        .frame(height: isSeeking ? 6 : 4)
                    Capsule().fill(.white.opacity(0.38))
                        .frame(width: width * buffered, height: isSeeking ? 6 : 4)
                    Capsule().fill(.white)
                        .frame(width: width * played, height: isSeeking ? 6 : 4)
                    Circle().fill(.white)
                        .frame(width: isSeeking ? 18 : 12, height: isSeeking ? 18 : 12)
                        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                        .offset(x: min(max(width * played - (isSeeking ? 9 : 6), 0),
                                       width - (isSeeking ? 18 : 12)))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isSeeking {
                                isSeeking = true
                                hideTask?.cancel()
                            }
                            seekValue = min(max(Double(value.location.x / max(width, 1)) * duration, 0), duration)
                        }
                        .onEnded { _ in
                            player.seek(to: seekValue)
                            isSeeking = false
                            scheduleAutoHide()
                        }
                )
            }
            .frame(height: 22)
            .accessibilityElement()
            .accessibilityLabel("播放進度")
            .accessibilityValue("\(Formatters.duration(current))，共 \(Formatters.duration(duration))")
            .accessibilityAdjustableAction { direction in
                player.skip(seconds: direction == .increment ? 15 : -15)
            }
            HStack {
                Text(Formatters.duration(current))
                Spacer()
                if player.isBuffering {
                    Text("正在緩衝").foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Text(player.displayDuration > 0 ? Formatters.duration(player.displayDuration) : "--:--")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
        }
    }

    // MARK: - 中央控制分組玻璃膠囊

    private var mainControls: some View {
        HStack(spacing: 26) {
            Button { pokeControls(); player.previous() } label: {
                Image(systemName: "backward.fill").font(.title3)
            }
            .accessibilityLabel("上一首／集")
            Button { pokeControls(); player.skip(seconds: -15) } label: {
                Image(systemName: "gobackward.15").font(.title2)
            }
            .accessibilityLabel("後退 15 秒")
            Button { pokeControls(); player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.black)
                    .frame(width: 58, height: 58)
                    .background(.white, in: Circle())
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 3)
            }
            .accessibilityLabel(player.isPlaying ? "暫停" : "播放")
            Button { pokeControls(); player.skip(seconds: 15) } label: {
                Image(systemName: "goforward.15").font(.title2)
            }
            .accessibilityLabel("前進 15 秒")
            Button { pokeControls(); player.next() } label: {
                Image(systemName: "forward.fill").font(.title3)
            }
            .accessibilityLabel("下一首／集")
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.3), in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1) }
    }

    // MARK: - 底部工具列玻璃膠囊（圖示加細標籤）

    private func secondaryControls(_ track: PlayableTrack) -> some View {
        HStack(spacing: 4) {
            toolButton(symbol: player.outputSymbol, label: player.outputDescription) {
                pokeControls(); showOutput = true
            }
            .accessibilityLabel("輸出裝置：\(player.outputDescription)")
            toolButton(symbol: player.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble",
                       label: "字幕") {
                pokeControls(); player.setSubtitlesEnabled(!player.subtitlesEnabled)
            }
            .accessibilityLabel("字幕開關")
            toolButton(symbol: "list.bullet", label: "隊列") {
                pokeControls(); showQueue = true
            }
            .accessibilityLabel("播放隊列")
            Menu {
                Section {
                    Text("\(player.engineName) · \(track.format ?? "")\(track.isDerivative ? " · 衍生版" : " · 原檔")")
                }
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
                toolLabel(symbol: "ellipsis.circle", label: "更多")
            }
            .accessibilityLabel("更多")
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.3), in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1) }
    }

    private func toolButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { toolLabel(symbol: symbol, label: label) }
    }

    private func toolLabel(symbol: String, label: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.body)
            Text(label).font(.caption2).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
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
