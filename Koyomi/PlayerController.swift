import AVFoundation
import AVKit
import KSPlayer
import MediaPlayer
import Photos
import SwiftUI
import UIKit

final class KoyomiOptions: KSOptions {
    init(track: PlayableTrack, resumePosition: TimeInterval) {
        super.init()
        // KSPlayer 2.3.4 的 interlace detector 已知有整數溢出問題，必須保持關閉。
        autoDeInterlace = false
        videoFilters.removeAll { $0 == "idet" || $0.hasPrefix("idet=") }
        // 向前緩衝目標加大：舊設定影片只有 4 秒，緩衝到約 12 秒便停、
        // 播完即再等。代理平行分段供應下，深度緩衝不會拖慢起播太多。
        // 緩衝目標適中：過大令 FFmpeg 囤積大量幀同記憶體，反而窒。
        preferredForwardBufferDuration = track.isVideo ? 20 : 15
        maxBufferDuration = track.isVideo ? 90 : 120
        isAccurateSeek = false
        isSeekedAutoPlay = true
        autoSelectEmbedSubtitle = true
        // 不可自動由 inline 啟動 PiP：app 內縮下只用 mini player，
        // 自動 PiP 會留孤兒縮圖浮在前景。離開 app 時才手動啟動。
        canStartPictureInPictureAutomaticallyFromInline = false
        registerRemoteControll = false
        startPlayTime = resumePosition
        userAgent = "Koyomi/0.2 (iOS; Internet Archive client)"
    }

    override func filter(log: String) {
        // 不執行 2.3.4 的 interlace detector。
    }
}

/// 播放進度獨立發布：每 0.5 秒更新只觸發播放器／OSD 本身重繪，
/// 不經 PlayerController 全域 @Published 令 Root、清單、詳情頁跟住重繪
/// （背景播放時前景捲動 lag／疊字殘影的根源）。
@MainActor
final class PlayerProgress: ObservableObject {
    @Published var currentTime: TimeInterval = 0
    @Published var playableTime: TimeInterval = 0
    @Published var downloadSpeed: Double = 0
}

struct TrackOption: Identifiable, Hashable {
    var id: Int
    var name: String
    var isEnabled: Bool
}

@MainActor
final class PlayerController: ObservableObject {
    @Published var queue: [PlayableTrack] = []
    @Published var currentIndex: Int = -1
    @Published var isPlaying = false
    @Published var isBuffering = false
    @Published var duration: TimeInterval = 0
    @Published var engineName = "尚未建立"
    @Published var stateText = "未播放"
    @Published var errorText: String?
    @Published var playbackRate: Float = 1
    @Published var shuffleEnabled = false
    @Published var repeatMode: RepeatMode = .off
    @Published var subtitlesEnabled = true
    @Published var audioTracks: [TrackOption] = []
    @Published var subtitleTracks: [TrackOption] = []
    @Published var outputDescription = "iPhone 喇叭"
    @Published var outputSymbol = "iphone"
    @Published var isExpanded = false
    /// 橫向全螢幕鎖定（用戶按全屏掣進入；截圖／系統 overlay 不可解除）。
    @Published var isLandscapeFullscreen = false
    /// 控制鎖定：隱藏控制並停用手勢防誤觸，只留解鎖掣。
    @Published var controlsLocked = false
    @Published var sourceURL: URL?
    @Published var options: KoyomiOptions?
    /// 控制介面顯示（自動隱藏由 ExpandedPlayerView 管理計時）。
    @Published var controlsVisible = true
    /// 手勢 HUD（亮度／音量／進退秒數／拖進度預覽），短暫顯示。
    /// 預載目標秒數（速度低過碼率時用戶揀預載先播）；nil = 無預載。
    @Published var prebufferTarget: TimeInterval?
    @Published var hudText: String?
    @Published var hudSymbol: String = "sun.max.fill"
    /// 進度／緩衝／速度（獨立 ObservableObject，見 PlayerProgress）。
    let progress = PlayerProgress()
    var currentTime: TimeInterval {
        get { progress.currentTime }
        set { progress.currentTime = newValue }
    }
    var playableTime: TimeInterval {
        get { progress.playableTime }
        set { progress.playableTime = newValue }
    }
    var downloadSpeed: Double {
        get { progress.downloadSpeed }
        set { progress.downloadSpeed = newValue }
    }

    let coordinator = KSVideoPlayer.Coordinator()

