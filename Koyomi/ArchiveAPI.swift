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
        var components = URLComponents(string: "https://archive.org/advancedsearch.php")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: buildQuery(query: query, kind: kind)),
            URLQueryItem(name: "rows", value: "\(rows)"),
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "output", value: "json")
        ]
        for field in ["identifier", "title", "creator", "date", "mediatype", "downloads", "description", "collection"] {
            items.append(URLQueryItem(name: "fl[]", value: field))
        }
        if let sortValue = sort.queryValue {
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

    func itemDetail(identifier: String) async throws -> ArchiveItemDetail {
        let encoded = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? identifier
        guard let url = URL(string: "https://archive.org/metadata/\(encoded)") else { throw ArchiveAPIError.invalidURL }
        let object = try await getJSON(url)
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
            isRestricted: restricted
        )
    }

    private func getJSON(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let message = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw ArchiveAPIError.http(http.statusCode, message)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ArchiveAPIError.emptyResponse
        }
        return object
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
        // 繁簡查詢擴展：同時搜尋原文、繁體轉簡體及簡體轉繁體的常見字形。
        // 這不是完整的中文智能搜尋，只避免因繁簡字形不同而完全找不到結果。
        let variants = ChineseVariantExpander.variants(of: trimmed)
        let clauses = variants.map { variant -> String in
            let escaped = variant.replacingOccurrences(of: "\"", with: "\\\"")
            return "(title:(\(escaped)) OR creator:(\(escaped)) OR description:(\(escaped)) OR subject:(\(escaped)) OR identifier:(\(escaped)))"
        }
        return "\(mediaClause) AND (\(clauses.joined(separator: " OR ")))"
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
            collections: stringArray(doc["collection"])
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
    static func track(detail: ArchiveItemDetail, file: ArchiveFile, quality: StreamingQuality) -> PlayableTrack? {
        let chosen = preferredFile(in: detail, for: file, quality: quality) ?? file
        guard chosen.isPlayable, let url = chosen.remoteURL(identifier: detail.identifier) else { return nil }
        let subtitle = detail.subtitleFiles.first { $0.stem == chosen.stem || $0.stem == file.stem }
            ?? detail.subtitleFiles.first
        return PlayableTrack(
            identifier: detail.identifier,
            fileName: chosen.name,
            title: trackTitle(detail: detail, file: chosen),
            creator: detail.creator,
            itemTitle: detail.title,
            mediaKind: chosen.kind,
            remoteURLString: url.absoluteString,
            coverURLString: detail.bestCoverURL?.absoluteString,
            subtitleURLString: subtitle?.remoteURL(identifier: detail.identifier)?.absoluteString,
            duration: chosen.length,
            size: chosen.size,
            format: chosen.format ?? chosen.fileExtension.uppercased(),
            isDerivative: chosen.isDerivative,
            localFileName: nil
        )
    }

    static func preferredTracks(detail: ArchiveItemDetail, quality: StreamingQuality) -> [PlayableTrack] {
        var seenStems = Set<String>()
        var tracks: [PlayableTrack] = []
        for file in detail.playableFiles {
            let chosen = preferredFile(in: detail, for: file, quality: quality) ?? file
            let key = "\(chosen.kind.rawValue)-\(chosen.stem)"
            guard seenStems.insert(key).inserted else { continue }
            if let track = track(detail: detail, file: chosen, quality: .original) {
                tracks.append(track)
            }
        }
        return tracks.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    static func preferredFile(in detail: ArchiveItemDetail, for file: ArchiveFile, quality: StreamingQuality) -> ArchiveFile? {
        let siblings = detail.playableFiles.filter { $0.stem == file.stem && $0.kind == file.kind }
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
            // 沒有衍生版時，自動模式選同組較小但仍可串流的檔案，避免預設載入巨大原檔。
            return siblings.min { ($0.size ?? .max) < ($1.size ?? .max) } ?? file
        }
    }

    private static func trackTitle(detail: ArchiveItemDetail, file: ArchiveFile) -> String {
        let stem = (file.displayName as NSString).deletingPathExtension
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if detail.playableFiles.count <= 1 || stem.count < 3 { return detail.title }
        return stem
    }
}
