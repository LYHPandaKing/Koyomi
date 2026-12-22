import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var upload: UploadManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var cache: StreamCacheManager
    @EnvironmentObject private var downloads: DownloadManager
    @State private var showClearCache = false
    @State private var crashReportCleared = false

    var body: some View {
        NavigationStack {
            Form {
                Section("播放") {
                    Picker("串流質素", selection: $library.settings.streamingQuality) {
                        ForEach(StreamingQuality.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("背景播放", isOn: $library.settings.backgroundPlayback)
                    Toggle("預設開啟字幕", isOn: $library.settings.subtitlesEnabledByDefault)
                    Toggle("續播上次位置", isOn: $library.settings.resumePlayback)
                    Toggle("高清縮圖及封面", isOn: $library.settings.highQualityThumbnails)
                    Toggle("播放器資訊列（OSD）", isOn: $library.settings.playerOSDEnabled)
                    Picker("首頁地區", selection: $library.settings.homeRegion) {
                        ForEach(HomeRegion.allCases) { region in
                            Text(region.rawValue).tag(region.rawValue)
                        }
                    }
                    Text("開啟後播放器左上顯示目前時間及加載速度，右上顯示進度及電量；控制介面隱藏時仍會長駐顯示。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("串流快取及預載") {
                    Picker("快取上限", selection: $library.settings.cacheLimitMB) {
                        Text("256 MB").tag(256)
                        Text("512 MB").tag(512)
                        Text("1 GB").tag(1024)
                        Text("2 GB").tag(2048)
                    }
                    .onChange(of: library.settings.cacheLimitMB) { _, _ in
                        cache.enforceLimit(settings: library.settings)
                    }
                    Toggle("流動數據亦預載下一首／集", isOn: $library.settings.prefetchOnMobileData)
                    LabeledContent("目前快取用量", value: Formatters.bytes(cache.usageBytes))
                    LabeledContent("已下載檔案用量", value: Formatters.bytes(downloads.storageUsed))
                    Button(role: .destructive) { showClearCache = true } label: {
                        Label("清除串流快取", systemImage: "trash")
                    }
                    Text("音樂會預載下一兩首；大型影片只預載開頭。快取有固定上限並按最近使用時間清理，不會刪除已下載檔案。網絡速度低於檔案碼率時仍可能緩衝。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Internet Archive") {
                    NavigationLink {
                        LoginView()
                    } label: {
                        Label(upload.hasLoginSession ? "帳戶：\(upload.accountName ?? "已登入")" : "登入 Internet Archive",
                              systemImage: "person.crop.circle")
                    }
                    if upload.hasLoginSession {
                        NavigationLink {
                            MyUploadsManageView()
                        } label: {
                            Label("我的上載", systemImage: "tray.full")
                        }
                    }
                    NavigationLink {
                        UploadView()
                    } label: {
                        Label("上載及 IA-S3 憑證", systemImage: "arrow.up.circle")
                    }
                }
                Section("開發") {
                    NavigationLink {
                        DeveloperTestView()
                    } label: {
                        Label("播放核心測試樣本", systemImage: "wrench.and.screwdriver")
                    }
                    if let report = CrashReporter.lastReport {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("上次異常退出紀錄", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Text(report)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                            Button("清除紀錄", role: .destructive) {
                                CrashReporter.clear()
                                crashReportCleared.toggle()
                            }
                        }
                    } else {
                        LabeledContent("上次異常退出紀錄", value: "無")
                    }
                }
                Section("關於") {
                    LabeledContent("版本", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0")（\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "4")）")
                    LabeledContent("最低系統", value: "iOS／iPadOS 17")
                    LabeledContent("播放核心", value: "KSPlayer 2.3.4 · FFmpegKit 6.1.3")
                    Text("Koyomi 包含以 GPL-3.0 授權的 KSPlayer。原始碼公開於 GitHub：LYHPandaKing/Koyomi。Internet Archive 項目一般為公開可讀，上載前請確認你擁有分享權利。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("設定")
            .transaction { $0.animation = nil }
            .onAppear {
                cache.refreshUsage()
                downloads.refreshStorage()
            }
            .confirmationDialog("清除串流快取？", isPresented: $showClearCache, titleVisibility: .visible) {
                Button("清除快取", role: .destructive) { cache.clearCache() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("不會刪除已下載檔案、播放清單或歷史。")
            }
        }
    }
}

struct UploadView: View {
    @EnvironmentObject private var upload: UploadManager
    @State private var accessKey = ""
    @State private var secretKey = ""
    @State private var draft = UploadDraft()
    @State private var showImporter = false
    @State private var confirmPublicUpload = false
    @State private var showDeleteCredentials = false

    private let collections: [(String, String, String)] = [
        ("opensource_movies", "Community Video", "movies"),
        ("opensource_audio", "Community Audio", "audio"),
        ("opensource", "Community Texts", "texts"),
        ("opensource_image", "Community Images", "image"),
        ("opensource_media", "Community Data", "data"),
        ("open_source_software", "Community Software", "software"),
        ("test_collection", "Test Collection（約 30 日後刪除）", "movies")
    ]

    var body: some View {
        Form {
            Section("上載憑證") {
                if upload.hasLoginSession {
                    // 已登入：完全隱藏手動 keys，避免意外填寫；已儲存的手動 keys
                    // 不刪除、不顯示、不使用，登出後才再出現。
                    Label("已登入：\(upload.accountName ?? "Internet Archive 帳戶")", systemImage: "person.crop.circle.badge.checkmark")
                        .foregroundStyle(.green)
                    Text("現使用登入憑證上載，無需填寫 Access Key／Secret Key。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("檢查憑證") { Task { await upload.validateCredentials() } }
                    Button(role: .destructive) { upload.logout() } label: {
                        Text("登出")
                    }
                } else {
                    NavigationLink {
                        LoginView()
                    } label: {
                        Label("登入 Internet Archive（自動取得 keys）", systemImage: "person.crop.circle.badge.plus")
                    }
                    DisclosureGroup("進階：手動憑證") {
                        if upload.hasManualCredentials {
                            Label("手動 IA-S3 keys 已存入 Keychain，現使用手動憑證上載", systemImage: "key.fill")
                                .foregroundStyle(.green)
                            Button("檢查憑證") { Task { await upload.validateCredentials() } }
                            Button(role: .destructive) { showDeleteCredentials = true } label: {
                                Text("刪除手動 keys")
                            }
                        } else {
                            TextField("Access Key", text: $accessKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("Secret Key", text: $secretKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("儲存至 Keychain") {
                                if upload.saveCredentials(accessKey: accessKey, secretKey: secretKey) {
                                    accessKey = ""
                                    secretKey = ""
                                }
                            }
                            .disabled(accessKey.isEmpty || secretKey.isEmpty)
                        }
                        Text("手動貼上 archive.org/account/s3.php 的 IA-S3 keys 作後備。憑證只存入此裝置 Keychain，不會寫入 GitHub。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("檔案") {
                Button {
                    showImporter = true
                } label: {
                    Label(draft.fileURL == nil ? "選擇本機檔案" : "更換檔案", systemImage: "doc.badge.plus")
                }
                if draft.fileURL != nil {
                    LabeledContent("檔名", value: draft.fileName)
                    LabeledContent("大小", value: Formatters.bytes(draft.fileSize))
                }
                Text("第一階段支援單一檔案直接 PUT 上載。超大檔案的分段續傳將於後續階段加入；上載期間請保持 app 開啟。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("項目資料") {
                TextField("Identifier（全站唯一）", text: $draft.identifier)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("標題", text: $draft.title)
                TextField("創作者", text: $draft.creator)
                TextField("簡介", text: $draft.description, axis: .vertical)
                    .lineLimit(3...6)
                TextField("日期（例如 2026-12-21）", text: $draft.date)
                TextField("語言（例如 chi、eng、jpn）", text: $draft.language)
                TextField("標籤（以分號分隔）", text: $draft.subjects)
                Picker("Collection", selection: $draft.collection) {
                    ForEach(collections, id: \.0) { collection in
                        Text(collection.1).tag(collection.0)
                    }
                }
                .onChange(of: draft.collection) { _, value in
                    if let selected = collections.first(where: { $0.0 == value }) {
                        draft.mediaType = selected.2
                    }
                }
                Picker("媒體類型", selection: $draft.mediaType) {
                    Text("影片").tag("movies")
                    Text("音樂／聲音").tag("audio")
                    Text("文字").tag("texts")
                    Text("圖片").tag("image")
                    Text("資料").tag("data")
                    Text("軟件").tag("software")
                }
            }

            Section("上載狀態") {
                Text(upload.statusText)
                if upload.state == .uploading || upload.progress > 0 {
                    ProgressView(value: upload.progress)
                    Text("已上載 \(Int(upload.progress * 100))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if case .failed(let message) = upload.state {
                    Text(message).foregroundStyle(.red)
                }
                HStack {
                    Button {
                        confirmPublicUpload = true
                    } label: {
                        Label("上載至 Internet Archive", systemImage: "arrow.up.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!upload.hasCredentials || draft.fileURL == nil || upload.state == .uploading)
                    if upload.state == .uploading {
                        Button("取消", role: .destructive) { upload.cancelUpload() }
                    }
                    if upload.state == .processing {
                        Button("檢查處理狀態") { Task { await upload.refreshProcessingStatus() } }
                    }
                }
            }
        }
        .navigationTitle("上載")
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            handleImport(result)
        }
        .confirmationDialog("確認公開上載？", isPresented: $confirmPublicUpload, titleVisibility: .visible) {
            Button("確認公開上載") { upload.upload(draft: draft) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("Internet Archive 一般項目會公開可讀，並非私人雲端硬碟。請確認你擁有上載及分享此檔案的權利。")
        }
        .transaction { $0.animation = nil }
        .confirmationDialog("刪除手動 IA-S3 keys？", isPresented: $showDeleteCredentials, titleVisibility: .visible) {
            Button("刪除手動 keys", role: .destructive) { upload.deleteCredentials() }
            Button("取消", role: .cancel) {}
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let source = urls.first else { return }
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        let fileName = source.lastPathComponent
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("KoyomiUpload", isDirectory: true)
            .appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: source, to: destination)
            draft.fileURL = destination
            draft.fileName = fileName
            draft.fileSize = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if draft.title.isEmpty {
                draft.title = (fileName as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
            }
            if draft.identifier.isEmpty {
                let base = (fileName as NSString).deletingPathExtension.lowercased()
                    .replacingOccurrences(of: "[^a-z0-9._-]", with: "-", options: .regularExpression)
                draft.identifier = "koyomi-\(base)-\(Int(Date().timeIntervalSince1970))"
            }
            let ext = (fileName as NSString).pathExtension.lowercased()
            if ["mp3", "m4a", "aac", "flac", "ogg", "opus", "wav", "aiff"].contains(ext) {
                draft.mediaType = "audio"
                draft.collection = "opensource_audio"
            } else if ["mp4", "mov", "mkv", "webm", "avi", "ts"].contains(ext) {
                draft.mediaType = "movies"
                draft.collection = "opensource_movies"
            }
        } catch {
            upload.state = .failed("無法讀取所選檔案：\(error.localizedDescription)")
        }
    }
}

struct DeveloperTestView: View {
    @EnvironmentObject private var player: PlayerController
    @State private var customURL = ""

    private var samples: [PlayableTrack] {
        [
            sample("Tears-of-Steel", "tears_of_steel_1080p.mp4", "MP4 測試", .video, 73_000_000),
            sample("Tears-of-Steel", "tears_of_steel_720p.mkv", "MKV 測試", .video, 365_000_000),
            sample("Tears-of-Steel", "tears_of_steel_1080p.webm", "WebM 測試", .video, 545_000_000),
            sample("Tears-of-Steel", "tearsofsteel-stereo.flac", "FLAC 測試", .audio, 80_000_000),
            sample("ElephantsDream", "ED-CM-St-16bit.ogg", "OGG 測試", .audio, 8_000_000)
        ]
    }

    var body: some View {
        List {
            Section("格式回歸測試") {
                ForEach(samples) { track in
                    TrackRow(track: track) { player.play(track: track) }
                }
                Text("此頁只供回歸測試。MKV、WebM、FLAC 樣本較大，流動數據下緩衝會較久。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("自訂 Internet Archive 檔案網址") {
                TextField("https://archive.org/download/...", text: $customURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("播放自訂網址") {
                    guard let url = URL(string: customURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                          ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
                    let ext = url.pathExtension.lowercased()
                    let isAudio = ["mp3", "m4a", "aac", "flac", "ogg", "opus", "wav"].contains(ext)
                    let track = PlayableTrack(
                        identifier: "custom",
                        fileName: url.lastPathComponent,
                        title: url.lastPathComponent,
                        creator: "自訂網址",
                        itemTitle: url.host ?? "自訂媒體",
                        mediaKind: isAudio ? .audio : .video,
                        remoteURLString: url.absoluteString,
                        coverURLString: nil,
                        subtitleURLString: nil,
                        duration: nil,
                        size: nil,
                        format: ext.uppercased(),
                        isDerivative: false,
                        localFileName: nil
                    )
                    player.play(track: track)
                }
                .disabled(customURL.isEmpty)
            }
            Section("目前播放狀態") {
                LabeledContent("引擎", value: player.engineName)
                LabeledContent("狀態", value: player.stateText)
                LabeledContent("緩衝", value: player.bufferStatusText)
                LabeledContent("輸出", value: player.outputDescription)
            }
        }
        .navigationTitle("開發測試")
    }

    private func sample(_ identifier: String, _ file: String, _ title: String, _ kind: MediaKind, _ size: Int64) -> PlayableTrack {
        PlayableTrack(
            identifier: identifier,
            fileName: file,
            title: title,
            creator: "Internet Archive",
            itemTitle: identifier,
            mediaKind: kind,
            remoteURLString: "https://archive.org/download/\(identifier)/\(file)",
            coverURLString: "https://archive.org/services/img/\(identifier)",
            subtitleURLString: Bundle.main.url(forResource: "KoyomiTest", withExtension: "srt")?.absoluteString,
            duration: nil,
            size: size,
            format: (file as NSString).pathExtension.uppercased(),
            isDerivative: false,
            localFileName: nil
        )
    }
}


struct LoginView: View {
    @EnvironmentObject private var upload: UploadManager
    @State private var email = ""
    @State private var password = ""
    @State private var errorText: String?
    @State private var confirmLogout = false

    var body: some View {
        Form {
            if upload.hasLoginSession {
                Section("帳戶") {
                    Label("已登入：\(upload.accountName ?? "Internet Archive 帳戶")",
                          systemImage: "person.crop.circle.badge.checkmark")
                        .foregroundStyle(.green)
                    Text("IA-S3 keys 與登入 cookies 已存入此裝置 Keychain。現使用\(upload.credentialSource.rawValue)憑證上載。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    NavigationLink {
                        MyUploadsManageView()
                    } label: {
                        Label("我的上載", systemImage: "tray.full")
                    }
                    Button(role: .destructive) { confirmLogout = true } label: {
                        Text("登出")
                    }
                }
            } else {
                Section("登入 Internet Archive") {
                    TextField("電郵", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密碼", text: $password)
                        .textContentType(.password)
                    if let errorText {
                        Text(errorText).foregroundStyle(.red)
                    }
                    Button {
                        Task { await performLogin() }
                    } label: {
                        HStack {
                            if upload.isLoggingIn { ProgressView().controlSize(.small) }
                            Text(upload.isLoggingIn ? "正在登入" : "登入")
                        }
                    }
                    .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty || upload.isLoggingIn)
                    Text("密碼只會傳送至 archive.org 作登入驗證，不會儲存。登入後取得的 IA-S3 keys 與 cookies 只存入此裝置 Keychain。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Text("亦可不登入，改於上載頁手動貼上 IA-S3 keys。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Internet Archive 帳戶")
        .confirmationDialog("登出 Internet Archive？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("登出", role: .destructive) { upload.logout() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("會清除 Keychain 內的登入 keys 與 cookies。手動貼上的 IA-S3 keys（如有）會保留。")
        }
    }

    private func performLogin() async {
        errorText = nil
        let result = await upload.login(email: email, password: password)
        password = ""
        errorText = result
    }
}

struct MyUploadsView: View {
    @EnvironmentObject private var upload: UploadManager
    @State private var items: [ArchiveItemSummary] = []
    @State private var page = 0
    @State private var total = 0
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var generation = 0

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
        return activeBaseQuery ?? ArchiveUploaderQuery.primary(account: accountName)
    }

    var body: some View {
        List {
            if let identifier = upload.uploadedIdentifier {
                Section("最近上載") {
                    NavigationLink {
                        IdentifierResolverView(identifier: identifier, highlightFileName: nil)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(identifier).font(.headline)
                            Text(upload.statusText).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                Text("共 \(total) 個項目，已載入 \(items.count) 個")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("剛上載的項目在 Internet Archive 處理期間可能尚未出現在清單，請稍後下拉重新整理。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    Button("重新載入") { Task { await load(reset: true) } }
                }
            }
            if items.isEmpty && !isLoading && errorText == nil {
                Section {
                    ContentUnavailableView("尚未有上載項目", systemImage: "tray",
                                           description: Text("登入帳戶上載的項目會顯示在此。"))
                }
            }
            Section("我的上載") {
                ForEach(items) { item in
                    NavigationLink {
                        ItemDetailView(summary: item)
                    } label: {
                        HStack(spacing: 12) {
                            CoverImage(url: item.coverURL, size: 56)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(.headline).lineLimit(2)
                                Text([item.year, mediaTypeLabel(item.mediaType)].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("已公開／已索引").font(.caption2).foregroundStyle(.secondary)
                            }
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
        .transaction { transaction in transaction.animation = nil }
        .navigationTitle("我的上載")
        .refreshable { await load(reset: true) }
        .overlay {
            if isLoading && items.isEmpty { ProgressView("正在載入") }
        }
        .task { if items.isEmpty { await load(reset: true) } }
    }

    private func mediaTypeLabel(_ mediaType: String?) -> String? {
        switch mediaType {
        case "movies": return "影片"
        case "audio": return "音樂"
        case "texts": return "文字"
        case "image": return "圖片"
        case "software": return "軟件"
        case "data": return "資料"
        default: return mediaType
        }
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
                                                            sort: .newest, page: nextPage, rows: 100,
                                                            restrictToMedia: false)
            if reset, result.total == 0, let accountName, activeBaseQuery == nil {
                let fallback = ArchiveUploaderQuery.fallback(account: accountName)
                let fallbackResult = try await ArchiveAPI.shared.search(baseQuery: fallback, kind: .all,
                                                                        sort: .newest, page: 1, rows: 100,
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
