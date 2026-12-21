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

enum ExploreRoute: Hashable {
    case item(ArchiveItemSummary, String?)
    case identifier(String, String?)
    case collection(String)
    case uploader(String)
    case rawSearch(String)
}

struct ExploreView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var path: [ExploreRoute] = []
    @State private var query = ""
    @State private var kind: MediaKind = .all
    @State private var sort: ArchiveSort = .relevance
    @State private var items: [ArchiveItemSummary] = []
    @State private var page = 0
    @State private var total = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var linkNotice: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var generation = 0
    @State private var suppressNextQueryChange = false
    @State private var hasSearched = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    Picker("媒體類型", selection: $kind) {
                        ForEach(MediaKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("排序", selection: $sort) {
                        ForEach(ArchiveSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if hasSearched {
                        Text("共 \(total) 個項目，已載入 \(items.count) 個")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在載入").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let linkNotice {
                    Section {
                        Label(linkNotice, systemImage: "link.badge.plus")
                            .foregroundStyle(.orange)
                    }
                }
                if let identifier = ArchiveLinkParser.identifierSuggestion(query) {
                    Section {
                        Button {
                            open(.identifier(identifier, nil))
                        } label: {
                            Label("直接開啟項目 \(identifier)", systemImage: "arrow.up.forward.app")
                        }
                    }
                }
                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                        Button("重新載入") { scheduleSearch(immediate: true) }
                    }
                }
                if items.isEmpty && !isLoading && errorText == nil && hasSearched {
                    Section {
                        ContentUnavailableView("找不到項目", systemImage: "magnifyingglass",
                                               description: Text("沒有符合完整關鍵字的影片或音樂。請更改關鍵字或媒體類型。"))
                    }
                }
                Section(query.trimmingCharacters(in: .whitespaces).isEmpty ? "熱門探索" : "搜尋結果") {
                    ForEach(items) { item in
                        NavigationLink(value: ExploreRoute.item(item, nil)) {
                            itemRow(item)
                        }
                    }
                    if hasMore {
                        Button {
                            loadMore()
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
            .transaction { transaction in
                // 避免清單內容更換時與篩選／排序列產生重疊殘影動畫。
                transaction.animation = nil
            }
            .navigationTitle("探索")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜尋關鍵字，或貼上 Internet Archive 連結")
            .navigationDestination(for: ExploreRoute.self) { route in
                destination(route)
            }
            .refreshable { await load(reset: true) }
            .task {
                if !hasSearched { await load(reset: true) }
            }
            .onChange(of: query) { _, newValue in handleQueryChange(newValue) }
            .onChange(of: kind) { _, _ in scheduleSearch(immediate: true) }
            .onChange(of: sort) { _, _ in scheduleSearch(immediate: true) }
        }
    }

    @ViewBuilder
    private func destination(_ route: ExploreRoute) -> some View {
        switch route {
        case .item(let summary, let fileName):
            ItemDetailView(summary: summary, highlightFileName: fileName)
        case .identifier(let identifier, let fileName):
            IdentifierResolverView(identifier: identifier, highlightFileName: fileName)
        case .collection(let identifier):
            ArchiveListView(title: "集合", baseQuery: "collection:\"\(identifier)\"")
        case .uploader(let user):
            ArchiveListView(title: "@\(user) 的項目", baseQuery: "uploader:@\(user)")
        case .rawSearch(let rawQuery):
            ArchiveListView(title: "搜尋結果", baseQuery: rawQuery)
        }
    }

    private func itemRow(_ item: ArchiveItemSummary) -> some View {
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

    private func handleQueryChange(_ newValue: String) {
        if suppressNextQueryChange {
            suppressNextQueryChange = false
            return
        }
        if let destination = ArchiveLinkParser.parse(newValue) {
            searchTask?.cancel()
            generation += 1
            isLoading = false
            switch destination {
            case .item(let identifier, let fileName):
                linkNotice = nil
                open(.identifier(identifier, fileName))
            case .collection(let identifier):
                linkNotice = nil
                open(.collection(identifier))
            case .uploader(let user):
                linkNotice = nil
                open(.uploader(user))
            case .search(let rawQuery):
                linkNotice = nil
                if rawQuery.contains(":") {
                    open(.rawSearch(rawQuery))
                } else {
                    suppressNextQueryChange = true
                    query = rawQuery
                    scheduleSearch(immediate: true)
                }
            case .invalid(let message):
                linkNotice = message
            }
            return
        }
        linkNotice = nil
        scheduleSearch()
    }

    private func open(_ route: ExploreRoute) {
        suppressNextQueryChange = true
        query = ""
        path.append(route)
    }

    private func scheduleSearch(immediate: Bool = false) {
        searchTask?.cancel()
        generation += 1
        let scheduledGeneration = generation
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled, scheduledGeneration == generation else { return }
            }
            await load(reset: true, expectedGeneration: scheduledGeneration)
        }
    }

    private func loadMore() {
        guard !isLoading, hasMore else { return }
        let currentGeneration = generation
        searchTask = Task {
            await load(reset: false, expectedGeneration: currentGeneration)
        }
    }

    private func load(reset: Bool, expectedGeneration: Int? = nil) async {
        let loadGeneration: Int
        if let expectedGeneration {
            loadGeneration = expectedGeneration
        } else {
            generation += 1
            loadGeneration = generation
        }
        let querySnapshot = query
        let kindSnapshot = kind
        let sortSnapshot = sort
        let nextPage = reset ? 1 : page + 1
        isLoading = true
        do {
            let result = try await ArchiveAPI.shared.search(query: querySnapshot, kind: kindSnapshot,
                                                            sort: sortSnapshot, page: nextPage)
            guard loadGeneration == generation, !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                if reset {
                    items = result.items
                } else {
                    let existing = Set(items.map(\.identifier))
                    items.append(contentsOf: result.items.filter { !existing.contains($0.identifier) })
                }
                page = result.page
                total = result.total
                hasMore = result.hasMore
                errorText = nil
                hasSearched = true
                isLoading = false
            }
        } catch {
            guard loadGeneration == generation else { return }
            if Self.isCancellation(error) {
                // 取消舊請求不是錯誤，不顯示。
                return
            }
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                errorText = items.isEmpty
                    ? "載入失敗：\(error.localizedDescription)"
                    : "載入失敗，現顯示先前結果：\(error.localizedDescription)"
                isLoading = false
            }
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }
}

