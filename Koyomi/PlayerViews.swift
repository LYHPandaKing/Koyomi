import AVKit
import KSPlayer
import MediaPlayer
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
                // 隱藏 MPVolumeView 在層級內：手勢改音量時抑制系統音量 HUD
                // （舊做法 slider 不在層級，系統 HUD 彈出走位）。
                HiddenVolumeView().frame(width: 1, height: 1).opacity(0.01)
                    .allowsHitTesting(false)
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

/// 播放器背景層：必須排喺影片面之下（Root zIndex 1），
/// 唔可以同控制層一齊壓住影片面，否則直向全程黑畫面。
struct PlayerBackdropView: View {
    var track: PlayableTrack
    var isLandscape: Bool
    var body: some View {
        ZStack {
            Color.black
            if !isLandscape || !track.isVideo {
                CoverImage(url: track.coverURL,
                           fallbackURL: URL(string: "https://archive.org/services/img/\(track.identifier)"),
                           size: 700)
                    .blur(radius: 70).opacity(0.5)
                LinearGradient(colors: [.black.opacity(0.4), .black.opacity(0.8)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

// MARK: - 全屏播放器（Apple 原生風格、圖標為主、玻璃膠囊）

struct ExpandedPlayerView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var progress: PlayerProgress
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    var safeInsets: EdgeInsets = EdgeInsets()
    @State private var seekValue: Double = 0
    @State private var isSeeking = false
    @State private var showOutput = false
    @State private var showQueue = false
    @State private var hideTask: Task<Void, Never>?
    @State private var lastLandscape = false
    @State private var showMore = false
    @State private var showSpeed = false
    @State private var showSubtitles = false
    @State private var showAudio = false
    /// 緩衝卡去抖：連續緩衝超過 1.2 秒先出現，出現後最少停留至
    /// 可播前方夠 5 秒或恢復播放 2 秒；慢速掣一出現就鎖定唔跳動。
    @State private var bufferCardVisible = false
    @State private var slowButtonsLatched = false
    @State private var bufferCardTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            if let track = player.currentTrack, player.isExpanded {
                let isLandscape = geometry.size.width > geometry.size.height
                ZStack {
                    // 背景層已移去 Root 影片面之下；呢度只留橫向暗角漸變
                    // （中央透明）同控制，唔再遮影片幀。
                    if isLandscape && track.isVideo {
                        LinearGradient(colors: [.black.opacity(0.45), .clear, .clear, .black.opacity(0.5)],
                                       startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea().allowsHitTesting(false)
                    }
                    controlsOverlay(track, isLandscape: isLandscape && track.isVideo)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    if bufferCardVisible {
                        bufferingCard(track)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: bufferCardVisible)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .onChange(of: geometry.size) { _, newSize in handleSizeChange(newSize, track: track) }
            }
        }
        .sheet(isPresented: $showOutput) { OutputDeviceView() }
        .sheet(isPresented: $showQueue) { QueueView() }
        .confirmationDialog("更多", isPresented: $showMore, titleVisibility: .hidden) {
            Button("播放速度") { showSpeed = true }
            Button(player.shuffleEnabled ? "隨機播放：開" : "隨機播放：關") { player.toggleShuffle() }
            Button("重複：\(player.repeatMode.rawValue)") { player.cycleRepeat() }
            if player.currentTrack?.isVideo == true {
                Button("旋轉畫面") { rotateOrientation() }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("播放速度", isPresented: $showSpeed, titleVisibility: .hidden) {
            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                Button(player.playbackRate == rate ? "\(rate.formatted()) 倍（目前）" : "\(rate.formatted()) 倍") {
                    player.setRate(rate)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("字幕", isPresented: $showSubtitles, titleVisibility: .hidden) {
            Button(!player.subtitlesEnabled ? "關閉字幕（目前）" : "關閉字幕") {
                player.selectSubtitleTrack(id: nil)
            }
            ForEach(player.subtitleTracks) { t in
                Button(t.isEnabled && player.subtitlesEnabled ? "\(t.name)（目前）" : t.name) {
                    player.selectSubtitleTrack(id: t.id)
                }
            }
            if player.subtitleTracks.isEmpty {
                Button(player.currentTrack?.subtitleURL == nil ? "沒有內嵌或外掛字幕" : "使用外掛字幕檔") {}
                    .disabled(true)
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("音軌", isPresented: $showAudio, titleVisibility: .hidden) {
            if player.audioTracks.isEmpty {
                Button("沒有可選音軌") {}.disabled(true)
            }
            ForEach(player.audioTracks) { t in
                Button(t.isEnabled ? "\(t.name)（目前）" : t.name) {
                    player.selectAudioTrack(id: t.id)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: menuOpen) { _, open in
            if open {
                hideTask?.cancel()
                player.controlsVisible = true
            } else {
                scheduleAutoHide()
            }
        }
        .onChange(of: player.isBuffering) { _, _ in updateBufferCard() }
        .onChange(of: player.prebufferTarget) { _, _ in updateBufferCard() }
        .onAppear { updateBufferCard() }
        .onAppear { scheduleAutoHide() }
        .onChange(of: player.controlsVisible) { _, _ in scheduleAutoHide() }
        .onChange(of: player.isPlaying) { _, _ in scheduleAutoHide() }
        .onChange(of: player.isBuffering) { _, _ in scheduleAutoHide() }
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
        if !player.controlsLocked { player.controlsVisible = true; scheduleAutoHide() }
        guard track.isVideo else { return }
        if size.width > size.height {
            lastLandscape = true
            // 保持橫向 mask 直至用戶主動退出；舊版 0.6 秒後改 .all，
            // 手機直揸撳全屏會即刻彈返直向，控制變直欄。
        } else if player.isLandscapeFullscreen {
            if UIDevice.current.orientation.isLandscape { requestOrientations(.landscape) }
            else { player.isLandscapeFullscreen = false; lastLandscape = false }
        } else { lastLandscape = false }
    }

    private func requestOrientations(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }

    private var menuOpen: Bool {
        showMore || showSpeed || showSubtitles || showAudio || showQueue || showOutput
    }

    private func updateBufferCard() {
        bufferCardTask?.cancel()
        let shouldShow = player.isBuffering || player.prebufferTarget != nil
        if shouldShow {
            guard !bufferCardVisible else { return }
            bufferCardTask = Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if player.isBuffering || player.prebufferTarget != nil {
                        bufferCardVisible = true
                    }
                }
            }
        } else if bufferCardVisible {
            bufferCardTask = Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if !player.isBuffering && player.prebufferTarget == nil {
                        bufferCardVisible = false
                        slowButtonsLatched = false
                    }
                }
            }
        }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard player.controlsVisible, player.isPlaying, !player.isBuffering,
              player.prebufferTarget == nil, !menuOpen,
              !isSeeking, !player.controlsLocked else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if player.isPlaying && !player.isBuffering && !menuOpen && !isSeeking {
                    withAnimation(.easeInOut(duration: 0.3)) { player.controlsVisible = false }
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

    // MARK: 圖標玻璃掣

    private func glassIcon(_ symbol: String, label: String, enabled: Bool = true,
                           action: @escaping () -> Void) -> some View {
        Button { pokeControls(); action() } label: {
            Image(systemName: symbol).font(.body.weight(.medium))
                .frame(width: 40, height: 40)
                .opacity(enabled ? 1 : 0.35)
        }
        .disabled(!enabled).accessibilityLabel(label)
    }

    private func capsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 2) { content() }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .environment(\.colorScheme, .dark)
    }

    private func controlsOverlay(_ track: PlayableTrack, isLandscape: Bool) -> some View {
        let showControls = player.controlsVisible && !player.controlsLocked
        return VStack(spacing: 10) {
            PlayerOSDView(title: isLandscape ? track.title : "",
                          showInfo: library.settings.playerOSDEnabled)
            // 頂欄：左收起膠囊、右功能膠囊，全部圖標
            HStack {
                capsule {
                    glassIcon(isLandscape ? "xmark" : "chevron.down", label: "收起播放器") { closePlayer() }
                }
                Spacer(minLength: 8)
                capsule {
                    glassIcon("airplayvideo", label: "輸出裝置") { showOutput = true }
                    if track.isVideo {
                        glassIcon("pip", label: "子母畫面",
                                  enabled: player.isPictureInPictureAvailable) {
                            player.togglePictureInPicture()
                        }
                        glassIcon("camera", label: "截圖存相簿") { player.captureScreenshot() }
                        glassIcon(player.isLandscapeFullscreen
                                  ? "arrow.down.right.and.arrow.up.left"
                                  : "arrow.up.left.and.arrow.down.right",
                                  label: "全螢幕") { toggleOrientation() }
                    }
                    glassIcon("ellipsis", label: "更多") { showMore = true }
                }
            }
            .opacity(showControls ? 1 : 0).allowsHitTesting(showControls)

            Spacer()

            if !isLandscape {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.title3.bold()).lineLimit(2)
                    Text(infoLine(track)).font(.caption).foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1).truncationMode(.tail)
                    if let error = player.errorText {
                        HStack(spacing: 8) {
                            Text(error).font(.caption).foregroundStyle(.red)
                                .lineLimit(1).truncationMode(.tail)
                            Button("重試") { player.retryPlayback() }.font(.caption.bold())
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(showControls ? 1 : 0).allowsHitTesting(showControls)
            }

            progressRow.opacity(showControls ? 1 : 0).allowsHitTesting(showControls)

            // 播放控制：上一集、退15、播放玻璃圓、進15、下一集
            ZStack {
                HStack(spacing: isLandscape ? 34 : 26) {
                    glassIcon("backward.end.fill", label: "上一集") { player.previous() }
                    glassIcon("gobackward.15", label: "退後 15 秒") { player.skip(seconds: -15) }
                    Button { pokeControls(); player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 26, weight: .semibold))
                            .frame(width: 62, height: 62)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
                            .environment(\.colorScheme, .dark)
                    }
                    .accessibilityLabel(player.isPlaying ? "暫停" : "播放")
                    glassIcon("goforward.15", label: "前進 15 秒") { player.skip(seconds: 15) }
                    glassIcon("forward.end.fill", label: "下一集") { player.next() }
                }
                HStack {
                    glassIcon(player.controlsLocked ? "lock.fill" : "lock.open",
                              label: player.controlsLocked ? "解鎖控制" : "鎖定控制") {
                        player.controlsLocked.toggle()
                        if player.controlsLocked { player.controlsVisible = false; hideTask?.cancel() }
                        else { pokeControls() }
                    }
                    .opacity(player.controlsLocked ? 0.55 : (showControls ? 1 : 0))
                    Spacer()
                    glassIcon("list.bullet", label: "播放隊列") { showQueue = true }
                        .opacity(showControls ? 1 : 0).allowsHitTesting(showControls)
                }
            }
            .frame(maxWidth: .infinity)

            // 工具列：輸出、字幕、音軌、收藏（圖標）
            HStack(spacing: 18) {
                glassIcon(player.outputSymbol, label: "輸出裝置：\(player.outputDescription)") { showOutput = true }
                glassIcon(player.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble",
                          label: "字幕") { showSubtitles = true }
                glassIcon("waveform", label: "音軌") { showAudio = true }
                glassIcon(library.isFavorite(trackID: track.id) ? "heart.fill" : "heart",
                          label: "收藏") { library.toggleFavorite(track: track) }
            }
            .opacity(showControls ? 1 : 0).allowsHitTesting(showControls)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, isLandscape ? max(20, safeInsets.leading + 10) : 18)
        .padding(.top, isLandscape ? 10 : 6)
        .padding(.bottom, isLandscape ? max(12, safeInsets.bottom + 4) : 10)
        .foregroundStyle(.white).tint(.white).buttonStyle(.plain)
        .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.3), value: player.controlsVisible)
    }


    /// 緩衝／預載卡：明示速度、已緩衝、估計；速度低過碼率俾揀預載或下載，
    /// 唔好黑畫面無限「正在緩衝」。
    private func bufferingCard(_ track: PlayableTrack) -> some View {
        let bitrate: Double = {
            guard let size = track.size, let d = track.duration, d > 0 else { return 0 }
            return Double(size) / d
        }()
        let speed = progress.downloadSpeed
        let ahead = max(0, progress.playableTime - progress.currentTime)
        let slowNow = bitrate > 0 && speed > 0 && speed < bitrate
        let slow = slowNow || slowButtonsLatched
        return VStack(spacing: 10) {
            ProgressView().tint(.white)
            Text(player.prebufferTarget != nil ? "正在預載" : "正在緩衝")
                .font(.subheadline.bold())
            Text("已緩衝至 \(Formatters.duration(progress.playableTime))（前方 \(Int(ahead)) 秒）· \(speedText(speed))")
                .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8))
            if slow {
                Text("網絡速度低過影片碼率（約 \(String(format: "%.1f", bitrate * 8 / 1_000_000)) Mbps），即播會窒。")
                    .font(.caption).multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.8))
                HStack(spacing: 10) {
                    Button("預載 60 秒先播") { player.startPrebuffer(seconds: 60) }
                        .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                    Button("下載離線") { downloads.download(track: track) }
                        .buttonStyle(.bordered).tint(.white)
                }
                .font(.caption.bold())
            }
            if player.prebufferTarget != nil {
                Button("取消預載，即時播放") { player.cancelPrebuffer() }
                    .font(.caption.bold()).tint(.white)
            }
        }
        .onAppear { if slowNow { slowButtonsLatched = true } }
        .onChange(of: slowNow) { _, now in if now { slowButtonsLatched = true } }
        .padding(18)
        .frame(maxWidth: 330)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    private func speedText(_ speed: Double) -> String {
        speed >= 1024 * 1024
            ? String(format: "%.1f MB/s", speed / 1024 / 1024)
            : "\(Int(speed / 1024)) KB/s"
    }

    private func infoLine(_ track: PlayableTrack) -> String {
        var parts: [String] = []
        if player.engineName.contains("AVPlayer") { parts.append("HW") }
        else if player.engineName.contains("FFmpeg") { parts.append("FFmpeg") }
        if let format = track.format, !format.isEmpty { parts.append(format.uppercased()) }
        parts.append(track.isDerivative ? "衍生版" : "原檔")
        if let size = track.size, let duration = track.duration, duration > 0, size > 0 {
            parts.append("\(Int(Double(size) * 8 / duration / 1000)) kbps")
        }
        return parts.joined(separator: " · ")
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
            player.isLandscapeFullscreen = false; lastLandscape = false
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
            player.isLandscapeFullscreen = false; lastLandscape = false
            requestOrientations(.portrait)
        } else {
            player.isLandscapeFullscreen = true
            requestOrientations(.landscape)
        }
        player.controlsVisible = true
    }

    private var progressRow: some View {
        let duration = max(player.displayDuration, 1)
        let current = isSeeking ? seekValue : progress.currentTime
        return HStack(spacing: 10) {
            Text(Formatters.duration(current)).font(.caption.monospacedDigit())
            GeometryReader { geo in
                let width = geo.size.width
                let played = min(max(current / duration, 0), 1)
                let buffered = min(max(progress.playableTime / duration, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.28)).frame(height: 5)
                    Capsule().fill(.white.opacity(0.55)).frame(width: width * buffered, height: 5)
                    Capsule().fill(.white).frame(width: width * played, height: 5)
                    Circle().fill(.white)
                        .frame(width: isSeeking ? 14 : 10, height: isSeeking ? 14 : 10)
                        .offset(x: min(max(width * played - 5, 0), width - 10))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isSeeking { isSeeking = true; hideTask?.cancel() }
                        seekValue = min(max(Double(value.location.x / max(width, 1)) * duration, 0), duration)
                    }
                    .onEnded { _ in
                        player.seek(to: seekValue); isSeeking = false; scheduleAutoHide()
                    })
            }
            .frame(height: 24)
            .accessibilityElement()
            .accessibilityLabel("播放進度")
            .accessibilityValue("\(Formatters.duration(current))，共 \(Formatters.duration(duration))")
            .accessibilityAdjustableAction { direction in
                player.skip(seconds: direction == .increment ? 15 : -15)
            }
            Text(player.displayDuration > 0
                 ? "-\(Formatters.duration(max(0, player.displayDuration - current)))"
                 : "--:--")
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

/// 不顯示的系統音量滑桿載體，抑制系統音量 HUD。
struct HiddenVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 1, height: 1))
        view.showsRouteButton = false
        view.alpha = 0.01
        return view
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
