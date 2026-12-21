import ImageIO
import SwiftUI
import UIKit

struct CoverImage: View {
    var url: URL?
    var fallbackURL: URL?
    var size: CGFloat = 64
    @EnvironmentObject private var library: LibraryStore
    @State private var image: UIImage?
    @State private var failed = false

    private var targetPixels: Int {
        let multiplier: CGFloat = library.settings.highQualityThumbnails ? 3 : 2
        return min(1024, max(128, Int(size * multiplier)))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if failed {
                placeholder
            } else {
                ZStack {
                    Color.secondary.opacity(0.12)
                    ProgressView().controlSize(.small)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
        .task(id: "\(url?.absoluteString ?? "")|\(fallbackURL?.absoluteString ?? "")|\(targetPixels)") {
            await load()
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            Image(systemName: "photo").foregroundStyle(.secondary)
        }
    }

    private func load() async {
        failed = false
        if let url, let loaded = await CoverImageLoader.shared.image(url: url, targetPixels: targetPixels) {
            image = loaded
            return
        }
        if let fallbackURL, fallbackURL != url,
           let loaded = await CoverImageLoader.shared.image(url: fallbackURL, targetPixels: targetPixels) {
            image = loaded
            return
        }
        failed = true
    }
}

actor CoverImageLoader {
    static let shared = CoverImageLoader()
    private var cache: [String: UIImage] = [:]
    private var order: [String] = []

    func image(url: URL, targetPixels: Int) async -> UIImage? {
        let key = "\(url.absoluteString)|\(targetPixels)"
        if let cached = cache[key] { return cached }
        var request = URLRequest(url: url)
        request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .returnCacheDataElseLoad
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              let image = Self.downsample(data: data, targetPixels: targetPixels) else { return nil }
        cache[key] = image
        order.append(key)
        while order.count > 160 {
            let old = order.removeFirst()
            cache[old] = nil
        }
        return image
    }

    nonisolated static func downsample(data: Data, targetPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetPixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }
}

struct ExploreView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var query = ""
    @State private var kind: MediaKind = .all
    @State private var sort: ArchiveSort = .downloads
    @State private var items: [ArchiveItemSummary] = []
    @State private var page = 0
    @State private var total = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("媒體類型", selection: $kind) {
                        ForEach(MediaKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("排序", selection: $sort) {
                        ForEach(ArchiveSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if total > 0 {
                        Text("共 \(total) 個項目，已載入 \(items.count) 個")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                        Button("重新載入") { Task { await load(reset: true) } }
                    }
                }
                if items.isEmpty && !isLoading && errorText == nil {
                    Section {
                        ContentUnavailableView("找不到項目", systemImage: "magnifyingglass", description: Text("請更改關鍵字或媒體類型。"))
                    }
                }
                Section(query.isEmpty ? "熱門探索" : "搜尋結果") {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            HStack(spacing: 12) {
                                CoverImage(url: item.coverURL, size: 64)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.headline).lineLimit(2)
                                    Text([item.creator, item.year, item.mediaType == "audio" ? "音樂" : "影片"].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Label(Formatters.count(item.downloads), systemImage: "arrow.down.circle")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    library.toggleFavorite(item: item)
                                } label: {
                                    Image(systemName: library.isFavorite(itemID: item.identifier) ? "heart.fill" : "heart")
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(library.isFavorite(itemID: item.identifier) ? "取消收藏" : "收藏")
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    if hasMore {
                        Button {
                            Task { await load(reset: false) }
                        } label: {
                            HStack {
                                Spacer()
                                if isLoading { ProgressView() } else { Text("載入更多") }
                                Spacer()
                            }
                        }
                        .disabled(isLoading)
                    }
                }
            }
            .navigationTitle("探索")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜尋標題、創作者或關鍵字")
            .navigationDestination(for: ArchiveItemSummary.self) { item in
                ItemDetailView(summary: item)
            }
            .refreshable { await load(reset: true) }
            .overlay {
                if isLoading && items.isEmpty { ProgressView("正在載入") }
            }
            .task {
                if items.isEmpty { await load(reset: true) }
            }
            .onChange(of: query) { _, _ in scheduleSearch() }
            .onChange(of: kind) { _, _ in scheduleSearch(immediate: true) }
            .onChange(of: sort) { _, _ in scheduleSearch(immediate: true) }
        }
    }

    private func scheduleSearch(immediate: Bool = false) {
        searchTask?.cancel()
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
            }
            await load(reset: true)
        }
    }