/// 貼上連結或直接輸入 identifier 時，先讀 metadata 分辨項目與集合，再原生呈現。
struct IdentifierResolverView: View {
    var identifier: String
    var highlightFileName: String?
    @State private var detail: ArchiveItemDetail?
    @State private var errorText: String?
    @State private var isLoading = true

    var body: some View {
        Group {
            if let detail {
                if detail.mediaType == "collection" {
                    ArchiveListView(title: detail.title, baseQuery: "collection:\"\(detail.identifier)\"")
                } else {
                    ItemDetailView(summary: detail.summary, highlightFileName: highlightFileName, preloadedDetail: detail)
                }
            } else if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在開啟項目").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("無法開啟", systemImage: "exclamationmark.triangle",
                                       description: Text(errorText ?? "找不到此項目。"))
            }
        }
        .navigationTitle(detail?.title ?? identifier)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        errorText = nil
        do {
            detail = try await ArchiveAPI.shared.itemDetail(identifier: identifier)
        } catch {
            if !ExploreView.isCancellation(error) {
                errorText = "找不到項目「\(identifier)」或載入失敗：\(error.localizedDescription)"
            }
        }
        isLoading = false
    }
}

/// 集合／上載者／搜尋連結的原生清單，可篩選、排序及分頁。
struct ArchiveListView: View {
    var title: String
    var baseQuery: String
    @EnvironmentObject private var library: LibraryStore
    @State private var kind: MediaKind = .all
    @State private var sort: ArchiveSort = .downloads
    @State private var items: [ArchiveItemSummary] = []
    @State private var page = 0
    @State private var total = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var generation = 0
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                Picker("媒體類型", selection: $kind) {
                    ForEach(MediaKind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("排序", selection: $sort) {
                    ForEach(ArchiveSort.allCases) { Text($0.rawValue).tag($0) }
                }
                Text("共 \(total) 個項目，已載入 \(items.count) 個")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    Button("重新載入") { schedule(immediate: true) }
                }
            }
            if items.isEmpty && !isLoading && errorText == nil {
                Section {
                    ContentUnavailableView("找不到項目", systemImage: "magnifyingglass",
                                           description: Text("此清單沒有符合條件的影片或音樂。"))
                }
            }
            Section {
                ForEach(items) { item in
                    NavigationLink(value: ExploreRoute.item(item, nil)) {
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
                        loadMore()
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
        .transaction { transaction in transaction.animation = nil }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(reset: true) }
        .task { if items.isEmpty { await load(reset: true) } }
        .onChange(of: kind) { _, _ in schedule(immediate: true) }
        .onChange(of: sort) { _, _ in schedule(immediate: true) }
    }

    private func schedule(immediate: Bool) {
        searchTask?.cancel()
        generation += 1
        let scheduled = generation
        searchTask = Task {
            await load(reset: true, expectedGeneration: scheduled)
        }
    }

    private func loadMore() {
        guard !isLoading, hasMore else { return }
        let current = generation
        searchTask = Task { await load(reset: false, expectedGeneration: current) }
    }

    private func load(reset: Bool, expectedGeneration: Int? = nil) async {
        let loadGeneration: Int
        if let expectedGeneration {
            loadGeneration = expectedGeneration
        } else {
            generation += 1
            loadGeneration = generation
        }
        let kindSnapshot = kind
        let sortSnapshot = sort
        let nextPage = reset ? 1 : page + 1
        isLoading = true
        do {
            let result = try await ArchiveAPI.shared.search(baseQuery: baseQuery, kind: kindSnapshot,
                                                            sort: sortSnapshot, page: nextPage)
            guard loadGeneration == generation, !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.animation = nil
            withTransaction(transaction) {
                if reset {
                    items = result.items
                } else {
                    let existing = Set(items.map(\.identifier))
                    items.append(contentsOf: result.items.filter { !existing.contains($0.identifier) })
                }
                page = result.page
                total = result.total
                hasMore = result.hasMore
                errorText = nil
                isLoading = false
            }
        } catch {
            guard loadGeneration == generation else { return }
            if ExploreView.isCancellation(error) { return }
            errorText = items.isEmpty
                ? "載入失敗：\(error.localizedDescription)"
                : "載入失敗，現顯示先前結果：\(error.localizedDescription)"
            isLoading = false
        }
    }
}

struct ItemDetailView: View {
    var summary: ArchiveItemSummary
    var highlightFileName: String? = nil
    var preloadedDetail: ArchiveItemDetail? = nil
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var downloads: DownloadManager
    @State private var detail: ArchiveItemDetail?
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var playlistTrack: PlayableTrack?
    @State private var showAllFiles = false