    private weak var library: LibraryStore?
    private weak var downloads: DownloadManager?
    private weak var cache: StreamCacheManager?
    private var timer: Timer?
    private var remoteCommandsRegistered = false
    private var artwork: MPMediaItemArtwork?
    private var artworkTrackID: String?
    private var lastProgressSave = Date.distantPast
    private var pendingResumePosition: TimeInterval = 0
    private var hasAppliedResume = false
    private var wasPlayingBeforeInterruption = false
    private var subtitleInfo: (any SubtitleInfo)?
    /// 用戶播放意圖：緩衝中仍屬播放中，系統選擇器不應顯示「未在播放」。
    private var intentPlaying = false
    private var usingProxy = false
    private var audioSessionConfiguredForVideo: Bool?
    private var installedSubtitleURL: URL?
    private var lastNowPlayingUpdate = Date.distantPast
    private var lastSpeedSample: (bytes: Int64, date: Date)?
    private var hudClearTask: Task<Void, Never>?
    private var accumulatedSkip: TimeInterval = 0
    private var lastSkipTap = Date.distantPast
    /// 起播／緩衝停滯看門狗：長時間無進展自動逐步恢復，不無限「正在緩衝」。
    private var stallReference = Date()
    private var stallStep = 0
    private var stallBytes: Int64 = 0
    private var stallPosition: TimeInterval = 0
    private var stallPlayable: TimeInterval = 0
    private var forceDirectNextLoad = false

    var currentTrack: PlayableTrack? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var bufferedAhead: TimeInterval { max(0, playableTime - currentTime) }
    var bufferStatusText: String {
        if errorText != nil { return "播放錯誤" }
        if currentTrack == nil { return "未播放" }
        if playableTime > 0 {
            return isBuffering
                ? "正在緩衝，已緩衝至 \(Formatters.duration(playableTime))"
                : "已緩衝至 \(Formatters.duration(playableTime))，前方約 \(Int(bufferedAhead.rounded())) 秒"
        }
        return isBuffering ? "正在緩衝" : stateText
    }
    var displayDuration: TimeInterval {
        // metadata 真值優先且永不被播放器 NaN／0 覆蓋：起播前已顯示
        // 00:00 / 24:01。播放器報出更長真值先採用。
        let known = currentTrack?.duration ?? 0
        let reported = duration.isFinite ? duration : 0
        return max(known, reported)
    }

    func configure(library: LibraryStore, downloads: DownloadManager, cache: StreamCacheManager) {
        self.library = library
        self.downloads = downloads
        self.cache = cache
        subtitlesEnabled = library.settings.subtitlesEnabledByDefault
        registerRemoteCommands()
        observeAudioSession()
        updateOutputRoute()
        startTimer()
    }

    func play(tracks: [PlayableTrack], startIndex: Int = 0, expand: Bool = true) {
        guard !tracks.isEmpty else { return }
        queue = tracks
        currentIndex = min(max(0, startIndex), tracks.count - 1)
        isExpanded = expand
        loadCurrent(autoPlay: true)
    }

    func play(track: PlayableTrack, expand: Bool = true) {
        play(tracks: [track], startIndex: 0, expand: expand)
    }