    private func load(reset: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        errorText = nil
        let nextPage = reset ? 1 : page + 1
        do {
            let result = try await ArchiveAPI.shared.search(query: query, kind: kind, sort: sort, page: nextPage)
            if reset {
                items = result.items
            } else {
                let existing = Set(items.map(\.identifier))
                items.append(contentsOf: result.items.filter { !existing.contains($0.identifier) })
            }
            page = result.page
            total = result.total
            hasMore = result.hasMore
        } catch {
            errorText = error.localizedDescription
        }
        isLoading = false
    }
}

struct ItemDetailView: View {
    var summary: ArchiveItemSummary
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var downloads: DownloadManager
    @State private var detail: ArchiveItemDetail?
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var playlistTrack: PlayableTrack?
    @State private var showAllFiles = false

    var body: some View {
        List {
            if let detail {
                header(detail)
                actions(detail)
                if let description = detail.description {
                    Section("簡介") {
                        Text(description).font(.body)
                    }
                }
                metadata(detail)
                files(detail)
            } else if isLoading {
                HStack { Spacer(); ProgressView("正在載入詳情"); Spacer() }
            } else if let errorText {
                ContentUnavailableView("無法載入", systemImage: "exclamationmark.triangle", description: Text(errorText))
                Button("重新載入") { Task { await load() } }
            }
        }
        .navigationTitle(summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { if detail == nil { await load() } }
        .refreshable { await load() }
        .sheet(item: $playlistTrack) { track in
            PlaylistPickerView(track: track)
        }
    }

    private func header(_ detail: ArchiveItemDetail) -> some View {
        Section {
            HStack(alignment: .top, spacing: 16) {
                CoverImage(url: detail.bestCoverURL, fallbackURL: detail.coverURL, size: 112)
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail.title).font(.title3.bold())
                    if let creator = detail.creator { Text(creator).foregroundStyle(.secondary) }
                    Text([detail.date, detail.language, detail.mediaType].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if detail.isRestricted {
                        Label("受限制項目", systemImage: "lock.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private func actions(_ detail: ArchiveItemDetail) -> some View {
        Section {
            let tracks = TrackFactory.preferredTracks(detail: detail, quality: library.settings.streamingQuality)
            HStack {
                Button {
                    player.play(tracks: tracks)
                } label: {
                    Label("全部播放", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(tracks.isEmpty)
                Button {
                    player.enqueue(tracks)
                } label: {
                    Label("加入隊列", systemImage: "text.append")
                }
                .buttonStyle(.bordered)
                .disabled(tracks.isEmpty)
                Button {
                    library.toggleFavorite(item: detail.summary)
                } label: {
                    Image(systemName: library.isFavorite(itemID: detail.identifier) ? "heart.fill" : "heart")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("收藏項目")
            }
            if tracks.isEmpty {
                Text(detail.isRestricted ? "此項目受限制，沒有可公開播放的檔案。" : "沒有找到可播放的影片或音樂檔案。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("串流質素：\(library.settings.streamingQuality.rawValue)。自動模式優先使用較小衍生版。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func metadata(_ detail: ArchiveItemDetail) -> some View {
        Section("資料") {
            LabeledContent("Identifier", value: detail.identifier)
            if let creator = detail.creator { LabeledContent("創作者", value: creator) }
            if let date = detail.date { LabeledContent("日期", value: date) }
            if let language = detail.language { LabeledContent("語言", value: language) }
            if !detail.collections.isEmpty { LabeledContent("Collection", value: detail.collections.joined(separator: "、")) }
            LabeledContent("檔案總數", value: "\(detail.files.count)")
            LabeledContent("可播放檔案", value: "\(detail.playableFiles.count)")
            LabeledContent("字幕檔案", value: "\(detail.subtitleFiles.count)")
        }
    }

    private func files(_ detail: ArchiveItemDetail) -> some View {
        let playable = detail.playableFiles
        let others = detail.files.filter { !$0.isPlayable }
        return Group {
            Section("可播放檔案") {
                if playable.isEmpty {
                    Text("沒有可公開播放的檔案。").foregroundStyle(.secondary)
                }
                ForEach(playable) { file in
                    fileRow(detail: detail, file: file)
                }
            }
            if !detail.subtitleFiles.isEmpty {
                Section("字幕檔案") {
                    ForEach(detail.subtitleFiles) { file in
                        fileRow(detail: detail, file: file)
                    }
                }
            }
            Section {
                DisclosureGroup("其他檔案（\(others.count)）", isExpanded: $showAllFiles) {
                    ForEach(others) { file in
                        fileRow(detail: detail, file: file)
                    }
                }
            }
        }
    }

    private func fileRow(detail: ArchiveItemDetail, file: ArchiveFile) -> some View {
        let track = TrackFactory.track(detail: detail, file: file, quality: library.settings.streamingQuality)
        return HStack(spacing: 12) {
            Image(systemName: file.isSubtitle ? "captions.bubble" : file.isAudio ? "music.note" : file.isVideo ? "film" : "doc")
                .frame(width: 28)
                .foregroundStyle(file.isPrivate ? .orange : .accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.displayName).font(.subheadline).lineLimit(2)
                Text([file.format ?? file.fileExtension.uppercased(), file.sourceLabel, Formatters.bytes(file.size), file.length.map(Formatters.duration)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if file.isPrivate {
                    Text("受限制，不可播放或下載").font(.caption.bold()).foregroundStyle(.orange)
                }
            }
            Spacer()
            if let track {
                Button {
                    player.play(track: track)
                } label: {
                    Image(systemName: "play.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放 \(file.displayName)")
                Menu {
                    Button("加入隊列", systemImage: "text.append") { player.enqueue([track]) }
                    Button("加入播放清單", systemImage: "music.note.list") { playlistTrack = track }
                    Button(library.isFavorite(trackID: track.id) ? "取消收藏" : "收藏檔案", systemImage: "heart") {
                        library.toggleFavorite(track: track)
                    }
                    if downloads.record(for: track)?.state == .completed {
                        Label("已下載", systemImage: "checkmark.circle.fill")
                    } else {
                        Button("下載離線", systemImage: "arrow.down.circle") { downloads.download(track: track) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多操作")
            }
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        isLoading = true
        errorText = nil
        do {
            detail = try await ArchiveAPI.shared.itemDetail(identifier: summary.identifier)
        } catch {
            errorText = error.localizedDescription
        }
        isLoading = false
    }
}

struct PlaylistPickerView: View {
    var track: PlayableTrack
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("加入現有清單") {
                    if library.playlists.isEmpty {
                        Text("尚未建立播放清單。").foregroundStyle(.secondary)
                    }
                    ForEach(library.playlists) { playlist in
                        Button {
                            library.add(track: track, to: playlist.id)
                            dismiss()
                        } label: {
                            HStack {
                                Text(playlist.name)
                                Spacer()
                                Text("\(playlist.tracks.count) 首／集").foregroundStyle(.secondary)
                                if playlist.tracks.contains(where: { $0.id == track.id }) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                }
                            }
                        }
                    }
                }
                Section("建立新清單") {
                    TextField("清單名稱", text: $newName)
                    Button("建立並加入") {
                        library.createPlaylist(name: newName)
                        if let playlist = library.playlists.first(where: { $0.name == newName.trimmingCharacters(in: .whitespacesAndNewlines) }) {
                            library.add(track: track, to: playlist.id)
                        }
                        dismiss()
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("加入播放清單")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}
