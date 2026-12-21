import AVFoundation
import AVKit
import KSPlayer
import MediaPlayer
import SwiftUI
import UIKit

final class KoyomiOptions: KSOptions {
    init(track: PlayableTrack, resumePosition: TimeInterval) {
        super.init()
        // KSPlayer 2.3.4 的 interlace detector 已知有整數溢出問題，必須保持關閉。
        autoDeInterlace = false
        videoFilters.removeAll { $0 == "idet" || $0.hasPrefix("idet=") }
        // 較低的起播門檻減少 LTE 首次等待；向前緩衝仍保留，避免播數秒便停頓。
        preferredForwardBufferDuration = track.isVideo ? 4 : 3
        maxBufferDuration = track.isVideo ? 60 : 45
        isAccurateSeek = false
        isSeekedAutoPlay = true
        autoSelectEmbedSubtitle = true
        canStartPictureInPictureAutomaticallyFromInline = true
        registerRemoteControll = false
        startPlayTime = resumePosition
        userAgent = "Koyomi/0.2 (iOS; Internet Archive client)"
    }

    override func filter(log: String) {
        // 不執行 2.3.4 的 interlace detector。
    }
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
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var playableTime: TimeInterval = 0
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
    @Published var sourceURL: URL?
    @Published var options: KoyomiOptions?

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
    private var installedSubtitleURL: URL?

    var currentTrack: PlayableTrack? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    var bufferedAhead: TimeInterval { max(0, playableTime - currentTime) }
    var bufferStatusText: String {
        if errorText != nil { return "播放錯誤" }
        if isBuffering { return "正在緩衝，已緩衝至 \(Formatters.duration(playableTime))" }
        if currentTrack == nil { return "未播放" }
        return "已緩衝至 \(Formatters.duration(playableTime))，前方約 \(Int(bufferedAhead.rounded())) 秒"
    }

    func configure(library: LibraryStore, downloads: DownloadManager, cache: StreamCacheManager) {
        self.library = library
        self.downloads = downloads
        self.cache = cache
        subtitlesEnabled = library.settings.subtitlesEnabledByDefault
        configureAudioSession()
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
        configureAudioSession()
        coordinator.playerLayer?.play()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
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
        let target = min(max(0, time), duration > 0 ? duration : time)
        isBuffering = true
        stateText = "正在跳轉"
        coordinator.seek(time: target)
        currentTime = target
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

    func togglePictureInPicture() {
        guard let layer = coordinator.playerLayer, layer.player.pipController != nil else {
            errorText = "目前引擎未提供子母畫面控制器。"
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
            duration = max(duration, layer.player.duration)
            coordinator.playbackRate = playbackRate
            applyResumeIfNeeded()
            installExternalSubtitleIfNeeded()
            refreshTracks()
            updateNowPlaying()
            schedulePrefetch()
        }
        if state == .error {
            errorText = "播放失敗。請檢查網絡，或改用較小衍生版再試。"
        }
        updateNowPlaying()
    }

    func handleFinish(error: Error?) {
        if let error {
            errorText = error.localizedDescription
            isPlaying = false
            isBuffering = false
            updateNowPlaying()
            return
        }
        if let track = currentTrack {
            library?.recordProgress(track: track, position: duration, duration: duration, completed: true)
        }
        next(manual: false)
    }

    private func loadCurrent(autoPlay: Bool) {
        guard let track = currentTrack else { return }
        saveProgress(force: false)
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
        pendingResumePosition = library?.resumePosition(for: track) ?? 0
        hasAppliedResume = pendingResumePosition <= 0
        configureEngine(for: track)
        sourceURL = downloads?.localURL(for: track) ?? cache?.completeLocalURL(for: track) ?? track.remoteURL
        options = KoyomiOptions(track: track, resumePosition: pendingResumePosition)
        subtitlesEnabled = library?.settings.subtitlesEnabledByDefault ?? true
        updateNowPlaying()
        loadArtwork(for: track)
        schedulePrefetch()
        if autoPlay {
            // KSVideoPlayer 建立或切換 URL 後自動播放；此處亦確保音訊工作階段已啟用。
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
        currentTime = max(0, player.currentPlaybackTime)
        if player.duration > 0 { duration = player.duration }
        playableTime = max(0, player.playableTime)
        isPlaying = layer.state.isPlaying
        isBuffering = layer.state == .preparing || layer.state == .buffering
        stateText = stateText(for: layer.state)
        saveProgress(force: false)
        updateNowPlaying()
        updateOutputRoute()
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

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [.allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            errorText = "無法啟用音訊工作階段：\(error.localizedDescription)"
        }
    }

    private func observeAudioSession() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            Task { @MainActor in self?.handleInterruption(notification) }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            Task { @MainActor in
                guard let self else { return }
                self.updateOutputRoute()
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
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playbackRate),
            MPNowPlayingInfoPropertyPlaybackQueueIndex: max(0, currentIndex),
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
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
            outputDescription = "未知輸出"
            outputSymbol = "speaker.wave.2"
            return
        }
        switch output.portType {
        case .builtInSpeaker:
            outputDescription = "iPhone 喇叭"
            outputSymbol = "iphone"
        case .headphones:
            outputDescription = output.portName.isEmpty ? "有線耳機" : output.portName
            outputSymbol = "headphones"
        case .usbAudio:
            outputDescription = output.portName.isEmpty ? "USB DAC" : output.portName
            outputSymbol = "hifispeaker"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            outputDescription = output.portName.isEmpty ? "藍牙裝置" : output.portName
            outputSymbol = "bluetooth"
        case .airPlay:
            outputDescription = output.portName.isEmpty ? "AirPlay" : "AirPlay · \(output.portName)"
            outputSymbol = "airplayaudio"
        case .HDMI:
            outputDescription = output.portName.isEmpty ? "HDMI" : output.portName
            outputSymbol = "tv"
        case .carAudio:
            outputDescription = output.portName.isEmpty ? "汽車音響" : output.portName
            outputSymbol = "car"
        default:
            outputDescription = output.portName.isEmpty ? "音訊輸出" : output.portName
            outputSymbol = "speaker.wave.2"
        }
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