    func enqueue(_ tracks: [PlayableTrack]) {
        if currentTrack == nil {
            play(tracks: tracks, expand: false)
        } else {
            queue.append(contentsOf: tracks)
            schedulePrefetch()
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { playCurrent() }
    }

    func playCurrent() {
        guard currentTrack != nil else { return }
        intentPlaying = true
        configureAudioSession()
        coordinator.playerLayer?.play()
        isPlaying = true
        updateNowPlaying()
    }

    /// 真失敗時的重試：保留位置重新載入目前檔案。
    func retryPlayback() {
        guard let track = currentTrack else { return }
        let position = currentTime
        errorText = nil
        loadCurrent(autoPlay: true, resumeOverride: position)
        _ = track
    }

    /// 預載先播：暫停畫面但代理繼續平行下載，緩衝前方達標自動播放。
    func startPrebuffer(seconds: TimeInterval) {
        guard let track = currentTrack else { return }
        prebufferTarget = seconds
        intentPlaying = false
        coordinator.playerLayer?.pause()
        isPlaying = false
        StreamProxy.shared.prioritize(track: track, position: currentTime, secondsAhead: seconds)
        updateNowPlaying()
    }

    func cancelPrebuffer() {
        prebufferTarget = nil
        playCurrent()
    }

    func pause() {
        intentPlaying = false
        coordinator.playerLayer?.pause()
        isPlaying = false
        saveProgress(force: true)
        updateNowPlaying()
    }

    func stopAndClear() {
        saveProgress(force: true)
        coordinator.playerLayer?.pause()
        queue = []
        currentIndex = -1
        sourceURL = nil
        options = nil
        isPlaying = false
        intentPlaying = false
        isExpanded = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        cache?.cancelPrefetch()
    }

    func next(manual: Bool = true) {
        guard !queue.isEmpty else { return }
        saveProgress(force: true)
        if repeatMode == .one && !manual {
            seek(to: 0)
            playCurrent()
            return
        }
        if shuffleEnabled && queue.count > 1 {
            var nextIndex = currentIndex
            while nextIndex == currentIndex { nextIndex = Int.random(in: queue.indices) }
            currentIndex = nextIndex
        } else if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else if repeatMode == .all {
            currentIndex = 0
        } else {
            isPlaying = false
            intentPlaying = false
            stateText = "播放完畢"
            updateNowPlaying()
            return
        }
        loadCurrent(autoPlay: true)
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 5 {
            seek(to: 0)
            return
        }
        saveProgress(force: true)
        currentIndex = max(0, currentIndex - 1)
        loadCurrent(autoPlay: true)
    }

    func seek(to time: TimeInterval) {
        let known = displayDuration
        let target = min(max(0, time), known > 0 ? known : time)
        // 已緩衝／已快取位置即時跳，不再彈「正在緩衝」等網絡。
        let alreadyBuffered = target <= playableTime + 1
            || (currentTrack.map { StreamProxy.shared.isCached(track: $0, position: target) } ?? false)
        isBuffering = !alreadyBuffered
        stateText = alreadyBuffered ? "播放中" : "正在跳轉"
        // 取消舊位置暖段，平行預載目標位置分段，seek 不再長時間等。
        if let track = currentTrack {
            StreamProxy.shared.prioritize(track: track, position: target)
        }
        coordinator.seek(time: target)
        currentTime = target
        stallReference = Date()
        stallBytes = StreamProxy.shared.totalDownloadedBytes
        stallPosition = target
        stallPlayable = playableTime
        updateNowPlaying()
    }

    func skip(seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        coordinator.playbackRate = rate
        updateNowPlaying()
    }

    func toggleShuffle() {
        shuffleEnabled.toggle()
        updateNowPlaying()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        updateNowPlaying()
    }

    func showHUD(symbol: String, text: String) {
        hudSymbol = symbol
        hudText = text
        hudClearTask?.cancel()
        hudClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if !Task.isCancelled { self?.hudText = nil }
        }
    }

    /// 雙擊左／右進退，連續雙擊累加秒數。
    func doubleTapSkip(forward: Bool) {
        let now = Date()
        if now.timeIntervalSince(lastSkipTap) > 1.2 { accumulatedSkip = 0 }
        lastSkipTap = now
        accumulatedSkip += forward ? 10 : -10
        skip(seconds: forward ? 10 : -10)
        let total = Int(accumulatedSkip)
        showHUD(symbol: forward ? "goforward.10" : "gobackward.10",
                text: total > 0 ? "+\(total) 秒" : "\(total) 秒")
    }

