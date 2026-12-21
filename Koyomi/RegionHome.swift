import SwiftUI

/// 首頁地區推薦：Internet Archive 沒有「某地區用戶熱門」數據，
/// 這裡以地區相關性查詢（coverage／subject／title 地區名＋當地語言）
/// 分「地區熱門」（下載量）同「地區最新」（上載日期），不假裝是地區用戶行為數據。
enum HomeRegion: String, CaseIterable, Identifiable {
    case auto = "自動"
    case hongKong = "香港"
    case taiwan = "台灣"
    case japan = "日本"
    case unitedStates = "美國"
    case china = "中國內地"
    case singapore = "新加坡"
    case korea = "南韓"
    case unitedKingdom = "英國"
    case canada = "加拿大"
    case australia = "澳洲"
    case global = "全球"

    var id: String { rawValue }

    var countryCode: String? {
        switch self {
        case .hongKong: return "HK"
        case .taiwan: return "TW"
        case .japan: return "JP"
        case .unitedStates: return "US"
        case .china: return "CN"
        case .singapore: return "SG"
        case .korea: return "KR"
        case .unitedKingdom: return "GB"
        case .canada: return "CA"
        case .australia: return "AU"
        case .auto, .global: return nil
        }
    }

    static func from(countryCode: String) -> HomeRegion {
        allCases.first { $0.countryCode == countryCode.uppercased() } ?? .global
    }

    /// 地區相關性查詢（完整詞組，避免單字拆分九唔搭八；排除電視新聞錄影集合）。
    var relevanceQuery: String? {
        let exclude = "AND NOT collection:tvnews"
        switch self {
        case .hongKong:
            return "(coverage:\"Hong Kong\" OR subject:\"Hong Kong\" OR title:\"Hong Kong\" OR title:\"香港\") \(exclude)"
        case .taiwan:
            return "(coverage:\"Taiwan\" OR subject:\"Taiwan\" OR title:\"Taiwan\" OR title:\"台灣\" OR title:\"臺灣\") \(exclude)"
        case .japan:
            // 日本加日語限制，相關性明顯較高（實測約 9,202 項）。
            return "((coverage:\"Japan\" OR subject:\"Japan\" OR title:\"Japan\" OR title:\"日本\") AND language:jpn) \(exclude)"
        case .unitedStates:
            // 不用 America，避免泛指美洲。
            return "(coverage:\"United States\" OR subject:\"United States\" OR title:\"United States\") \(exclude)"
        case .china:
            return "(coverage:\"China\" OR subject:\"China\" OR title:\"中國\") \(exclude)"
        case .singapore:
            return "(coverage:\"Singapore\" OR subject:\"Singapore\" OR title:\"Singapore\" OR title:\"新加坡\") \(exclude)"
        case .korea:
            return "((coverage:\"Korea\" OR subject:\"Korea\" OR title:\"Korea\" OR title:\"韓國\") AND language:kor) \(exclude)"
        case .unitedKingdom:
            return "(coverage:\"United Kingdom\" OR subject:\"United Kingdom\" OR title:\"United Kingdom\" OR title:\"Britain\") \(exclude)"
        case .canada:
            return "(coverage:\"Canada\" OR subject:\"Canada\" OR title:\"Canada\") \(exclude)"
        case .australia:
            return "(coverage:\"Australia\" OR subject:\"Australia\" OR title:\"Australia\") \(exclude)"
        case .auto, .global:
            return nil
        }
    }

    /// 相關性不足時放寬至當地語言熱門，並在介面標明。
    var languageFallbackQuery: String? {
        switch self {
        case .hongKong, .taiwan, .china, .singapore:
            return "(language:chi OR language:yue OR language:zho) AND NOT collection:tvnews"
        case .japan:
            return "language:jpn AND NOT collection:tvnews"
        case .korea:
            return "language:kor AND NOT collection:tvnews"
        case .unitedStates, .unitedKingdom, .canada, .australia:
            return "language:eng AND NOT collection:tvnews"
        case .auto, .global:
            return nil
        }
    }
}

enum RegionDetector {
    private static let cacheCodeKey = "koyomi.region.countryCode"
    private static let cacheDateKey = "koyomi.region.date"

    /// 偵測地區：優先 IP 國家（ipapi.co，只取國家代碼、不儲存 IP、快取一日），
    /// 失敗用裝置地區／時區。回傳地區及來源說明。
    static func detect() async -> (region: HomeRegion, source: String) {
        if let code = UserDefaults.standard.string(forKey: cacheCodeKey),
           let date = UserDefaults.standard.object(forKey: cacheDateKey) as? Date,
           Date().timeIntervalSince(date) < 24 * 3600 {
            return (HomeRegion.from(countryCode: code), "依網絡位置")
        }
        if let code = await fetchIPCountryCode() {
            UserDefaults.standard.set(code, forKey: cacheCodeKey)
            UserDefaults.standard.set(Date(), forKey: cacheDateKey)
            return (HomeRegion.from(countryCode: code), "依網絡位置")
        }
        if let code = Locale.current.region?.identifier {
            return (HomeRegion.from(countryCode: code), "依裝置地區")
        }
        switch TimeZone.current.identifier {
        case "Asia/Hong_Kong": return (.hongKong, "依裝置時區")
        case "Asia/Taipei": return (.taiwan, "依裝置時區")
        case "Asia/Tokyo": return (.japan, "依裝置時區")
        default: return (.global, "全球")
        }
    }

