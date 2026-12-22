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
            .modifier(SurfaceGestures(enabled: player.isExpanded && !player.controlsLocked && (player.currentTrack?.isVideo ?? false),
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

// MARK: - OSD 頂行

/// 頂行長駐細資訊（參考圖）：左時間＋網絡速度、中央標題、右進度＋電池。
/// 控制隱藏／鎖定時只留呢行；設定可關資訊（標題保留）。
struct PlayerOSDView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var progress: PlayerProgress
    var title: String = ""
    var showInfo: Bool = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            HStack(spacing: 6) {
                if showInfo {
                    Text(clockText)
                    Image(systemName: "wifi").font(.caption2)
                    Text(speedText)
                }
                // 標題彈性截斷，唔可以用固定大 padding 撐爆直向闊度
                // （build 7 直向爆出畫面根源）。
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .layoutPriority(-1)
                if showInfo {
                    Text("\(Formatters.duration(progress.currentTime)) / \(player.displayDuration > 0 ? Formatters.duration(player.displayDuration) : "--:--")")
                        .fixedSize()
                    batteryView.fixedSize()
                }
            }
            .frame(maxWidth: .infinity)
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
        }
        .allowsHitTesting(false)
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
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
            Text(percent >= 0 ? "\(percent)%" : "—%")
                .foregroundStyle(color)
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
                ZStack {
                    if isLandscape && track.isVideo {
                        Color.black.ignoresSafeArea()
                        LinearGradient(colors: [.black.opacity(0.45), .clear, .clear, .black.opacity(0.5)],
                                       startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    } else {
                        blurredBackdrop(track)
                    }
                    controlsOverlay(track, isLandscape: isLandscape && track.isVideo)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                // 硬性限闊：任何子層（封面模糊背景、資訊行錯誤字）都不可以
                // 把控制層撐闊過螢幕，直向全部控制必須入畫面。
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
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

    private func handleSizeChange(_ size: CGSize, track: PlayableTrack) {
        // 旋轉後即時重排並顯示控制（用戶主動鎖定除外），
        // 確保橫向單擊／掣點按永遠有反應、關閉掣返到 app。
        if !player.controlsLocked {
            player.controlsVisible = true
            scheduleAutoHide()
        }
        guard track.isVideo else { return }
        if size.width > size.height {
            lastLandscape = true
            if player.isLandscapeFullscreen {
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

    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard player.controlsVisible, player.isPlaying, !player.isBuffering,
              !showQueue, !showOutput, !isSeeking, !player.controlsLocked else { return }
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

    private func blurredBackdrop(_ track: PlayableTrack) -> some View {
        ZStack {
            Color.black
            CoverImage(url: track.coverURL,
                       fallbackURL: URL(string: "https://archive.org/services/img/\(track.identifier)"),
                       size: 700)
                .blur(radius: 70)
                .opacity(0.5)
            LinearGradient(colors: [.black.opacity(0.4), .black.opacity(0.8)],
                           startPoint: .top, endPoint: .bottom)
        }
        // 封面圖 700pt 不可以撐闊父層 ZStack（直向爆邊嫌疑之一）：
        // 背景層嚴格跟父層尺寸，超出裁走。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: - 參考圖佈局（直向／橫向同一語言，白色線條圖示、無底色）

    private func controlsOverlay(_ track: PlayableTrack, isLandscape: Bool) -> some View {
        let showControls = player.controlsVisible && !player.controlsLocked
        return VStack(spacing: 12) {
            // 頂行：時間＋速度 / 標題 / 進度＋電池（OSD 長駐，控制隱藏仍留）
            PlayerOSDView(title: track.title,
                          showInfo: library.settings.playerOSDEnabled)
            // 圖示列
            HStack(spacing: isLandscape ? 22 : 12) {
                iconButton("xmark", label: "收起播放器") { closePlayer() }
                iconButton("airplayvideo", label: "輸出裝置") {
                    pokeControls(); showOutput = true
                }
                if track.isVideo {
                    iconButton(player.isLandscapeFullscreen
                               ? "arrow.down.right.and.arrow.up.left"
                               : "arrow.up.left.and.arrow.down.right",
                               label: "全螢幕") { toggleOrientation() }
                    iconButton("rotate.right", label: "旋轉畫面") { rotateOrientation() }
                }
                Spacer(minLength: 8)
                if track.isVideo {
                    iconButton("pip", label: "子母畫面",
                               enabled: player.isPictureInPictureAvailable) {
                        pokeControls(); player.togglePictureInPicture()
                    }
                    iconButton("camera", label: "截圖存相簿") {
                        pokeControls(); player.captureScreenshot()
                    }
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
                    Image(systemName: "gauge.with.dots.needle.50percent")
                        .font(.title3)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("播放速度")
            }
            .frame(maxWidth: .infinity)
            .opacity(showControls ? 1 : 0)
            .allowsHitTesting(showControls)

            Spacer()

            // 資訊行＋圓形線條圖示
            HStack(alignment: .center, spacing: 14) {
                Text(infoLine(track))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                if let error = player.errorText {
                    // 錯誤字必須可截斷：不可截斷的長字會把整行撐闊過螢幕，
                    // 連帶其他控制爆出右邊（build 8 直向爆邊）。
                    Text(error).font(.caption2).foregroundStyle(.red)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(-1)
                    Button("重試") { player.retryPlayback() }.font(.caption2.bold())
                        .fixedSize()
                }
                Spacer(minLength: 4)
                Menu {
                    if player.audioTracks.isEmpty {
                        Text("沒有可選音軌")
                    } else {
                        ForEach(player.audioTracks) { audioTrack in
                            Button {
                                player.selectAudioTrack(id: audioTrack.id)
                            } label: {
                                if audioTrack.isEnabled {
                                    Label(audioTrack.name, systemImage: "checkmark")
                                } else {
                                    Text(audioTrack.name)
                                }
                            }
                        }
                    }
                } label: { circleIcon("waveform") }
                .accessibilityLabel("音軌")
                Menu {
                    Button {
                        player.selectSubtitleTrack(id: nil)
                    } label: {
                        if !player.subtitlesEnabled {
                            Label("關閉字幕", systemImage: "checkmark")
                        } else {
                            Text("關閉字幕")
                        }
                    }
                    ForEach(player.subtitleTracks) { subtitleTrack in
                        Button {
                            player.selectSubtitleTrack(id: subtitleTrack.id)
                        } label: {
                            if subtitleTrack.isEnabled && player.subtitlesEnabled {
                                Label(subtitleTrack.name, systemImage: "checkmark")
                            } else {
                                Text(subtitleTrack.name)
                            }
                        }
                    }
                    if player.subtitleTracks.isEmpty {
                        Text(player.currentTrack?.subtitleURL == nil
                             ? "沒有內嵌或外掛字幕" : "使用外掛字幕檔")
                    }
                } label: { circleIcon("captions.bubble") }
                .accessibilityLabel("字幕")
                Menu {
                    Button {
                        library.toggleFavorite(track: track)
                    } label: {
                        Label(library.isFavorite(trackID: track.id) ? "取消收藏" : "收藏",
                              systemImage: library.isFavorite(trackID: track.id) ? "heart.fill" : "heart")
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
                    Button {
                        pokeControls(); showOutput = true
                    } label: {
                        Label("輸出裝置：\(player.outputDescription)", systemImage: player.outputSymbol)
                    }
                } label: { circleIcon("ellipsis") }
                .accessibilityLabel("更多")
            }
            .frame(maxWidth: .infinity)
            .opacity(showControls ? 1 : 0)
            .allowsHitTesting(showControls)

            // 進度行
            progressRow
                .opacity(showControls ? 1 : 0)
                .allowsHitTesting(showControls)

            // 最底行：鎖定 / 上一集・播放・下一集 / 隊列
            ZStack {
                HStack(spacing: isLandscape ? 44 : 36) {
                    Button { pokeControls(); player.previous() } label: {
                        Image(systemName: "backward.end.fill").font(.title)
                    }
                    .accessibilityLabel("上一集")
                    Button { pokeControls(); player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 44, weight: .medium))
                    }
                    .accessibilityLabel(player.isPlaying ? "暫停" : "播放")
                    Button { pokeControls(); player.next() } label: {
                        Image(systemName: "forward.end.fill").font(.title)
                    }
                    .accessibilityLabel("下一集")
                }
                .opacity(showControls ? 1 : 0)
                .allowsHitTesting(showControls)
                HStack {
                    Button {
                        player.controlsLocked.toggle()
                        if player.controlsLocked {
                            player.controlsVisible = false
                            hideTask?.cancel()
                        } else {
                            pokeControls()
                        }
                    } label: {
                        Image(systemName: player.controlsLocked ? "lock.fill" : "lock.open")
                            .font(.title3)
                            .frame(width: 40, height: 40)
                            .opacity(player.controlsLocked ? 0.55 : 1)
                    }
                    .accessibilityLabel(player.controlsLocked ? "解鎖控制" : "鎖定控制")
                    Spacer()
                    Button { pokeControls(); showQueue = true } label: {
                        Image(systemName: "list.bullet").font(.title3)
                            .frame(width: 40, height: 40)
                    }
                    .accessibilityLabel("播放隊列")
                    .opacity(showControls ? 1 : 0)
                    .allowsHitTesting(showControls)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, isLandscape ? max(20, safeInsets.leading + 10) : 18)
        .padding(.top, isLandscape ? 10 : 6)
        .padding(.bottom, isLandscape ? max(12, safeInsets.bottom + 4) : 10)
        .foregroundStyle(.white)
        .tint(.white)
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.3), value: player.controlsVisible)
    }

    private func iconButton(_ symbol: String, label: String,
                            enabled: Bool = true,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 34, height: 34)
                .opacity(enabled ? 1 : 0.35)
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private func circleIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.body)
            .frame(width: 38, height: 38)
            .overlay { Circle().strokeBorder(.white.opacity(0.75), lineWidth: 1.2) }
    }

    /// 資訊行只顯示攞到真值的項目。
    private func infoLine(_ track: PlayableTrack) -> String {
        var parts: [String] = []
        if player.engineName.contains("AVPlayer") {
            parts.append("HW")
        } else if player.engineName.contains("FFmpeg") {
            parts.append("FFmpeg")
        }
        if let format = track.format, !format.isEmpty {
            parts.append(format.uppercased())
        }
        parts.append(track.isDerivative ? "衍生版" : "原檔")
        if let size = track.size, let duration = track.duration, duration > 0, size > 0 {
            let kbps = Int(Double(size) * 8 / duration / 1000)
            parts.append("\(kbps) kbps")
        }
        if player.isBuffering { parts.append("正在緩衝") }
        return parts.joined(separator: "  ")
    }

    private func closePlayer() {
        player.isExpanded = false
        player.controlsLocked = false
        player.controlsVisible = true
        if player.isLandscapeFullscreen {
            player.isLandscapeFullscreen = false
            requestOrientations(.all)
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

    private func rotateOrientation() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        if scene.interfaceOrientation.isLandscape {
            player.isLandscapeFullscreen = false
            lastLandscape = false
            requestOrientations(.portrait)
        } else {
            requestOrientations(.landscape)
        }
        player.controlsVisible = true
    }

    // MARK: - 幼身進度條（無大圓點）

    private var progressRow: some View {
        let duration = max(player.displayDuration, 1)
        let current = isSeeking ? seekValue : progress.currentTime
        return HStack(spacing: 10) {
            Text(Formatters.duration(current))
                .font(.caption.monospacedDigit())
            GeometryReader { geo in
                let width = geo.size.width
                let played = min(max(current / duration, 0), 1)
                let buffered = min(max(progress.playableTime / duration, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.28)).frame(height: 4)
                    Capsule().fill(.white.opacity(0.55))
                        .frame(width: width * buffered, height: 4)
                    Capsule().fill(.white)
                        .frame(width: width * played, height: 4)
                    Circle().fill(.white)
                        .frame(width: isSeeking ? 12 : 8, height: isSeeking ? 12 : 8)
                        .offset(x: min(max(width * played - 4, 0), width - 8))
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
            Text(player.displayDuration > 0 ? Formatters.duration(player.displayDuration) : "--:--")
                .font(.caption.monospacedDigit())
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