    /// 系統音量（經 MPVolumeView 的滑桿設定，iOS 沒有公開直接 API）。
    func setSystemVolume(_ value: Float) {
        let volumeView = MPVolumeView(frame: .zero)
        if let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
            slider.value = min(max(value, 0), 1)
        }
    }

    var systemVolume: Float { AVAudioSession.sharedInstance().outputVolume }

    /// 離開 app 時才啟動 PiP（影片播放中）；app 內縮下只用 mini player。
    func startPictureInPictureOnBackground() {
        guard currentTrack?.isVideo == true, isPlaying,
              let layer = coordinator.playerLayer,
              layer.player.pipController != nil, !layer.isPipActive else { return }
        layer.isPipActive = true
    }

    /// 回到前景時收起 PiP 並返回全屏播放器（點按 PiP 回 app 同理）。
    func restoreFromPictureInPicture() {
        guard let layer = coordinator.playerLayer, layer.isPipActive else { return }
        layer.isPipActive = false
        isExpanded = true
    }

    /// 截取當前幀存入相簿（需相簿加入權限；失敗以 HUD 說明，不假裝成功）。
    func captureScreenshot() {
        guard let url = sourceURL, currentTrack?.isVideo == true else {
            showHUD(symbol: "camera", text: "未能截圖")
            return
        }
        let time = currentTime
        Task {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
            do {
                let cgImage = try await generator.image(
                    at: CMTime(seconds: time, preferredTimescale: 600)).image
                let image = UIImage(cgImage: cgImage)
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    showHUD(symbol: "camera", text: "未獲相簿權限")
                    return
                }
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.creationRequestForAsset(from: image)
                }
                showHUD(symbol: "camera.fill", text: "已存入相簿")
            } catch {
                showHUD(symbol: "camera", text: "截圖失敗")
            }
        }
    }

    /// PiP 是否可用（引擎未就緒／FFmpeg 引擎時不可用，圖示應停用變暗，
    /// 不可向用戶顯示內部錯誤紅字）。
    var isPictureInPictureAvailable: Bool {
        coordinator.playerLayer?.player.pipController != nil
    }

    func togglePictureInPicture() {
        guard let layer = coordinator.playerLayer, layer.player.pipController != nil else {
            showHUD(symbol: "pip", text: "子母畫面暫不可用")
            return
        }
        layer.isPipActive.toggle()
    }

    func selectAudioTrack(id: Int) {
        guard let player = coordinator.playerLayer?.player,
              let track = player.tracks(mediaType: .audio).first(where: { Int($0.trackID) == id }) else { return }
        player.select(track: track)
        refreshTracks()
    }

    func selectSubtitleTrack(id: Int?) {
        subtitlesEnabled = id != nil
        if let id, let player = coordinator.playerLayer?.player,
           let track = player.tracks(mediaType: .subtitle).first(where: { Int($0.trackID) == id }) {
            player.select(track: track)
        }
        if !subtitlesEnabled {
            coordinator.subtitleModel.selectedSubtitleInfo = nil
        } else if let subtitleInfo {
            coordinator.subtitleModel.selectedSubtitleInfo = subtitleInfo
        }
        refreshTracks()
    }

    func setSubtitlesEnabled(_ enabled: Bool) {
        subtitlesEnabled = enabled
        if enabled {
            installExternalSubtitleIfNeeded()
            if let subtitleInfo { coordinator.subtitleModel.selectedSubtitleInfo = subtitleInfo }
        } else {
            coordinator.subtitleModel.selectedSubtitleInfo = nil
        }
    }

    func handleStateChanged(layer: KSPlayerLayer, state: KSPlayerState) {
        stateText = stateText(for: state)
        engineName = friendlyEngineName(String(describing: type(of: layer.player)))
        isBuffering = state == .preparing || state == .buffering
        isPlaying = state.isPlaying
        if state == .readyToPlay {
            errorText = nil
            if layer.player.duration.isFinite, layer.player.duration > duration {
                duration = layer.player.duration
            }
            coordinator.playbackRate = playbackRate
            applyResumeIfNeeded()
            installExternalSubtitleIfNeeded()
            refreshTracks()
            updateNowPlaying()
            schedulePrefetch()
        }
        if state == .error {
            intentPlaying = false
            errorText = "播放失敗。請檢查網絡後重試，或改用較小衍生版。"
        }
        updateNowPlaying()
    }

    func handleFinish(error: Error?) {
        if let error {
            // 不把系統原始錯誤碼顯示給用戶。
            _ = error
            errorText = "播放中斷。請檢查網絡後重試。"
            isPlaying = false
            intentPlaying = false
            isBuffering = false
            updateNowPlaying()
            return
        }
        if let track = currentTrack {
            library?.recordProgress(track: track, position: duration, duration: duration, completed: true)
        }
        next(manual: false)
    }

    private func loadCurrent(autoPlay: Bool, resumeOverride: TimeInterval? = nil,
                             preserveRecovery: Bool = false) {
        guard let track = currentTrack else { return }
        if !preserveRecovery { stallStep = 0 }
        prebufferTarget = nil
        stallReference = Date()
        stallBytes = StreamProxy.shared.totalDownloadedBytes
        stallPosition = resumeOverride ?? 0
        stallPlayable = 0
        saveProgress(force: false)
        fillMissingTrackInfo(track)
        errorText = nil
        currentTime = 0
        duration = track.duration ?? 0
        playableTime = 0
        isBuffering = true
        stateText = "正在準備"
        artwork = nil
        artworkTrackID = nil
        subtitleInfo = nil
        installedSubtitleURL = nil
        coordinator.subtitleModel.selectedSubtitleInfo = nil
        pendingResumePosition = resumeOverride ?? library?.resumePosition(for: track) ?? 0
        hasAppliedResume = pendingResumePosition <= 0
        configureEngine(for: track)
        if let local = downloads?.localURL(for: track) ?? cache?.completeLocalURL(for: track) {
            sourceURL = local
            usingProxy = false
        } else if forceDirectNextLoad {
            // 看門狗轉直連：繞過本機代理，播放器直接向 IA 伺服器攞串流。
            forceDirectNextLoad = false
            sourceURL = track.remoteURL
            usingProxy = false
        } else if isAirPlayRoute {
            // AirPlay 時 Apple TV 要直接攞串流，不能用 127.0.0.1 代理地址。
            sourceURL = track.remoteURL
            usingProxy = false
        } else if let proxy = StreamProxy.shared.proxyURL(for: track) {
            sourceURL = proxy
            usingProxy = true
            StreamProxy.shared.prioritize(track: track, position: pendingResumePosition)
        } else {
            sourceURL = track.remoteURL
            usingProxy = false
        }
        options = KoyomiOptions(track: track, resumePosition: pendingResumePosition)
        subtitlesEnabled = library?.settings.subtitlesEnabledByDefault ?? true
        if autoPlay { configureAudioSession() }
        updateNowPlaying()
        loadArtwork(for: track)
        schedulePrefetch()
        if autoPlay {
            intentPlaying = true
            configureAudioSession()
            isPlaying = true
        }
    }

    private func configureEngine(for track: PlayableTrack) {
        KSOptions.deInterlaceAddIdet = false
        KSOptions.canBackgroundPlay = library?.settings.backgroundPlayback ?? true
        let ext = (track.fileName as NSString).pathExtension.lowercased()
        let preferAVPlayer = ["mp4", "m4v", "mov", "mp3", "m4a", "aac"].contains(ext) || (track.remoteURL?.pathExtension.lowercased() == "m3u8")
        if preferAVPlayer {
            KSOptions.firstPlayerType = KSAVPlayer.self
            KSOptions.secondPlayerType = KSMEPlayer.self
        } else {
            KSOptions.firstPlayerType = KSMEPlayer.self
            KSOptions.secondPlayerType = KSAVPlayer.self
        }
    }

    private func applyResumeIfNeeded() {
        guard !hasAppliedResume, pendingResumePosition > 0 else { return }
        hasAppliedResume = true
        coordinator.seek(time: pendingResumePosition)
        currentTime = pendingResumePosition
    }

    private func schedulePrefetch() {
        guard let library, let cache, !queue.isEmpty, currentIndex >= 0 else { return }
        var upcoming: [PlayableTrack] = []
        if shuffleEnabled {
            upcoming = Array(queue.filter { $0.id != currentTrack?.id }.prefix(2))
        } else {
            let start = currentIndex + 1
            if start < queue.count {
                upcoming = Array(queue[start..<min(queue.count, start + 2)])
            } else if repeatMode == .all, let first = queue.first, first.id != currentTrack?.id {
                upcoming = [first]
            }
        }
        cache.prefetch(tracks: upcoming, settings: library.settings, currentTrackID: currentTrack?.id)
        cache.enforceLimit(settings: library.settings, protecting: Set(upcoming.map(\.id)).union(currentTrack.map { [$0.id] } ?? []))
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollPlayer() }
        }
    }

    private func pollPlayer() {
        updateDownloadSpeed()
        guard let layer = coordinator.playerLayer, currentTrack != nil else {
            updateOutputRoute()
            return
        }
        let player = layer.player
        let newEngine = friendlyEngineName(String(describing: type(of: player)))
        if newEngine != engineName {
            engineName = newEngine
            // 引擎 fallback 後由原位置續播。
            if currentTime > 1 { coordinator.seek(time: currentTime) }
            refreshTracks()
        }
        // 只在數值真正改變時才寫入 @Published：舊做法每 0.5 秒全量寫入，
        // 連隊列清單同選單都跟住重繪，捲動疊字、播放窒機。
        let newTime = max(0, player.currentPlaybackTime)
        if abs(newTime - currentTime) >= 0.45 { currentTime = newTime }
        if player.duration.isFinite, player.duration > 0,
           abs(player.duration - duration) >= 0.5 { duration = player.duration }
        let newPlayable = max(0, player.playableTime)
        if abs(newPlayable - playableTime) >= 1 { playableTime = newPlayable }
        let playing = layer.state.isPlaying
        let buffering = layer.state == .preparing || layer.state == .buffering
        let stateChanged = playing != isPlaying || buffering != isBuffering
        if playing != isPlaying { isPlaying = playing }
        if buffering != isBuffering { isBuffering = buffering }
        let newStateText = stateText(for: layer.state)
        if newStateText != stateText { stateText = newStateText }
        saveProgress(force: false)
        // Now Playing 每 5 秒或狀態改變先更新，系統會按速率自行推算進度。
        if stateChanged || Date().timeIntervalSince(lastNowPlayingUpdate) >= 2 {
            lastNowPlayingUpdate = Date()
            updateNowPlaying()
        }
        updateOutputRoute()
        if let target = prebufferTarget {
            let cachedAhead = currentTrack.map {
                StreamProxy.shared.cachedAheadSeconds(track: $0, position: currentTime)
            } ?? 0
            if max(playableTime - currentTime, cachedAhead) >= target
                || (displayDuration > 0 && playableTime >= displayDuration - 1) {
                prebufferTarget = nil
                playCurrent()
            }
        } else {
            checkStallWatchdog()
        }
    }

    /// 緩衝停滯看門狗：播放意圖中、緩衝緊、前方無可用內容，而且下載量／
    /// 播放位置／可播位置長時間無進展（速度跌到接近零），逐步恢復：
    /// 重新預熱 → 轉直連 → 轉較小衍生版；無衍生版就明示原因停低，
    /// 不可以黑畫面無限「正在緩衝」。下載仍有實質進展時不打擾
    /// （例如檔尾 26MiB moov 索引慢速但持續下載緊）。
    private func checkStallWatchdog() {
        guard intentPlaying, let track = currentTrack, track.remoteURL != nil,
              sourceURL?.isFileURL != true else { return }
        let bytes = StreamProxy.shared.totalDownloadedBytes
        let progressed = bytes - stallBytes > 256 * 1024
            || currentTime > stallPosition + 0.5
            || playableTime > stallPlayable + 0.5
        if progressed {
            stallBytes = bytes
            stallPosition = currentTime
            stallPlayable = playableTime
            stallReference = Date()
            if playableTime > currentTime + 2 { stallStep = 0 }
            return
        }
        guard isBuffering || playableTime <= currentTime + 1 else { return }
        let threshold: TimeInterval = stallStep == 0 ? 12 : (stallStep == 1 ? 15 : 20)
        guard Date().timeIntervalSince(stallReference) >= threshold else { return }
        stallReference = Date()
        stallBytes = bytes
        stallPosition = currentTime
        stallPlayable = playableTime
        switch stallStep {
        case 0:
            stallStep = 1
            StreamProxy.shared.prioritize(track: track, position: currentTime)
            showHUD(symbol: "arrow.clockwise", text: "正在重新連接")
        case 1:
            stallStep = 2
            if usingProxy {
                forceDirectNextLoad = true
                showHUD(symbol: "antenna.radiowaves.left.and.right", text: "已轉直連播放")
                loadCurrent(autoPlay: true, resumeOverride: currentTime, preserveRecovery: true)
            } else {
                switchToDerivativeOrFail(track)
            }
        default:
            stallStep = 3
            switchToDerivativeOrFail(track)
        }
    }

    private func switchToDerivativeOrFail(_ track: PlayableTrack) {
        let position = currentTime
        Task {
            let detail = try? await ArchiveAPI.shared.itemDetail(identifier: track.identifier)
            await MainActor.run {
                guard currentTrack?.id == track.id else { return }
                if let detail,
                   let file = detail.playableFiles.first(where: { $0.name == track.fileName })
                    ?? detail.playableFiles.first(where: { $0.stem == (track.fileName as NSString).deletingPathExtension.lowercased() }),
                   let derivative = TrackFactory.track(detail: detail, file: file, quality: .derivative),
                   derivative.fileName != track.fileName {
                    queue[currentIndex] = derivative
                    showHUD(symbol: "arrow.down.circle", text: "已轉較小衍生版")
                    loadCurrent(autoPlay: true, resumeOverride: position, preserveRecovery: true)
                } else {
                    // 無衍生版可轉（例如 Aniplex 只有 5.65GB 原檔）：
                    // 明示停低俾用戶重試，不無限緩衝。
                    intentPlaying = false
                    isBuffering = false
                    isPlaying = false
                    errorText = "網絡速度不足，未能起播。請檢查網絡後重試。"
                    showHUD(symbol: "wifi.exclamationmark", text: "未能起播")
                    updateNowPlaying()
                }
            }
        }
    }

    /// track 缺時長／大小時（舊歷史紀錄等）向 IA metadata 補回真值，
    /// 不顯示「長度未知」。
    private func fillMissingTrackInfo(_ track: PlayableTrack) {
        guard track.duration == nil || track.size == nil else { return }
        Task {
            guard let detail = try? await ArchiveAPI.shared.itemDetail(identifier: track.identifier),
                  let file = detail.files.first(where: { $0.name == track.fileName }) else { return }
            await MainActor.run {
                guard queue.indices.contains(currentIndex), queue[currentIndex].id == track.id else { return }
                if queue[currentIndex].duration == nil { queue[currentIndex].duration = file.length }
                if queue[currentIndex].size == nil { queue[currentIndex].size = file.size }
                if let length = file.length, length > duration { duration = length }
            }
        }
    }

    private func updateDownloadSpeed() {
        let bytes = StreamProxy.shared.totalDownloadedBytes
        let now = Date()
        if let last = lastSpeedSample {
            let elapsed = now.timeIntervalSince(last.date)
            if elapsed >= 0.9 {
                let instant = Double(max(0, bytes - last.bytes)) / elapsed
                let smoothed = downloadSpeed == 0 ? instant : downloadSpeed * 0.55 + instant * 0.45
                if abs(smoothed - downloadSpeed) > 1024 { downloadSpeed = smoothed }
                lastSpeedSample = (bytes, now)
            }
        } else {
            lastSpeedSample = (bytes, now)
        }
    }

    private func saveProgress(force: Bool) {
        guard let track = currentTrack, duration > 0, currentTime > 0 else { return }
        guard force || Date().timeIntervalSince(lastProgressSave) >= 5 else { return }
        lastProgressSave = Date()
        library?.recordProgress(track: track, position: currentTime, duration: duration)
    }

    private func refreshTracks() {
        guard let player = coordinator.playerLayer?.player else { return }
        audioTracks = player.tracks(mediaType: .audio).map {
            TrackOption(id: Int($0.trackID), name: $0.name.isEmpty ? "音軌 \($0.trackID)" : $0.name, isEnabled: $0.isEnabled)
        }
        subtitleTracks = player.tracks(mediaType: .subtitle).map {
            TrackOption(id: Int($0.trackID), name: $0.name.isEmpty ? "字幕軌 \($0.trackID)" : $0.name, isEnabled: $0.isEnabled)
        }
    }

    private func installExternalSubtitleIfNeeded() {
        guard subtitlesEnabled, let track = currentTrack, let url = track.subtitleURL else { return }
        guard installedSubtitleURL != url else {
            if let subtitleInfo { coordinator.subtitleModel.selectedSubtitleInfo = subtitleInfo }
            return
        }
        let dataSource = URLSubtitleDataSouce(urls: [url])
        coordinator.subtitleModel.addSubtitle(dataSouce: dataSource)
        subtitleInfo = dataSource.infos.first
        installedSubtitleURL = url
        coordinator.subtitleModel.selectedSubtitleInfo = subtitleInfo
    }

    /// 音訊工作階段：只在真正播放時啟用，類別不變時不重複設定。
    /// 舊做法在 app 啟動及每次播放都以 longFormAudio policy 加選項重設，
    /// 與 KSPlayer 自己的設定衝突，彈出 OSStatus -50 紅字但其實播到。
    /// 現在失敗時退回最簡單類別重試，永不把原始錯誤顯示給用戶。
    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        let isVideo = currentTrack?.isVideo ?? false
        if audioSessionConfiguredForVideo != isVideo {
            let mode: AVAudioSession.Mode = isVideo ? .moviePlayback : .default
            do {
                try session.setCategory(.playback, mode: mode, options: [.allowAirPlay, .allowBluetoothA2DP])
                audioSessionConfiguredForVideo = isVideo
            } catch {
                do {
                    try session.setCategory(.playback, mode: .default)
                    audioSessionConfiguredForVideo = isVideo
                } catch {
                    // 保持現有類別繼續播放，不打擾用戶。
                }
            }
        }
        try? session.setActive(true)
    }

    private var isAirPlayRoute: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    private func observeAudioSession() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            Task { @MainActor in self?.handleInterruption(notification) }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            Task { @MainActor in
                guard let self else { return }
                self.updateOutputRoute()
                if self.isAirPlayRoute, self.usingProxy, self.currentTrack != nil {
                    // 切到 AirPlay：換直連地址並保留位置，Apple TV 先攞到串流。
                    self.usingProxy = false
                    self.loadCurrent(autoPlay: self.intentPlaying, resumeOverride: self.currentTime)
                }
                if let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable,
                   self.outputSymbol == "iphone" {
                    // 耳機／DAC 被拔出時先暫停，避免突然由喇叭大聲播放。
                    self.pause()
                }
            }
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying { pause() }
        case .ended:
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if wasPlayingBeforeInterruption && options.contains(.shouldResume) {
                configureAudioSession()
                playCurrent()
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    private func registerRemoteCommands() {
        guard !remoteCommandsRegistered else { return }
        remoteCommandsRegistered = true
        UIApplication.shared.beginReceivingRemoteControlEvents()
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = true
        center.skipBackwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.preferredIntervals = [15]
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackRateCommand.isEnabled = true
        center.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 0.75, 1, 1.25, 1.5, 2]
        center.changeShuffleModeCommand.isEnabled = true
        center.changeRepeatModeCommand.isEnabled = true
        center.stopCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playCurrent() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in self?.skip(seconds: interval) }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
            Task { @MainActor in self?.skip(seconds: -interval) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.setRate(event.playbackRate) }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            Task { @MainActor in
                self?.shuffleEnabled = event.shuffleType != .off
                self?.schedulePrefetch()
                self?.updateNowPlaying()
            }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            Task { @MainActor in
                switch event.repeatType {
                case .off: self?.repeatMode = .off
                case .one: self?.repeatMode = .one
                case .all: self?.repeatMode = .all
                @unknown default: self?.repeatMode = .off
                }
                self?.updateNowPlaying()
            }
            return .success
        }
        center.stopCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.creator ?? track.itemTitle,
            MPMediaItemPropertyAlbumTitle: track.itemTitle,
            MPMediaItemPropertyMediaType: track.isVideo ? MPNowPlayingInfoMediaType.video.rawValue : MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: intentPlaying ? Double(playbackRate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playbackRate),
            MPNowPlayingInfoPropertyPlaybackQueueIndex: max(0, currentIndex),
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        if displayDuration > 0 { info[MPMediaItemPropertyPlaybackDuration] = displayDuration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = intentPlaying ? .playing : .paused
    }

    private func loadArtwork(for track: PlayableTrack) {
        guard let url = track.coverURL else { return }
        artworkTrackID = track.id
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = CoverImageLoader.downsample(data: data, targetPixels: 1024) else { return }
            await MainActor.run {
                guard artworkTrackID == track.id else { return }
                artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                updateNowPlaying()
            }
        }
    }

    private func updateOutputRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let output = outputs.first else {
            if outputDescription != "未知輸出" { outputDescription = "未知輸出" }
            if outputSymbol != "speaker.wave.2" { outputSymbol = "speaker.wave.2" }
            return
        }
        let description: String
        let symbol: String
        switch output.portType {
        case .builtInSpeaker:
            description = "iPhone 喇叭"; symbol = "iphone"
        case .headphones:
            description = output.portName.isEmpty ? "有線耳機" : output.portName; symbol = "headphones"
        case .usbAudio:
            description = output.portName.isEmpty ? "USB DAC" : output.portName; symbol = "hifispeaker"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            description = output.portName.isEmpty ? "藍牙裝置" : output.portName; symbol = "bluetooth"
        case .airPlay:
            description = output.portName.isEmpty ? "AirPlay 裝置" : output.portName; symbol = "airplayaudio"
        case .HDMI:
            description = output.portName.isEmpty ? "HDMI" : output.portName; symbol = "tv"
        case .carAudio:
            description = output.portName.isEmpty ? "汽車音響" : output.portName; symbol = "car"
        default:
            description = output.portName.isEmpty ? "音訊輸出" : output.portName; symbol = "speaker.wave.2"
        }
        if description != outputDescription { outputDescription = description }
        if symbol != outputSymbol { outputSymbol = symbol }
    }

    private func friendlyEngineName(_ raw: String) -> String {
        if raw.contains("KSAVPlayer") { return "AVPlayer" }
        if raw.contains("KSMEPlayer") { return "FFmpeg" }
        return raw
    }

    private func stateText(for state: KSPlayerState) -> String {
        switch state {
        case .initialized: return "尚未載入"
        case .preparing: return "正在準備"
        case .readyToPlay: return "可以播放"
        case .buffering: return "正在緩衝"
        case .bufferFinished: return "播放中"
        case .paused: return "已暫停"
        case .playedToTheEnd: return "播放完畢"
        case .error: return "播放錯誤"
        }
    }
}
