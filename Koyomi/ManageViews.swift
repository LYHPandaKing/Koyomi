import SwiftUI
import UniformTypeIdentifiers

// MARK: - 我的上載（管理清單）

struct MyUploadsManageView: View {
    @EnvironmentObject private var upload: UploadManager
    @State private var items: [ArchiveItemSummary] = []
    @State private var page = 0
    @State private var total = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var generation = 0
    @State private var searchText = ""
    @State private var sort: ArchiveSort = .newest
    @State private var selectedCollection: String?
    @State private var overallTotal = 0
    @State private var collectionCounts: [String: Int] = [:]
    @State private var activeBaseQuery: String?

    private var accountName: String? {
        guard let session = upload.loginSession else { return nil }
        if !session.screenName.isEmpty && !session.screenName.contains("@") {
            return session.screenName
        }
        return nil
    }

    private var baseQuery: String? {
        guard let accountName else { return nil }
        let primary = activeBaseQuery ?? ArchiveUploaderQuery.primary(account: accountName)
        if let selectedCollection {
            let escaped = selectedCollection.replacingOccurrences(of: "\"", with: "\\\"")
            return "\(primary) AND collection:\"\(escaped)\""
        }
        return primary
    }

    /// 已載入項目出現過的 collection，按數量多至少排列。
    private var knownCollections: [String] {
        collectionCounts.keys.sorted {
            let lhs = collectionCounts[$0] ?? 0, rhs = collectionCounts[$1] ?? 0
            if lhs != rhs { return lhs > rhs }
            return $0 < $1
        }
    }

