import Foundation

enum ArchiveAPIError: LocalizedError {
    case invalidURL
    case http(Int, String)
    case emptyResponse
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "網址無效。"
        case .http(let code, let message): return "Internet Archive 回覆 HTTP \(code)\(message.isEmpty ? "" : "：\(message)")"
        case .emptyResponse: return "Internet Archive 沒有回覆資料。"
        }
    }
}

/// 上載者查詢：IA 的 uploader 欄位是電郵地址，以帳戶名查詢回 0 項。
/// 正確欄位是 _uploader_useritem:@<帳戶名小寫>（實測 @he8072 回 18 項），
/// 後備 _uploader_screenname:"<帳戶名>"。
enum ArchiveUploaderQuery {
    static func normalizedAccount(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("@") { value = String(value.dropFirst()) }
        return value.lowercased()
    }
    static func primary(account: String) -> String {
        "_uploader_useritem:@\(normalizedAccount(account))"
    }
    static func fallback(account: String) -> String {
        var value = account.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("@") { value = String(value.dropFirst()) }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "_uploader_screenname:\"\(escaped)\""
    }
    static func collectionDisplayName(_ identifier: String) -> String {
        switch identifier {
        case "opensource_movies": return "Community Video"
        case "opensource_audio": return "Community Audio"
        case "opensource": return "Community Texts"
        case "opensource_image": return "Community Images"
        case "opensource_media": return "Community Data"
        case "open_source_software": return "Community Software"
        case "emptyfiles": return "Empty Uploads"
        case "test_collection": return "Test Collection"
        default: return identifier
        }
    }
}

struct SearchPage {
    var items: [ArchiveItemSummary]
    var total: Int
    var page: Int
    var hasMore: Bool
}

