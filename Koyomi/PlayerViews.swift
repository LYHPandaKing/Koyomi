import AVKit
import KSPlayer
import SwiftUI

struct PlayerSurfaceView: View {
    @EnvironmentObject private var player: PlayerController

    var body: some View {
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
                    CoverImage(url: track.coverURL, size: player.isExpanded ? 180 : 44)
                        .shadow(radius: 12)
                }
                .allowsHitTesting(false)
            }
            if player.subtitlesEnabled {
                subtitleOverlay
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
            if player.isBuffering {
                VStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text(player.stateText).font(.caption.bold()).foregroundStyle(.white)
                }
                .padding(12)
                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: player.isExpanded ? 16 : 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(player.currentTrack.map { "正在播放 \($0.title)" } ?? "播放器")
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
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(radius: 8, y: 2)
            .sheet(isPresented: $showOutput) { OutputDeviceView() }
        }
    }
}

struct ExpandedPlayerView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: LibraryStore
    @State private var seekValue: Double = 0
    @State private var isSeeking = false
    @State private var showOutput = false
    @State private var showQueue = false

    var body: some View {
        if let track = player.currentTrack, player.isExpanded {
            VStack(spacing: 14) {
                HStack {
                    Button { player.isExpanded = false } label: {
                        Image(systemName: "chevron.down.circle.fill").font(.title2)
                    }
                    .accessibilityLabel("收起播放器")
                    Spacer()
                    VStack(spacing: 2) {
                        Text(track.itemTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text("\(player.engineName) · \(track.format ?? "")\(track.isDerivative ? " · 衍生版" : " · 原檔")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        library.toggleFavorite(track: track)
                    } label: {
                        Image(systemName: library.isFavorite(trackID: track.id) ? "heart.fill" : "heart")
                    }
                    .accessibilityLabel("收藏目前檔案")
                }

                Color.clear
                    .frame(maxWidth: 900)
                    .aspectRatio(16 / 9, contentMode: .fit)

                VStack(spacing: 4) {
                    Text(track.title).font(.title3.bold()).multilineTextAlignment(.center).lineLimit(2)
                    Text(track.creator ?? track.itemTitle).foregroundStyle(.secondary).lineLimit(1)
                    Text(player.bufferStatusText).font(.caption).foregroundStyle(.secondary)
                    if let error = player.errorText {
                        Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                }

                seekBar
                mainControls
                secondaryControls
            }
            .padding()
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(.systemBackground))
            .sheet(isPresented: $showOutput) { OutputDeviceView() }
            .sheet(isPresented: $showQueue) { QueueView() }
        }
    }

    private var seekBar: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(get: { isSeeking ? seekValue : player.currentTime }, set: { seekValue = $0 }),
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        isSeeking = true
                        seekValue = player.currentTime
                    } else {
                        player.seek(to: seekValue)
                        isSeeking = false
                    }
                }
            )
            .disabled(player.duration <= 0)
            .accessibilityLabel("播放進度")
            HStack {
                Text(Formatters.duration(isSeeking ? seekValue : player.currentTime))
                Spacer()
                Text("緩衝至 \(Formatters.duration(player.playableTime))")
                Spacer()
                Text(Formatters.duration(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var mainControls: some View {
        HStack(spacing: 24) {
            Button { player.previous() } label: { Image(systemName: "backward.fill") }
                .accessibilityLabel("上一首／集")
            Button { player.skip(seconds: -15) } label: { Image(systemName: "gobackward.15") }
                .accessibilityLabel("後退 15 秒")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 58))
            }
            .accessibilityLabel(player.isPlaying ? "暫停" : "播放")
            Button { player.skip(seconds: 15) } label: { Image(systemName: "goforward.15") }
                .accessibilityLabel("前進 15 秒")
            Button { player.next() } label: { Image(systemName: "forward.fill") }
                .accessibilityLabel("下一首／集")
        }
        .font(.title2)
    }

    private var secondaryControls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                Button { player.toggleShuffle() } label: {
                    Label("隨機", systemImage: "shuffle")
                        .foregroundStyle(player.shuffleEnabled ? Color.accentColor : Color.primary)
                }
                Button { player.cycleRepeat() } label: {
                    Label(player.repeatMode.rawValue, systemImage: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(player.repeatMode == .off ? Color.primary : Color.accentColor)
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
                    Label("\(player.playbackRate.formatted()) 倍", systemImage: "speedometer")
                }
                Button { player.setSubtitlesEnabled(!player.subtitlesEnabled) } label: {
                    Label("字幕", systemImage: player.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble")
                }
                trackMenu
                Button { player.togglePictureInPicture() } label: {
                    Label("子母畫面", systemImage: "rectangle.on.rectangle")
                }
                Button { showOutput = true } label: {
                    Label(player.outputDescription, systemImage: player.outputSymbol)
                }
                Button { showQueue = true } label: {
                    Label("隊列", systemImage: "list.bullet")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 4)
        }
    }

    private var trackMenu: some View {
        Menu {
            if !player.audioTracks.isEmpty {
                Section("音軌") {
                    ForEach(player.audioTracks) { track in
                        Button {
                            player.selectAudioTrack(id: track.id)
                        } label: {
                            if track.isEnabled { Label(track.name, systemImage: "checkmark") } else { Text(track.name) }
                        }
                    }
                }
            }
            Section("字幕軌") {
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
            }
        } label: {
            Label("軌道", systemImage: "slider.horizontal.3")
        }
    }
}

struct QueueView: View {
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, track in
                    HStack(spacing: 12) {
                        CoverImage(url: track.coverURL, size: 44)
                        VStack(alignment: .leading) {
                            Text(track.title).lineLimit(1)
                            Text(track.creator ?? track.itemTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if index == player.currentIndex {
                            Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "pause.circle.fill")
                                .foregroundStyle(.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        player.play(tracks: player.queue, startIndex: index)
                        dismiss()
                    }
                }
                .onDelete { offsets in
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
                .onMove { offsets, destination in
                    let currentID = player.currentTrack?.id
                    player.queue.move(fromOffsets: offsets, toOffset: destination)
                    if let currentID, let index = player.queue.firstIndex(where: { $0.id == currentID }) {
                        player.currentIndex = index
                    }
                }
            }
            .navigationTitle("播放隊列")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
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