    private var visibleItems: [ArchiveItemSummary] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.identifier.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            Section {
                Text("帳戶：\(upload.accountName ?? "已登入") · 共 \(total) 個項目，已載入 \(items.count) 個")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("排序", selection: $sort) {
                    Text("最新上載").tag(ArchiveSort.newest)
                    Text("最舊上載").tag(ArchiveSort.oldest)
                    Text("標題").tag(ArchiveSort.title)
                    Text("下載量").tag(ArchiveSort.downloads)
                }
                .onChange(of: sort) { _, _ in Task { await load(reset: true) } }
                if !knownCollections.isEmpty {
                    Picker("所屬集合", selection: $selectedCollection) {
                        Text("全部集合（\(overallTotal)）").tag(String?.none)
                        ForEach(knownCollections, id: \.self) { collection in
                            Text("\(ArchiveUploaderQuery.collectionDisplayName(collection))（\(collectionCounts[collection] ?? 0)）")
                                .tag(String?.some(collection))
                        }
                    }
                    .onChange(of: selectedCollection) { _, _ in Task { await load(reset: true) } }
                }
            }
            if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    Button("重新載入") { Task { await load(reset: true) } }
                }
            }
            if visibleItems.isEmpty && !isLoading && errorText == nil {
                Section {
                    ContentUnavailableView("尚未有上載項目", systemImage: "tray",
                                           description: Text("登入帳戶上載的項目會顯示在此。剛上載的項目處理期間可能尚未出現，請稍後下拉重新整理。"))
                }
            }
            Section("我的上載") {
                ForEach(visibleItems) { item in
                    NavigationLink {
                        ManageItemView(summary: item)
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: item.coverURL, size: 56)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.headline).lineLimit(2)
                                Text(item.identifier).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                Text([item.collections.isEmpty ? nil : item.collections.map(ArchiveUploaderQuery.collectionDisplayName).joined(separator: "、"),
                                      item.addedDate.map { "上載 \(String($0.prefix(10)))" },
                                      item.downloads.map { "下載 \($0)" }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if hasMore && searchText.isEmpty {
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
        .transaction { $0.animation = nil }
        .navigationTitle("我的上載")
        .searchable(text: $searchText, prompt: "搜尋自己的項目")
        .refreshable { await load(reset: true) }
        .overlay {
            if isLoading && items.isEmpty { ProgressView("正在載入") }
        }
        .task { if items.isEmpty { await load(reset: true) } }
    }

    private func load(reset: Bool) async {
        guard let baseQuery else {
            errorText = "尚未登入。"
            return
        }
        if reset { generation += 1 }
        let loadGeneration = generation
        let nextPage = reset ? 1 : page + 1
        isLoading = true
        do {
            var result = try await ArchiveAPI.shared.search(baseQuery: baseQuery, kind: .all,
                                                            sort: sort, page: nextPage, rows: 100,
                                                            restrictToMedia: false)
            // 主查詢回 0 時改用 screenname 後備查詢（帳戶名大小寫或舊帳戶格式差異）。
            if reset, result.total == 0, selectedCollection == nil, let accountName,
               activeBaseQuery == nil {
                let fallback = ArchiveUploaderQuery.fallback(account: accountName)
                let fallbackResult = try await ArchiveAPI.shared.search(baseQuery: fallback, kind: .all,
                                                                        sort: sort, page: 1, rows: 100,
                                                                        restrictToMedia: false)
                if fallbackResult.total > 0 {
                    activeBaseQuery = fallback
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
                if selectedCollection == nil { overallTotal = result.total }
                hasMore = result.hasMore
                errorText = nil
                isLoading = false
            }
            if reset { await refreshCollectionCounts() }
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

extension MyUploadsManageView {
    /// 以 count 查詢取得各 collection 的真實數量（不限已載入頁面）。
    fileprivate func refreshCollectionCounts() async {
        guard let accountName else { return }
        let primary = activeBaseQuery ?? ArchiveUploaderQuery.primary(account: accountName)
        var distinct: [String] = []
        for item in items {
            for collection in item.collections where !distinct.contains(collection) {
                distinct.append(collection)
            }
        }
        guard !distinct.isEmpty else { return }
        var counts: [String: Int] = [:]
        for collection in distinct {
            let escaped = collection.replacingOccurrences(of: "\"", with: "\\\"")
            if let count = try? await ArchiveAPI.shared.count(
                baseQuery: "\(primary) AND collection:\"\(escaped)\"") {
                counts[collection] = count
            }
        }
        if !counts.isEmpty { collectionCounts.merge(counts) { _, new in new } }
    }
}

// MARK: - 自己項目管理

struct ManageItemView: View {
    var summary: ArchiveItemSummary
    @EnvironmentObject private var upload: UploadManager
    @State private var detail: ArchiveItemDetail?
    @State private var loadError: String?
    @State private var isBusy = false
    @State private var statusText: String?

    // metadata 編輯
    @State private var title = ""
    @State private var creator = ""
    @State private var descriptionText = ""
    @State private var date = ""
    @State private var language = ""
    @State private var subjects = ""
    @State private var collection = ""
    @State private var showMetadataConfirm = false

    // 檔案操作
    @State private var fileToDelete: ArchiveFile?
    @State private var showFileImporter = false
    @State private var pendingUploadURL: URL?
    @State private var uploadFolder = ""
    @State private var showOverwriteConfirm = false

    // 危險區
    @State private var visibleFileCount = 50
    @State private var totalSize: Int64 = 0
    @State private var coverURL: URL?
    @State private var typedIdentifier = ""
    @State private var showDeleteAllConfirm = false

    private var isMine: Bool {
        guard let session = upload.loginSession else { return false }
        // 與「我的上載」同一判斷：_uploader_useritem 為 @<帳戶名小寫>，
        // detail 的 uploader 則是電郵；兩者任一吻合即本人項目。
        let account = ArchiveUploaderQuery.normalizedAccount(session.screenName)
        let candidates: Set<String> = [account, "@\(account)",
                                       session.screenName.lowercased(),
                                       session.email.lowercased()]
        let owners = [summary.uploader, detail?.uploader]
            .compactMap { $0?.lowercased() }
        if !owners.isEmpty {
            return owners.contains { candidates.contains($0) }
        }
        // 清單本身以 _uploader_useritem 查詢取得；沒有上載者資料時仍視為本人項目，
        // 真正權限由 IA 伺服器把關，失敗會顯示原因。
        return true
    }

    var body: some View {
        List {
            if let detail {
                Section {
                    HStack(spacing: 12) {
                        CoverImage(url: coverURL, size: 64)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(detail.title).font(.headline).lineLimit(2)
                            Text(detail.identifier).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text("\(detail.files.count) 個檔案 · \(Formatters.bytes(totalSize))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink {
                        ItemDetailView(summary: detail.summary)
                    } label: {
                        Label("在播放器開啟此項目", systemImage: "play.rectangle")
                    }
                }
                if !isMine {
                    Section {
                        Label("此項目不屬於目前登入帳戶，只能查看，不能管理。",
                              systemImage: "lock")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    metadataSection(detail)
                    filesSection(detail)
                    dangerSection(detail)
                }
            } else if let loadError {
                Section {
                    Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    Button("重新載入") { Task { await load() } }
                }
            } else {
                Section { ProgressView("正在載入項目") }
            }
            if let statusText {
                Section {
                    Text(statusText).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("管理項目")
        .refreshable { await load() }
        .task { if detail == nil { await load() } }
        .overlay { if isBusy { ProgressView("正在處理").padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        .confirmationDialog("確認儲存 metadata 變更？", isPresented: $showMetadataConfirm, titleVisibility: .visible) {
            Button("儲存變更") { Task { await saveMetadata() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(metadataChangeSummary)
        }
        .confirmationDialog("刪除檔案？", isPresented: Binding(get: { fileToDelete != nil },
                                                              set: { if !$0 { fileToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("永久刪除", role: .destructive) {
                if let fileToDelete { Task { await delete(file: fileToDelete) } }
                fileToDelete = nil
            }
            Button("取消", role: .cancel) { fileToDelete = nil }
        } message: {
            if let fileToDelete {
                Text("將永久刪除「\(fileToDelete.name)」（\(Formatters.bytes(fileToDelete.size))）及其衍生檔案，公開連結即失效，不可復原。")
            }
        }
        .confirmationDialog("覆寫同名檔案？", isPresented: $showOverwriteConfirm, titleVisibility: .visible) {
            Button("覆寫上載", role: .destructive) { Task { await performUpload() } }
            Button("取消", role: .cancel) { pendingUploadURL = nil }
        } message: {
            Text("項目內已有同名檔案「\(pendingRemotePath)」，上載會永久覆寫原檔，不可復原。")
        }
        .confirmationDialog("刪除全部檔案？", isPresented: $showDeleteAllConfirm, titleVisibility: .visible) {
            Button("永久刪除全部檔案", role: .destructive) { Task { await deleteAllFiles() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("將永久刪除「\(summary.identifier)」內所有可刪除檔案，公開連結即失效，不可復原。項目外殼仍會存在，刪除整個項目須向 Internet Archive 管理員申請。")
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                pendingUploadURL = url
                if detail?.files.contains(where: { $0.name == pendingRemotePath }) == true {
                    showOverwriteConfirm = true
                } else {
                    Task { await performUpload() }
                }
            }
        }
    }

    // MARK: 區段

    private func metadataSection(_ detail: ArchiveItemDetail) -> some View {
        Section("修改資料（Metadata）") {
            LabeledContent("標題") { TextField("標題", text: $title).multilineTextAlignment(.trailing) }
            LabeledContent("創作者") { TextField("創作者", text: $creator).multilineTextAlignment(.trailing) }
            LabeledContent("日期") { TextField("YYYY-MM-DD", text: $date).multilineTextAlignment(.trailing) }
            LabeledContent("語言") { TextField("如 chi / jpn / eng", text: $language).multilineTextAlignment(.trailing) }
            LabeledContent("標籤") { TextField("以分號分隔", text: $subjects).multilineTextAlignment(.trailing) }
            LabeledContent("集合") { TextField("集合", text: $collection).multilineTextAlignment(.trailing) }
            VStack(alignment: .leading, spacing: 4) {
                Text("描述").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $descriptionText).frame(minHeight: 70)
            }
            Button {
                showMetadataConfirm = true
            } label: {
                Label("儲存變更", systemImage: "square.and.arrow.down")
            }
            .disabled(isBusy || metadataChanges.isEmpty)
        }
    }

    private func filesSection(_ detail: ArchiveItemDetail) -> some View {
        Section("檔案") {
            LabeledContent("上載至資料夾") {
                TextField("留空為根目錄", text: $uploadFolder).multilineTextAlignment(.trailing)
            }
            Button {
                showFileImporter = true
            } label: {
                Label("上載新檔案入此項目", systemImage: "arrow.up.circle")
            }
            .disabled(isBusy)
            // 大項目數千檔（Anime Backup 1871、Music Backup 7770）：
            // 分頁顯示，唔一次建全部 row（每行仲有 ShareLink），避免閃退。
            ForEach(Array(detail.files.prefix(visibleFileCount))) { file in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name).font(.subheadline).lineLimit(2)
                        Text([file.format, Formatters.bytes(file.size), file.sourceLabel]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let url = detail.fileURL(file) {
                        ShareLink(item: url) {
                            Image(systemName: "arrow.down.circle")
                        }
                        .accessibilityLabel("下載 \(file.name)")
                    }
                    if !isSystemFile(file) {
                        Button(role: .destructive) {
                            fileToDelete = file
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("刪除 \(file.name)")
                    }
                }
            }
            if detail.files.count > visibleFileCount {
                Button("載入更多檔案（尚餘 \(detail.files.count - visibleFileCount) 個）") {
                    visibleFileCount += 50
                }
            }
        }
    }

    private func dangerSection(_ detail: ArchiveItemDetail) -> some View {
        Section("危險操作") {
            Text("刪除整個項目（連項目頁）Internet Archive 不開放 API，須向管理員申請。以下會刪除項目內全部可刪除檔案；完成後可再申請移除項目外殼。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Link(destination: URL(string: "https://archive.org/details/\(detail.identifier)")!) {
                Label("在 Internet Archive 開啟項目頁", systemImage: "safari")
            }
            Text("如要刪除全部檔案，請輸入項目 identifier 確認：")
                .font(.footnote)
            Text(detail.identifier).font(.caption.monospaced()).foregroundStyle(.secondary)
            TextField("輸入 identifier", text: $typedIdentifier)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button(role: .destructive) {
                showDeleteAllConfirm = true
            } label: {
                Label("刪除全部檔案", systemImage: "trash.fill")
            }
            .disabled(isBusy || typedIdentifier != detail.identifier)
        }
    }

    // MARK: 邏輯

    private var pendingRemotePath: String {
        let name = pendingUploadURL?.lastPathComponent ?? ""
        let folder = uploadFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return folder.isEmpty ? name : "\(folder)/\(name)"
    }

    private func isSystemFile(_ file: ArchiveFile) -> Bool {
        let name = file.name.lowercased()
        return name.hasSuffix("_meta.xml") || name.hasSuffix("_files.xml")
            || name.hasSuffix("_meta.sqlite") || name.hasSuffix("_reviews.xml")
    }

    private var metadataChanges: [(key: String, old: String?, new: String)] {
        guard let detail else { return [] }
        let candidates: [(String, String?, String)] = [
            ("title", detail.title, title),
            ("creator", detail.creator, creator),
            ("description", detail.description, descriptionText),
            ("date", detail.date, date),
            ("language", detail.language, language),
            ("subject", detail.subjects.isEmpty ? nil : detail.subjects.joined(separator: ";"), subjects),
            ("collection", detail.collections.first, collection)
        ]
        return candidates.filter {
            $0.2.trimmingCharacters(in: .whitespacesAndNewlines) != ($0.1 ?? "")
        }.map { (key: $0.0, old: $0.1, new: $0.2) }
    }

    private var metadataChangeSummary: String {
        let labels = ["title": "標題", "creator": "創作者", "description": "描述",
                      "date": "日期", "language": "語言", "subject": "標籤", "collection": "集合"]
        return metadataChanges.map { change in
            "\(labels[change.key] ?? change.key)：\(change.old ?? "（無）") → \(change.new.isEmpty ? "（移除）" : change.new)"
        }.joined(separator: "\n")
    }

    private func load() async {
        CrashReporter.noteOpenedItem(summary.identifier)
        do {
            let loaded = try await ArchiveAPI.shared.itemDetail(identifier: summary.identifier)
            // 總大小同封面一次計好，唔喺 body 每次重繪全量 reduce／揀封面。
            let prepared = await Task.detached(priority: .userInitiated) {
                (loaded.files.reduce(Int64(0)) { $0 + ($1.size ?? 0) }, loaded.bestCoverURL)
            }.value
            totalSize = prepared.0
            coverURL = prepared.1
            visibleFileCount = 50
            detail = loaded
            title = loaded.title
            creator = loaded.creator ?? ""
            descriptionText = loaded.description ?? ""
            date = loaded.date ?? ""
            language = loaded.language ?? ""
            subjects = loaded.subjects.joined(separator: ";")
            collection = loaded.collections.first ?? ""
            loadError = nil
        } catch {
            loadError = "載入失敗：\(error.localizedDescription)"
        }
    }

    private func saveMetadata() async {
        isBusy = true
        defer { isBusy = false }
        if let error = await upload.modifyMetadata(identifier: summary.identifier, changes: metadataChanges) {
            statusText = error
        } else {
            statusText = "資料已更新。Internet Archive 可能需要少許時間才顯示新內容。"
            await load()
        }
    }

    private func delete(file: ArchiveFile) async {
        isBusy = true
        defer { isBusy = false }
        if let error = await upload.deleteFile(identifier: summary.identifier,
                                               fileName: file.name, cascade: true) {
            statusText = error
        } else {
            statusText = "已刪除「\(file.name)」。清單可能需要少許時間才更新。"
            await load()
        }
    }

    private func performUpload() async {
        guard let url = pendingUploadURL else { return }
        isBusy = true
        defer { isBusy = false; pendingUploadURL = nil }
        if let error = await upload.uploadFileToItem(identifier: summary.identifier,
                                                     fileURL: url, remotePath: pendingRemotePath) {
            statusText = error
        } else {
            statusText = "已上載「\(pendingRemotePath)」，Internet Archive 正在處理衍生檔案。"
            await load()
        }
    }

    private func deleteAllFiles() async {
        guard let detail else { return }
        isBusy = true
        defer { isBusy = false }
        let targets = detail.files.filter { !isSystemFile($0) }
        var failures = 0
        for file in targets {
            if await upload.deleteFile(identifier: summary.identifier,
                                       fileName: file.name, cascade: false) != nil {
                failures += 1
            }
        }
        typedIdentifier = ""
        statusText = failures == 0
            ? "已刪除全部 \(targets.count) 個檔案。項目外殼仍存在，如要完全移除請向 Internet Archive 管理員申請。"
            : "已嘗試刪除 \(targets.count) 個檔案，其中 \(failures) 個失敗，請稍後重新整理再試。"
        await load()
    }
}