    init(summary: ArchiveItemSummary, highlightFileName: String? = nil, preloadedDetail: ArchiveItemDetail? = nil) {
        self.summary = summary
        self.highlightFileName = highlightFileName
        self.preloadedDetail = preloadedDetail
        _detail = State(initialValue: preloadedDetail)
    }

    private func isHighlighted(_ file: ArchiveFile) -> Bool {
        guard let highlightFileName else { return false }
        return file.name == highlightFileName || file.displayName == (highlightFileName as NSString).lastPathComponent
    }

    var body: some View {
        ScrollViewReader { proxy in
        List {
            if let detail {
                header(detail)
                if highlightFileName != nil,
                   let highlighted = detail.files.first(where: { isHighlighted($0) }) {
                    Section("連結指定檔案") {
                        Text(highlighted.displayName).font(.subheadline)
                        if let track = TrackFactory.track(detail: detail, file: highlighted, quality: library.settings.streamingQuality) {
                            Button {
                                player.play(track: track)
                            } label: {
                                Label("播放此檔案", systemImage: "play.fill")
                            }
                        } else {
                            Text(highlighted.isPrivate ? "此檔案受限制，不可播放或下載。" : "此檔案不是可播放的影片或音樂。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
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
        .onChange(of: detail?.identifier) { _, _ in
            scrollToHighlighted(proxy)
        }
        .task(id: detail?.identifier) {
            scrollToHighlighted(proxy)
        }
        }
    }

    private func scrollToHighlighted(_ proxy: ScrollViewProxy) {
        guard let detail, let file = detail.files.first(where: { isHighlighted($0) }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo("file-\(file.name)", anchor: .center)
            }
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
            LabeledContent("項目編號", value: detail.identifier)
            if let creator = detail.creator { LabeledContent("創作者", value: creator) }
            if let date = detail.date { LabeledContent("日期", value: date) }
            if let language = detail.language { LabeledContent("語言", value: language) }
            if !detail.collections.isEmpty { LabeledContent("所屬集合", value: detail.collections.joined(separator: "、")) }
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
        .listRowBackground(isHighlighted(file) ? Color.accentColor.opacity(0.18) : nil)
        .id("file-\(file.name)")
    }

    private func load() async {
        isLoading = true
        errorText = nil
        do {
            detail = try await ArchiveAPI.shared.itemDetail(identifier: summary.identifier)
        } catch {
            if !ExploreView.isCancellation(error) {
                errorText = "載入失敗：\(error.localizedDescription)"
            }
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