    /// 只向 ipapi.co 發出一般 HTTPS 請求（服務會見到裝置 IP 本身，
    /// 不傳送帳戶或任何個人資料），只讀回國家代碼。
    private static func fetchIPCountryCode() async -> String? {
        guard let url = URL(string: "https://ipapi.co/country_code/") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 8
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let code = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              code.count == 2 else { return nil }
        return code
    }
}

struct RegionRecommendationsView: View {
    @EnvironmentObject private var library: LibraryStore
    var openItem: (ArchiveItemSummary) -> Void
    @State private var region: HomeRegion = .global
    @State private var sourceText = ""
    @State private var hot: [ArchiveItemSummary] = []
    @State private var latest: [ArchiveItemSummary] = []
    @State private var usedLanguageFallback = false
    @State private var isLoading = false
    @State private var showRegionPicker = false

    var body: some View {
        Group {
            Section {
                Button {
                    showRegionPicker = true
                } label: {
                    HStack {
                        Label("\(region.rawValue) · \(sourceText)", systemImage: "location")
                        Spacer()
                        Text("更改地區").font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                Text("Internet Archive 沒有地區用戶熱門數據；以下按地區相關性（地區名／當地語言）排序。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if region != .global {
                recommendationSection(title: "\(region.rawValue)熱門", items: hot)
                recommendationSection(title: "\(region.rawValue)最新", items: latest)
                if usedLanguageFallback {
                    Section {
                        Text("地區相關項目較少，已放寬至當地語言熱門。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: library.settings.homeRegion) { await load() }
        .sheet(isPresented: $showRegionPicker) {
            NavigationStack {
                List {
                    ForEach(HomeRegion.allCases) { option in
                        Button {
                            library.settings.homeRegion = option.rawValue
                            showRegionPicker = false
                        } label: {
                            HStack {
                                Text(option.rawValue)
                                Spacer()
                                if library.settings.homeRegion == option.rawValue {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Section {
                        Text("自動：優先以網絡位置（IP 國家，只取國家代碼、不儲存 IP）判斷，失敗用裝置地區。手動選擇優先於自動偵測。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("首頁地區")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { showRegionPicker = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder
    private func recommendationSection(title: String, items: [ArchiveItemSummary]) -> some View {
        Section(title) {
            if isLoading && items.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在載入").font(.caption).foregroundStyle(.secondary)
                }
            } else if items.isEmpty {
                Text("暫時沒有相關項目。").font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            Button {
                                openItem(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CoverImage(url: item.coverURL, size: 110)
                                    Text(item.title).font(.caption.bold()).lineLimit(2)
                                        .frame(width: 110, alignment: .leading)
                                    Text(item.downloads.map { "下載 \($0)" } ?? item.identifier)
                                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        .frame(width: 110, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 0))
            }
        }
    }

    private func load() async {
        let preference = HomeRegion(rawValue: library.settings.homeRegion) ?? .auto
        if preference == .auto {
            let detected = await RegionDetector.detect()
            region = detected.region
            sourceText = detected.source
        } else {
            region = preference
            sourceText = "手動選擇"
        }
        guard region != .global, let query = region.relevanceQuery else {
            hot = []
            latest = []
            return
        }
        isLoading = true
        defer { isLoading = false }
        async let hotResult = try? ArchiveAPI.shared.search(baseQuery: query, kind: .all,
                                                            sort: .downloads, page: 1, rows: 12,
                                                            restrictToMedia: true)
        async let latestResult = try? ArchiveAPI.shared.search(baseQuery: query, kind: .all,
                                                               sort: .newest, page: 1, rows: 12,
                                                               restrictToMedia: true)
        let hotPage = await hotResult
        let latestPage = await latestResult
        hot = hotPage?.items ?? []
        latest = latestPage?.items ?? []
        usedLanguageFallback = false
        // 相關性不足逐層放寬至當地語言，並標明。
        if hot.count < 6, let fallback = region.languageFallbackQuery {
            if let page = try? await ArchiveAPI.shared.search(baseQuery: fallback, kind: .all,
                                                              sort: .downloads, page: 1, rows: 12,
                                                              restrictToMedia: true) {
                let existing = Set(hot.map(\.identifier))
                hot.append(contentsOf: page.items.filter { !existing.contains($0.identifier) })
                usedLanguageFallback = true
            }
        }
    }
}
