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
            } else {
                // 即時顯示佔位，不無限轉圈；圖片到先換上。
                placeholder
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
        // 細圖先顯示，高清封面到再升級，避免長時間空白。
        if let fallbackURL, fallbackURL != url,
           let small = await CoverImageLoader.shared.image(url: fallbackURL, targetPixels: min(targetPixels, 256)) {
            image = small
        }
        if let url, let loaded = await CoverImageLoader.shared.image(url: url, targetPixels: targetPixels) {
            image = loaded
            return
        }
        if image == nil { failed = true }
    }
}

actor CoverImageLoader {
    static let shared = CoverImageLoader()
    private var cache: [String: UIImage] = [:]
    private var order: [String] = []
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    private var diskFolder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let folder = base.appendingPathComponent("KoyomiCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func diskURL(key: String) -> URL {
        var hash: UInt64 = 1469598103934665603
        for byte in key.utf8 { hash ^= UInt64(byte); hash = hash &* 1099511628211 }
        return diskFolder.appendingPathComponent(String(hash, radix: 16))
    }

    func image(url: URL, targetPixels: Int) async -> UIImage? {
        let key = "\(url.absoluteString)|\(targetPixels)"
        if let cached = cache[key] { return cached }
        if let task = inFlight[key] { return await task.value }
        let task = Task<UIImage?, Never> { [self] in
            await fetch(url: url, targetPixels: targetPixels, key: key)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    private func fetch(url: URL, targetPixels: Int, key: String) async -> UIImage? {
        let fileURL = diskURL(key: key)
        if let data = try? Data(contentsOf: fileURL),
           let image = Self.downsample(data: data, targetPixels: targetPixels) {
            store(image, key: key)
            return image
        }
        var request = URLRequest(url: url)
        request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              data.count <= 10_000_000,
              let image = Self.downsample(data: data, targetPixels: targetPixels) else { return nil }
        try? data.write(to: fileURL, options: [.atomic])
        store(image, key: key)
        return image
    }

    private func store(_ image: UIImage, key: String) {
        if cache[key] == nil { order.append(key) }
        cache[key] = image
        while order.count > 80 {
            let old = order.removeFirst()
            cache[old] = nil
        }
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
                    if hasSearched && !isLoading {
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
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    RegionRecommendationsView { item in
                        open(.item(item, nil))
                    }
                }
                Section(query.trimmingCharacters(in: .whitespaces).isEmpty ? "全球熱門" : "搜尋結果") {
                    if isLoading && items.isEmpty {
                        ForEach(0..<6, id: \.self) { _ in
                            HStack(spacing: 12) {
                                RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12))
                                    .frame(width: 64, height: 64)
                                VStack(alignment: .leading, spacing: 8) {
                                    RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.12)).frame(height: 14)
                                    RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.08)).frame(width: 140, height: 11)
                                }
                            }
                            .padding(.vertical, 4)
                            .redacted(reason: .placeholder)
                        }
                    }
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
            ArchiveListView(title: "@\(ArchiveUploaderQuery.normalizedAccount(user)) 的項目",
                            baseQuery: ArchiveUploaderQuery.primary(account: user),
                            fallbackQuery: ArchiveUploaderQuery.fallback(account: user),
                            restrictToMedia: false)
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
        // 新查詢即時進入載入狀態，不再顯示舊總數／舊結果冒充。
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            items = []
            total = 0
            hasMore = false
            errorText = nil
            isLoading = true
            hasSearched = true
        }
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
        CrashReporter.noteOpenedItem(identifier)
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
    var fallbackQuery: String? = nil
    var restrictToMedia: Bool = true
    @State private var activeBaseQuery: String?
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
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在載入").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("共 \(total) 個項目，已載入 \(items.count) 個")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            items = []
            total = 0
            hasMore = false
            errorText = nil
            isLoading = true
        }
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
            var result = try await ArchiveAPI.shared.search(baseQuery: activeBaseQuery ?? baseQuery,
                                                            kind: kindSnapshot,
                                                            sort: sortSnapshot, page: nextPage,
                                                            restrictToMedia: restrictToMedia)
            if reset, result.total == 0, let fallbackQuery, activeBaseQuery == nil {
                let fallbackResult = try await ArchiveAPI.shared.search(baseQuery: fallbackQuery,
                                                                        kind: kindSnapshot,
                                                                        sort: sortSnapshot, page: 1,
                                                                        restrictToMedia: restrictToMedia)
                if fallbackResult.total > 0 {
                    activeBaseQuery = fallbackQuery
                    result = fallbackResult
                }
            }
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
    @State private var folderPath: [String] = []
    @State private var didInitFolder = false
    @State private var expandedGroups: Set<String> = []
    // 大項目（數千檔）預先喺背景建索引同分組，body 只讀現成結果，
    // 絕不喺每次重繪全量 filter／排序／計封面（build 9 閃退根源方向）。
    @State private var context: TrackFactory.Context?
    @State private var allTracks: [PlayableTrack] = []
    @State private var level: LevelContents?
    @State private var visibleCount = 50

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
            // 先用搜尋已有資料即時呈現，檔案清單背景補上，不等 metadata 先出畫面。
            header
            if let detail {
                if highlightFileName != nil,
                   let highlighted = detail.files.first(where: { isHighlighted($0) }) {
                    Section("連結指定檔案") {
                        Text(highlighted.displayName).font(.subheadline)
                        if context?.track(file: highlighted, quality: library.settings.streamingQuality) != nil {
                            Button {
                                playSeries(detail: detail, file: highlighted)
                            } label: {
                                Label("播放此檔案", systemImage: "play.fill")
                            }
                        } else {
                            Text(highlighted.isPrivate ? "此檔案受限制，不可播放或下載。" : "此檔案不是可播放的影片或音樂。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if context == nil {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("正在整理 \(detail.files.count) 個檔案").foregroundStyle(.secondary)
                        }
                    }
                } else {
                actions(detail)
                if let description = detail.description {
                    Section("簡介") {
                        Text(description).font(.body)
                    }
                }
                metadata(detail)
                files(detail)
                }
            } else if isLoading {
                Section {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在載入檔案清單").foregroundStyle(.secondary)
                    }
                }
            } else if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    Button("重新載入") { Task { await load() } }
                }
            }
        }
        .transaction { transaction in transaction.animation = nil }
        .navigationTitle(summary.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { if detail == nil { await load() } else { initFolderIfNeeded(); prepare() } }
        .refreshable { await load() }
        .sheet(item: $playlistTrack) { track in
            PlaylistPickerView(track: track)
        }
        .onChange(of: detail?.identifier) { _, _ in
            initFolderIfNeeded()
            scrollToHighlighted(proxy)
            prepare()
        }
        .onChange(of: folderPath) { _, _ in
            visibleCount = 50
            prepareLevel()
        }
        .onChange(of: library.settings.streamingQuality) { _, _ in prepare() }
        }
    }

    private func prepare() {
        guard let detail else { return }
        let quality = library.settings.streamingQuality
        let path = folderPath
        Task.detached(priority: .userInitiated) {
            let ctx = TrackFactory.Context(detail: detail)
            let tracks = ctx.preferredTracks(quality: quality)
            let lvl = Self.computeLevel(detail: detail, folderPath: path)
            await MainActor.run {
                guard self.detail?.identifier == detail.identifier else { return }
                context = ctx
                allTracks = tracks
                level = lvl
            }
        }
    }

    private func prepareLevel() {
        guard let detail else { return }
        let path = folderPath
        Task.detached(priority: .userInitiated) {
            let lvl = Self.computeLevel(detail: detail, folderPath: path)
            await MainActor.run {
                guard self.folderPath == path else { return }
                level = lvl
            }
        }
    }

    private func initFolderIfNeeded() {
        guard !didInitFolder, let detail else { return }
        didInitFolder = true
        if let highlighted = detail.files.first(where: { isHighlighted($0) }) {
            folderPath = highlighted.folderPath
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

    private var header: some View {
        Section {
            HStack(alignment: .top, spacing: 16) {
                CoverImage(url: context?.coverURLString.flatMap(URL.init(string:)) ?? summary.coverURL,
                           fallbackURL: summary.coverURL, size: 112)
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail?.title ?? summary.title).font(.title3.bold())
                    if let creator = detail?.creator ?? summary.creator {
                        Text(creator).foregroundStyle(.secondary)
                    }
                    Text([detail?.date ?? summary.date,
                          detail?.language,
                          detail?.mediaTypeLabel ?? (summary.mediaType == "audio" ? "音樂" : "影片")]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if detail?.isRestricted == true {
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
            let tracks = allTracks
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
            LabeledContent("可播放檔案", value: "\(context?.playable.count ?? 0)")
            LabeledContent("字幕檔案", value: "\(context?.subtitleCount ?? 0)")
        }
    }

    // MARK: - Folder 瀏覽

    private struct FolderEntry: Identifiable {
        var name: String
        var playableCount: Int
        var totalSize: Int64
        var id: String { name }
    }

    private struct LevelContents {
        var folders: [FolderEntry] = []
        var files: [ArchiveFile] = []
    }

    /// 目前層 folder 統計同直接檔案，背景計算；只計數唔複製成個子樹陣列。
    private static func computeLevel(detail: ArchiveItemDetail, folderPath: [String]) -> LevelContents {
        var counts: [String: (playable: Int, size: Int64)] = [:]
        var direct: [ArchiveFile] = []
        for file in detail.files {
            let path = file.folderPath
            guard path.count >= folderPath.count,
                  Array(path.prefix(folderPath.count)) == folderPath else { continue }
            if path.count == folderPath.count {
                direct.append(file)
            } else {
                var entry = counts[path[folderPath.count]] ?? (0, 0)
                if file.isPlayable { entry.playable += 1 }
                entry.size += file.size ?? 0
                counts[path[folderPath.count]] = entry
            }
        }
        let folders = counts.keys
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { FolderEntry(name: $0, playableCount: counts[$0]?.playable ?? 0, totalSize: counts[$0]?.size ?? 0) }
        return LevelContents(folders: folders, files: direct)
    }

    @ViewBuilder
    private func files(_ detail: ArchiveItemDetail) -> some View {
        let level = level ?? LevelContents()
        if !folderPath.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button("全部檔案") { folderPath = [] }
                        ForEach(Array(folderPath.enumerated()), id: \.offset) { index, component in
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                            Button(component) {
                                folderPath = Array(folderPath.prefix(index + 1))
                            }
                            .fontWeight(index == folderPath.count - 1 ? .bold : .regular)
                        }
                    }
                    .font(.subheadline)
                }
                Button {
                    folderPath.removeLast()
                } label: {
                    Label("返回上一層", systemImage: "chevron.left")
                }
            }
        }
        if !level.folders.isEmpty {
            Section(folderPath.isEmpty ? "資料夾" : "子資料夾") {
                ForEach(Array(level.folders.prefix(visibleCount))) { folder in
                    Button {
                        folderPath.append(folder.name)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(folder.name).font(.subheadline.bold()).foregroundStyle(.primary)
                                Text("\(folder.playableCount) 個可播放檔案 · \(Formatters.bytes(folder.totalSize))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
                if level.folders.count > visibleCount {
                    Button("載入更多資料夾（尚餘 \(level.folders.count - visibleCount) 個）") { visibleCount += 50 }
                }
            }
        }
        let playable = level.files.filter(\.isPlayable)
        let subtitles = level.files.filter { $0.isSubtitle && !$0.isPrivate }
        let others = level.files.filter { !$0.isPlayable && !$0.isSubtitle }
        if folderPath.isEmpty && level.folders.isEmpty && playable.count > 40 {
            groupedFiles(detail: detail, playable: playable)
        } else if !playable.isEmpty {
            Section("可播放檔案") {
                ForEach(Array(playable.prefix(visibleCount))) { file in
                    fileRow(detail: detail, file: file)
                }
                if playable.count > visibleCount {
                    Button("載入更多檔案（尚餘 \(playable.count - visibleCount) 個）") { visibleCount += 50 }
                }
            }
        } else if level.folders.isEmpty && (context?.playable.isEmpty ?? true) {
            Section("可播放檔案") {
                Text("沒有可公開播放的檔案。").foregroundStyle(.secondary)
            }
        }
        if !subtitles.isEmpty {
            Section("字幕檔案") {
                ForEach(Array(subtitles.prefix(visibleCount))) { file in
                    fileRow(detail: detail, file: file)
                }
                if subtitles.count > visibleCount {
                    Button("載入更多字幕（尚餘 \(subtitles.count - visibleCount) 個）") { visibleCount += 50 }
                }
            }
        }
        if !others.isEmpty {
            Section {
                DisclosureGroup("其他檔案（\(others.count)）", isExpanded: $showAllFiles) {
                    ForEach(Array(others.prefix(visibleCount))) { file in
                        fileRow(detail: detail, file: file)
                    }
                    if others.count > visibleCount {
                        Button("載入更多檔案（尚餘 \(others.count - visibleCount) 個）") { visibleCount += 50 }
                    }
                }
            }
        }
    }

    /// 無 folder 但檔案眾多時按系列分組摺疊，展開先渲染該組。
    @ViewBuilder
    private func groupedFiles(detail: ArchiveItemDetail, playable: [ArchiveFile]) -> some View {
        let groups = Dictionary(grouping: playable) { TrackFactory.seriesPrefix($0.displayName) }
        let keys = groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if keys.count > 1 {
            Section("可播放檔案") {
                ForEach(keys, id: \.self) { key in
                    let groupFiles = (groups[key] ?? []).sorted {
                        $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    }
                    DisclosureGroup(isExpanded: Binding(
                        get: { expandedGroups.contains(key) },
                        set: { expanded in
                            if expanded { expandedGroups.insert(key) } else { expandedGroups.remove(key) }
                        }
                    )) {
                        ForEach(groupFiles) { file in
                            fileRow(detail: detail, file: file)
                        }
                    } label: {
                        HStack {
                            Image(systemName: "folder").foregroundStyle(Color.accentColor)
                            Text(key.isEmpty ? "其他" : key).font(.subheadline.bold())
                            Spacer()
                            Text("\(groupFiles.count) 個檔案").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } else {
            // 分不到系列就分段摺疊，每段 30 個，避免一次渲染全部。
            Section("可播放檔案") {
                ForEach(Array(stride(from: 0, to: playable.count, by: 30)), id: \.self) { start in
                    let chunk = Array(playable[start..<min(start + 30, playable.count)])
                    let key = "chunk-\(start)"
                    DisclosureGroup(isExpanded: Binding(
                        get: { expandedGroups.contains(key) || start == 0 },
                        set: { expanded in
                            if expanded { expandedGroups.insert(key) } else { expandedGroups.remove(key) }
                        }
                    )) {
                        ForEach(chunk) { file in
                            fileRow(detail: detail, file: file)
                        }
                    } label: {
                        Text("第 \(start + 1)–\(start + chunk.count) 個檔案").font(.subheadline.bold())
                    }
                }
            }
        }
    }

    private func playSeries(detail: ArchiveItemDetail, file: ArchiveFile) {
        guard let context else { return }
        let folder = file.folderPath
        var series: [PlayableTrack]
        if !folder.isEmpty {
            series = allTracks.filter { track in
                let parts = track.fileName.split(separator: "/").map(String.init)
                return parts.count > 1 && Array(parts.dropLast()) == folder
            }
        } else {
            let prefix = TrackFactory.seriesPrefix(file.displayName)
            series = allTracks.filter { TrackFactory.seriesPrefix(($0.fileName as NSString).lastPathComponent) == prefix }
        }
        if series.isEmpty { series = allTracks }
        let chosen = context.preferredFile(for: file, quality: library.settings.streamingQuality) ?? file
        let index = series.firstIndex { $0.fileName == chosen.name }
            ?? series.firstIndex { ($0.fileName as NSString).deletingPathExtension.lowercased() == chosen.stem }
            ?? 0
        player.play(tracks: series, startIndex: index)
    }

    private func fileRow(detail: ArchiveItemDetail, file: ArchiveFile) -> some View {
        let track = context?.track(file: file, quality: library.settings.streamingQuality)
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
                    playSeries(detail: detail, file: file)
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
        CrashReporter.noteOpenedItem(summary.identifier)
        isLoading = true
        errorText = nil
        do {
            detail = try await ArchiveAPI.shared.itemDetail(identifier: summary.identifier)
            initFolderIfNeeded()
            prepare()
        } catch {
            if !ExploreView.isCancellation(error) {
                errorText = "檔案清單載入失敗，請檢查網絡後重試。"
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