final class ArchiveAPI {
    static let shared = ArchiveAPI()
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func search(query: String, kind: MediaKind, sort: ArchiveSort, page: Int, rows: Int = 30) async throws -> SearchPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if sort == .relevance, !trimmed.isEmpty {
            return try await tieredRelevanceSearch(query: trimmed, kind: kind, page: page, rows: rows)
        }
        return try await fetchPage(queryString: buildQuery(query: trimmed, kind: kind),
                                   sortValue: sort.queryValue, page: page, rows: rows)
    }

    /// 集合／上載者／搜尋連結等自訂查詢；baseQuery 為 IA 查詢語法，仍套用媒體篩選。
    func search(baseQuery: String, kind: MediaKind, sort: ArchiveSort, page: Int, rows: Int = 30, restrictToMedia: Bool = true) async throws -> SearchPage {
        let mediaClause: String
        switch kind {
        case .all: mediaClause = "(mediatype:movies OR mediatype:audio)"
        case .video: mediaClause = "mediatype:movies"
        case .audio: mediaClause = "mediatype:audio"
        }
        let queryString = restrictToMedia ? "\(mediaClause) AND (\(baseQuery))" : "(\(baseQuery))"
        return try await fetchPage(queryString: queryString, sortValue: sort.queryValue, page: page, rows: rows)
    }

    private func fetchPage(queryString: String, sortValue: String?, page: Int, rows: Int) async throws -> SearchPage {
        var components = URLComponents(string: "https://archive.org/advancedsearch.php")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: queryString),
            URLQueryItem(name: "rows", value: "\(rows)"),
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "output", value: "json")
        ]
        for field in ["identifier", "title", "creator", "date", "mediatype", "downloads", "description", "collection", "subject", "addeddate", "uploader", "_uploader_useritem", "_uploader_screenname"] {
            items.append(URLQueryItem(name: "fl[]", value: field))
        }
        if let sortValue {
            items.append(URLQueryItem(name: "sort[]", value: sortValue))
        }
        components.queryItems = items
        guard let url = components.url else { throw ArchiveAPIError.invalidURL }
        let object = try await getJSON(url)
        guard let response = object["response"] as? [String: Any] else { throw ArchiveAPIError.emptyResponse }
        let total = intValue(response["numFound"]) ?? 0
        let docs = response["docs"] as? [[String: Any]] ?? []
        let summaries = docs.compactMap(parseSummary)
        return SearchPage(items: summaries, total: total, page: page, hasMore: page * rows < total)
    }

    /// 自訂查詢的總數（例如某 collection 內的項目數）。
    func count(baseQuery: String) async throws -> Int {
        try await count(queryString: "(\(baseQuery))")
    }

    private func count(queryString: String) async throws -> Int {
        let page = try await fetchPage(queryString: queryString, sortValue: nil, page: 1, rows: 0)
        return page.total
    }

    /// 相關程度分層查詢，確保分頁一致且不漏項：
    /// 第一層標題含完整詞組；第二層創作者／主題／identifier 含完整詞組（排除第一層）；
    /// 第三層其餘欄位（主要簡介）含完整詞組（排除前兩層條件）。
    /// 總數為三層 numFound 之和，按全域 offset 逐層取切片。
    private func tieredRelevanceSearch(query: String, kind: MediaKind, page: Int, rows: Int) async throws -> SearchPage {
        let terms = searchTerms(query)
        let mediaClause: String
        switch kind {
        case .all: mediaClause = "(mediatype:movies OR mediatype:audio)"
        case .video: mediaClause = "mediatype:movies"
        case .audio: mediaClause = "mediatype:audio"
        }
        func allTerms(_ fields: [String]) -> String {
            terms.map { term in "(\(fieldClause(term: term, fields: fields)))" }.joined(separator: " AND ")
        }
        let titleCondition = allTerms(["title"])
        let creatorCondition = allTerms(["creator", "subject", "identifier"])
        let fullCondition = allTerms(["title", "creator", "subject", "description", "identifier"])
        let tierQueries = [
            "\(mediaClause) AND (\(titleCondition))",
            "\(mediaClause) AND (\(creatorCondition)) AND NOT (\(titleCondition))",
            "\(mediaClause) AND (\(fullCondition)) AND NOT (\(titleCondition)) AND NOT (\(creatorCondition))"
        ]

        var totals: [Int] = []
        for tierQuery in tierQueries {
            totals.append(try await count(queryString: tierQuery))
        }
        let total = totals.reduce(0, +)
        var offset = max(0, (page - 1) * rows)
        var remaining = rows
        var collected: [ArchiveItemSummary] = []
        for (index, tierQuery) in tierQueries.enumerated() {
            if remaining <= 0 { break }
            let tierTotal = totals[index]
            if offset >= tierTotal {
                offset -= tierTotal
                continue
            }
            // IA 以 page/rows 分頁；取覆蓋 offset 起 remaining 項的頁面再切片。
            let tierPage = offset / rows + 1
            let skip = offset % rows
            let fetched = try await fetchPage(queryString: tierQuery, sortValue: nil, page: tierPage, rows: rows)
            var slice = Array(fetched.items.dropFirst(min(skip, fetched.items.count)))
            if slice.count < remaining, fetched.hasMore {
                let next = try await fetchPage(queryString: tierQuery, sortValue: nil, page: tierPage + 1, rows: rows)
                slice.append(contentsOf: next.items)
            }
            collected.append(contentsOf: slice.prefix(remaining))
            remaining -= min(remaining, slice.count)
            offset = 0
        }
        // 標題與搜尋字完全相同者排最前（只調整本頁內次序，不影響分頁歸屬）。
        let exactFirst = collected.enumerated().sorted { lhs, rhs in
            let lhsExact = lhs.element.title.caseInsensitiveCompare(query) == .orderedSame
            let rhsExact = rhs.element.title.caseInsensitiveCompare(query) == .orderedSame
            if lhsExact != rhsExact { return lhsExact }
            return lhs.offset < rhs.offset
        }.map(\.element)
        return SearchPage(items: exactFirst, total: total, page: page, hasMore: page * rows < total)
    }

    func itemDetail(identifier: String) async throws -> ArchiveItemDetail {
        let encoded = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? identifier
        guard let url = URL(string: "https://archive.org/metadata/\(encoded)") else { throw ArchiveAPIError.invalidURL }
        // 大項目 metadata 可達數 MB、檔案數千（musicbackup 實測 4.9MB／7770 檔）：
        // JSON 解析、逐檔 parse 同排序全部喺背景做，唔好塞主線程令畫面凍結甚至被系統殺。
        let data = try await getData(url)
        return try await Task.detached(priority: .userInitiated) { [self] in
            try parseDetail(data: data, identifier: identifier)
        }.value
    }

    private func parseDetail(data: Data, identifier: String) throws -> ArchiveItemDetail {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ArchiveAPIError.emptyResponse
        }
        guard let metadata = object["metadata"] as? [String: Any] else { throw ArchiveAPIError.emptyResponse }
        let files = (object["files"] as? [[String: Any]] ?? []).compactMap(parseFile)
            .sorted { lhs, rhs in
                if lhs.isPlayable != rhs.isPlayable { return lhs.isPlayable && !rhs.isPlayable }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        let restricted = boolValue(metadata["access-restricted-item"]) || boolValue(object["is_dark"]) || boolValue(metadata["is_dark"])
        return ArchiveItemDetail(
            identifier: stringValue(metadata["identifier"]) ?? identifier,
            title: stringValue(metadata["title"]) ?? identifier,
            creator: stringValue(metadata["creator"]),
            description: Formatters.cleanHTML(stringValue(metadata["description"])).nilIfEmpty,
            date: stringValue(metadata["date"]),
            language: stringValue(metadata["language"]),
            mediaType: stringValue(metadata["mediatype"]),
            collections: stringArray(metadata["collection"]),
            files: files,
            isRestricted: restricted,
            uploader: stringValue(metadata["uploader"]),
            subjects: stringArray(metadata["subject"]),
            server: stringValue(object["server"]),
            dir: stringValue(object["dir"])
        )
    }

    private func getData(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let message = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw ArchiveAPIError.http(http.statusCode, message)
        }
        return data
    }

    private func getJSON(_ url: URL) async throws -> [String: Any] {
        let data = try await getData(url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ArchiveAPIError.emptyResponse
        }
        return object
    }

    private func searchTerms(_ query: String) -> [String] {
        // 以空白分隔多個關鍵字，每個關鍵字以完整詞組搜尋，關鍵字之間為 AND。
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return terms.isEmpty ? [query] : terms
    }

    private func fieldClause(term: String, fields: [String]) -> String {
        // 必須加引號作詞組查詢；不加引號時 IA 會把中文拆成單字 OR，
        // 任何一字命中即回傳，造成大量無關結果（run #6「九巴」251 項的根源）。
        // 繁簡變體只作完整詞組變體，絕不拆單字。
        let variants = ChineseVariantExpander.variants(of: term)
        var clauses: [String] = []
        for variant in variants {
            let escaped = variant
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            for field in fields {
                clauses.append("\(field):\"\(escaped)\"")
            }
        }
        return clauses.joined(separator: " OR ")
    }

    private func buildQuery(query: String, kind: MediaKind) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let mediaClause: String
        switch kind {
        case .all: mediaClause = "(mediatype:movies OR mediatype:audio)"
        case .video: mediaClause = "mediatype:movies"
        case .audio: mediaClause = "mediatype:audio"
        }
        guard !trimmed.isEmpty else { return mediaClause }
        let fields = ["title", "creator", "subject", "description", "identifier"]
        let condition = searchTerms(trimmed)
            .map { term in "(\(fieldClause(term: term, fields: fields)))" }
            .joined(separator: " AND ")
        return "\(mediaClause) AND (\(condition))"
    }


    private func parseSummary(_ doc: [String: Any]) -> ArchiveItemSummary? {
        guard let identifier = stringValue(doc["identifier"]) else { return nil }
        return ArchiveItemSummary(
            identifier: identifier,
            title: stringValue(doc["title"]) ?? identifier,
            creator: stringValue(doc["creator"]),
            date: stringValue(doc["date"]),
            mediaType: stringValue(doc["mediatype"]),
            downloads: intValue(doc["downloads"]),
            description: Formatters.cleanHTML(stringValue(doc["description"])).nilIfEmpty,
            collections: stringArray(doc["collection"]),
            addedDate: stringValue(doc["addeddate"]),
            uploader: stringValue(doc["_uploader_useritem"]) ?? stringValue(doc["_uploader_screenname"]) ?? stringValue(doc["uploader"])
        )
    }

    private func parseFile(_ file: [String: Any]) -> ArchiveFile? {
        guard let name = stringValue(file["name"]) else { return nil }
        return ArchiveFile(
            name: name,
            format: stringValue(file["format"]),
            source: stringValue(file["source"]),
            size: int64Value(file["size"]),
            length: durationValue(file["length"]),
            md5: stringValue(file["md5"]),
            sha1: stringValue(file["sha1"]),
            isPrivate: boolValue(file["private"]) || stringValue(file["private"]) == "true"
        )
    }

    private func stringValue(_ value: Any?) -> String? {
        if let value = value as? String { return value.nilIfEmpty }
        if let values = value as? [Any] {
            let strings = values.compactMap { $0 as? String }.filter { !$0.isEmpty }
            return strings.isEmpty ? nil : strings.joined(separator: "、")
        }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private func stringArray(_ value: Any?) -> [String] {
        if let value = value as? String { return [value] }
        if let values = value as? [Any] { return values.compactMap { $0 as? String } }
        return []
    }

    private func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private func int64Value(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let string = value as? String { return Int64(string) }
        return nil
    }

    private func boolValue(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String { return ["true", "1", "yes"].contains(string.lowercased()) }
        return false
    }

    private func durationValue(_ value: Any?) -> TimeInterval? {
        if let number = value as? NSNumber { return number.doubleValue }
        guard let string = value as? String else { return nil }
        if let seconds = TimeInterval(string) { return seconds }
        let parts = string.split(separator: ":").compactMap { TimeInterval($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}

enum ChineseVariantExpander {
    private static let traditionalToSimplified: [Character: Character] = [
        "愛":"爱","樂":"乐","國":"国","華":"华","語":"语","聲":"声","錄":"录","影":"影","視":"视","聽":"听",
        "臺":"台","灣":"湾","港":"港","劇":"剧","場":"场","舊":"旧","時":"时","歷":"历","傳":"传","記":"记",
        "書":"书","畫":"画","藝":"艺","術":"术","學":"学","校":"校","門":"门","開":"开","關":"关","點":"点",
        "線":"线","網":"网","頁":"页","檔":"档","資":"资","訊":"讯","電":"电","腦":"脑","機":"机","會":"会",
        "這":"这","個":"个","們":"们","為":"为","與":"与","從":"从","後":"后","裡":"里","裏":"里","麼":"么",
        "還":"还","進":"进","遠":"远","運":"运","動":"动","車":"车","馬":"马","龍":"龙","鳳":"凤","雲":"云",
        "風":"风","雨":"雨","雪":"雪","紅":"红","綠":"绿","藍":"蓝","黃":"黄","黑":"黑","白":"白","金":"金",
        "銀":"银","鐵":"铁","橋":"桥","島":"岛","海":"海","山":"山","河":"河","湖":"湖","城":"城","鄉":"乡",
        "鎮":"镇","區":"区","縣":"县","省":"省","市":"市","村":"村","人":"人","民":"民","生":"生","活":"活",
        "兒":"儿","女":"女","男":"男","父":"父","母":"母","兄":"兄","弟":"弟","姊":"姐","妹":"妹","師":"师",
        "醫":"医","藥":"药","病":"病","院":"院","軍":"军","警":"警","戰":"战","爭":"争","勝":"胜","敗":"败",
        "慶":"庆","節":"节","禮":"礼","儀":"仪","廟":"庙","寺":"寺","觀":"观","覽":"览","遊":"游","旅":"旅"
    ]

    static func variants(of text: String) -> [String] {
        let simplified = String(text.map { traditionalToSimplified[$0] ?? $0 })
        let reverse = Dictionary(traditionalToSimplified.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        let traditional = String(text.map { reverse[$0] ?? $0 })
        var seen = Set<String>()
        return [text, simplified, traditional].filter { seen.insert($0).inserted }
    }
}

enum TrackFactory {
    /// 一次過為成個項目建索引，之後每首 track／每行查詢都係 O(1) 查表。
    /// 舊做法每行、每首 track 都全量 filter 檔案陣列再逐個計 stem／封面分數：
    /// Anime Backup 1871 檔、834 可播放，單次 body 重繪即數百萬次運算，
    /// 主線程凍結數秒後被系統殺（build 9 閃退根源方向）。
    struct Context {
        let detail: ArchiveItemDetail
        let playable: [ArchiveFile]
        let subtitleCount: Int
        let coverURLString: String?
        private let siblingsByKey: [String: [ArchiveFile]]
        private let subtitleByStem: [String: ArchiveFile]
        private let firstSubtitle: ArchiveFile?

        init(detail: ArchiveItemDetail) {
            self.detail = detail
            var playable: [ArchiveFile] = []
            var siblings: [String: [ArchiveFile]] = [:]
            var subtitles: [String: ArchiveFile] = [:]
            var firstSub: ArchiveFile?
            var subCount = 0
            for file in detail.files {
                if file.isPlayable {
                    playable.append(file)
                    siblings["\(file.kind.rawValue)-\(file.stem)", default: []].append(file)
                }
                if file.isSubtitle && !file.isPrivate {
                    subCount += 1
                    if subtitles[file.stem] == nil { subtitles[file.stem] = file }
                    if firstSub == nil { firstSub = file }
                }
            }
            self.playable = playable
            self.siblingsByKey = siblings
            self.subtitleByStem = subtitles
            self.firstSubtitle = firstSub
            self.subtitleCount = subCount
            self.coverURLString = detail.bestCoverURL?.absoluteString
        }

        func preferredFile(for file: ArchiveFile, quality: StreamingQuality) -> ArchiveFile? {
            let siblings = siblingsByKey["\(file.kind.rawValue)-\(file.stem)"] ?? []
            guard !siblings.isEmpty else { return file }
            switch quality {
            case .original:
                return siblings.filter(\.isOriginal).max { ($0.size ?? 0) < ($1.size ?? 0) } ?? file
            case .automatic, .derivative:
                let derivatives = siblings.filter(\.isDerivative)
                if file.kind == .video {
                    if let ia = derivatives.first(where: { $0.name.lowercased().hasSuffix(".ia.mp4") }) { return ia }
                    if let small = derivatives.first(where: { $0.name.lowercased().contains("512kb") && $0.fileExtension == "mp4" }) { return small }
                    if let mp4 = derivatives.filter({ $0.fileExtension == "mp4" }).min(by: { ($0.size ?? .max) < ($1.size ?? .max) }) { return mp4 }
                } else {
                    if let vbr = derivatives.first(where: { ($0.format ?? "").localizedCaseInsensitiveContains("VBR MP3") }) { return vbr }
                    if let mp3 = derivatives.filter({ $0.fileExtension == "mp3" }).min(by: { ($0.size ?? .max) < ($1.size ?? .max) }) { return mp3 }
                    if let ogg = derivatives.filter({ ["ogg", "oga"].contains($0.fileExtension) }).min(by: { ($0.size ?? .max) < ($1.size ?? .max) }) { return ogg }
                }
                return siblings.min { ($0.size ?? .max) < ($1.size ?? .max) } ?? file
            }
        }

        func track(file: ArchiveFile, quality: StreamingQuality) -> PlayableTrack? {
            let chosen = preferredFile(for: file, quality: quality) ?? file
            guard chosen.isPlayable, let url = detail.fileURL(chosen) else { return nil }
            let subtitle = subtitleByStem[chosen.stem] ?? subtitleByStem[file.stem] ?? firstSubtitle
            return PlayableTrack(
                identifier: detail.identifier,
                fileName: chosen.name,
                title: trackTitle(file: chosen),
                creator: detail.creator,
                itemTitle: detail.title,
                mediaKind: chosen.kind,
                remoteURLString: url.absoluteString,
                coverURLString: coverURLString,
                subtitleURLString: subtitle.flatMap { detail.fileURL($0) }?.absoluteString,
                duration: chosen.length ?? file.length,
                size: chosen.size,
                format: chosen.format ?? chosen.fileExtension.uppercased(),
                isDerivative: chosen.isDerivative,
                localFileName: nil
            )
        }

        func preferredTracks(quality: StreamingQuality) -> [PlayableTrack] {
            var seenStems = Set<String>()
            var tracks: [PlayableTrack] = []
            tracks.reserveCapacity(playable.count)
            for file in playable {
                let chosen = preferredFile(for: file, quality: quality) ?? file
                let key = "\(chosen.kind.rawValue)-\(chosen.stem)"
                guard seenStems.insert(key).inserted else { continue }
                if let track = track(file: chosen, quality: .original) {
                    tracks.append(track)
                }
            }
            return tracks.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        }

        func seriesTracks(file: ArchiveFile, quality: StreamingQuality) -> (tracks: [PlayableTrack], startIndex: Int) {
            let all = preferredTracks(quality: quality)
            let folder = file.folderPath
            var series: [PlayableTrack]
            if !folder.isEmpty {
                series = all.filter { track in
                    let parts = track.fileName.split(separator: "/").map(String.init)
                    return parts.count > 1 && Array(parts.dropLast()) == folder
                }
            } else {
                let prefix = TrackFactory.seriesPrefix(file.displayName)
                series = all.filter { TrackFactory.seriesPrefix(($0.fileName as NSString).lastPathComponent) == prefix }
            }
            if series.isEmpty { series = all }
            let chosen = preferredFile(for: file, quality: quality) ?? file
            let index = series.firstIndex { $0.fileName == chosen.name }
                ?? series.firstIndex { ($0.fileName as NSString).deletingPathExtension.lowercased() == chosen.stem }
                ?? 0
            return (series, index)
        }

        private func trackTitle(file: ArchiveFile) -> String {
            let stem = (file.displayName as NSString).deletingPathExtension
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .trimmingCharacters(in: .whitespaces)
            if playable.count <= 1 || stem.count < 3 { return detail.title }
            return stem
        }
    }

    static func track(detail: ArchiveItemDetail, file: ArchiveFile, quality: StreamingQuality) -> PlayableTrack? {
        Context(detail: detail).track(file: file, quality: quality)
    }

    static func preferredTracks(detail: ArchiveItemDetail, quality: StreamingQuality) -> [PlayableTrack] {
        Context(detail: detail).preferredTracks(quality: quality)
    }

    static func seriesTracks(detail: ArchiveItemDetail, file: ArchiveFile, quality: StreamingQuality) -> (tracks: [PlayableTrack], startIndex: Int) {
        Context(detail: detail).seriesTracks(file: file, quality: quality)
    }

    static func seriesPrefix(_ displayName: String) -> String {
        var stem = (displayName as NSString).deletingPathExtension
        if let range = stem.range(of: "^(?i)(ep|episode|第)?\\s*\\d+", options: .regularExpression) {
            stem = String(stem[range.lowerBound..<stem.endIndex])
            return displayName
        }
        stem = stem.replacingOccurrences(of: "[\\s._-]*(?i)(ep|episode|part|第)?\\s*\\d+\\s*$", with: "", options: .regularExpression)
        return stem.trimmingCharacters(in: .whitespaces).lowercased()
    }
}
