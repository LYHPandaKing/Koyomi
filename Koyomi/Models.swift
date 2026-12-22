import Foundation

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case all = "全部"
    case video = "影片"
    case audio = "音樂"
    var id: String { rawValue }
    var archiveValue: String? {
        switch self {
        case .all: return nil
        case .video: return "movies"
        case .audio: return "audio"
        }
    }
}

enum ArchiveSort: String, CaseIterable, Identifiable {
    case relevance = "相關程度"
    case downloads = "下載量"
    case newest = "最新加入"
    case oldest = "最早加入"
    case title = "標題"
    var id: String { rawValue }
    var queryValue: String? {
        switch self {
        case .relevance: return nil
        case .downloads: return "downloads desc"
        case .newest: return "addeddate desc"
        case .oldest: return "addeddate asc"
        case .title: return "titleSorter asc"
        }
    }
}

enum StreamingQuality: String, Codable, CaseIterable, Identifiable {
    case automatic = "自動（串流優先）"
    case derivative = "較小衍生版"
    case original = "原檔／高質素"
    var id: String { rawValue }
}

enum RepeatMode: String, Codable, CaseIterable {
    case off = "關閉"
    case all = "全部重複"
    case one = "單曲重複"
}

struct ArchiveItemSummary: Identifiable, Codable, Hashable {
    var identifier: String
    var title: String
    var creator: String?
    var date: String?
    var mediaType: String?
    var downloads: Int?
    var description: String?
    var collections: [String]
    var addedDate: String? = nil
    var uploader: String? = nil
    var id: String { identifier }
    var coverURL: URL? { URL(string: "https://archive.org/services/img/\(identifier)") }
    var year: String? {
        guard let date, date.count >= 4 else { return nil }
        return String(date.prefix(4))
    }
    var kind: MediaKind {
        mediaType == "audio" ? .audio : .video
    }
}

struct ArchiveFile: Identifiable, Codable, Hashable {
    var name: String
    var format: String?
    var source: String?
    var size: Int64?
    var length: TimeInterval?
    var md5: String?
    var sha1: String?
    var isPrivate: Bool
    var id: String { name }
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    var isDerivative: Bool { source?.lowercased() == "derivative" }
    var isOriginal: Bool { source?.lowercased() == "original" }
    var isSubtitle: Bool { ["srt", "ass", "ssa", "vtt", "sbv"].contains(fileExtension) }
    var isVideo: Bool {
        ["mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts", "mpg", "mpeg", "ogv", "wmv", "flv", "3gp"].contains(fileExtension)
    }
    var isAudio: Bool {
        ["mp3", "m4a", "aac", "flac", "ogg", "oga", "opus", "wav", "aif", "aiff", "wma", "mid", "midi"].contains(fileExtension)
    }
    var isImage: Bool { ["jpg", "jpeg", "png", "webp"].contains(fileExtension) && !isPrivate }
    var isPlayable: Bool { (isVideo || isAudio) && !isPrivate }
    var kind: MediaKind { isAudio && !isVideo ? .audio : .video }
    var stem: String {
        var value = (name as NSString).deletingPathExtension.lowercased()
        let suffixes = ["_512kb", "_ia", "_vbr", "_64kb", "_128kb", "_256kb", "_320kb", ".ia", "_thumb"]
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes where value.hasSuffix(suffix) {
                value = String(value.dropLast(suffix.count))
                changed = true
            }
        }
        return value
    }
    var displayName: String { (name as NSString).lastPathComponent }
    var sourceLabel: String {
        if isPrivate { return "受限制" }
        if isDerivative { return "衍生版" }
        if isOriginal { return "原檔" }
        return source ?? "檔案"
    }
    /// metadata 回傳 server/dir 時直連實際下載伺服器，免 archive.org/download 跳轉
    /// （實測直連攞 8 MiB 約快一倍）；沒有伺服器資料時退回 download 連結。
    func remoteURL(identifier: String, server: String? = nil, dir: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        let encodedName = name.split(separator: "/").map { part in
            String(part).addingPercentEncoding(withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "#?"))) ?? String(part)
        }.joined(separator: "/")
        if let server, let dir, !server.isEmpty, !dir.isEmpty {
            components.host = server
            let cleanDir = dir.hasPrefix("/") ? String(dir.dropFirst()) : dir
            let encodedDir = cleanDir.split(separator: "/").map { part in
                String(part).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(part)
            }.joined(separator: "/")
            components.percentEncodedPath = "/\(encodedDir)/\(encodedName)"
        } else {
            components.host = "archive.org"
            let encodedIdentifier = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? identifier
            components.percentEncodedPath = "/download/\(encodedIdentifier)/\(encodedName)"
        }
        return components.url
    }
    var folderPath: [String] {
        let parts = name.split(separator: "/").map(String.init)
        return parts.count > 1 ? Array(parts.dropLast()) : []
    }
}

struct ArchiveItemDetail: Identifiable, Codable, Hashable {
    var identifier: String
    var title: String
    var creator: String?
    var description: String?
    var date: String?
    var language: String?
    var mediaType: String?
    var collections: [String]
    var files: [ArchiveFile]
    var isRestricted: Bool
    var uploader: String? = nil
    var subjects: [String] = []
    var server: String? = nil
    var dir: String? = nil
    var id: String { identifier }
    var coverURL: URL? { URL(string: "https://archive.org/services/img/\(identifier)") }
    var bestCoverURL: URL? { bestCoverFile?.remoteURL(identifier: identifier, server: server, dir: dir) ?? coverURL }
    var bestCoverFile: ArchiveFile? {
        let images = files.filter(\.isImage)
        guard !images.isEmpty else { return nil }
        func score(_ file: ArchiveFile) -> Int {
            let name = file.name.lowercased()
            var value = 0
            if ["cover", "front", "folder", "poster", "album", "artwork"].contains(where: { name.contains($0) }) { value += 100 }
            if file.isOriginal { value += 40 }
            if name.contains("__ia_thumb") { value -= 80 }
            if name.contains(".thumbs/") || (file.format ?? "").localizedCaseInsensitiveContains("thumbnail") { value -= 30 }
            // 檔案大小可粗略反映解像度；封頂避免選中異常巨大的掃描圖。
            value += min(35, Int((file.size ?? 0) / 100_000))
            if (file.size ?? 0) > 8_000_000 { value -= 25 }
            return value
        }
        return images.max { score($0) < score($1) }
    }
    var playableFiles: [ArchiveFile] { files.filter(\.isPlayable) }
    var subtitleFiles: [ArchiveFile] { files.filter { $0.isSubtitle && !$0.isPrivate } }
    var mediaTypeLabel: String? {
        switch mediaType {
        case "movies": return "影片"
        case "audio": return "音樂"
        case "texts": return "文字"
        case "image": return "圖片"
        case "collection": return "集合"
        case "data": return "資料"
        case "software": return "軟件"
        default: return nil
        }
    }
    func fileURL(_ file: ArchiveFile) -> URL? { file.remoteURL(identifier: identifier, server: server, dir: dir) }
    var summary: ArchiveItemSummary {
        ArchiveItemSummary(identifier: identifier, title: title, creator: creator, date: date, mediaType: mediaType, downloads: nil, description: description, collections: collections)
    }
}

struct PlayableTrack: Identifiable, Codable, Hashable {
    var identifier: String
    var fileName: String
    var title: String
    var creator: String?
    var itemTitle: String
    var mediaKind: MediaKind
    var remoteURLString: String
    var coverURLString: String?
    var subtitleURLString: String?
    var duration: TimeInterval?
    var size: Int64?
    var format: String?
    var isDerivative: Bool
    var localFileName: String?
    var id: String { "\(identifier)/\(fileName)" }
    var remoteURL: URL? { URL(string: remoteURLString) }
    var coverURL: URL? { coverURLString.flatMap(URL.init(string:)) }
    var subtitleURL: URL? { subtitleURLString.flatMap(URL.init(string:)) }
    var isVideo: Bool { mediaKind == .video }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var tracks: [PlayableTrack] = []
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

struct FavoriteRecord: Identifiable, Codable, Hashable {
    var id: String
    var item: ArchiveItemSummary?
    var track: PlayableTrack?
    var addedAt: Date = Date()
}

struct HistoryRecord: Identifiable, Codable, Hashable {
    var id: String { track.id }
    var track: PlayableTrack
    var position: TimeInterval
    var duration: TimeInterval
    var completed: Bool
    var updatedAt: Date
}

struct DownloadRecord: Identifiable, Codable, Hashable {
    enum State: String, Codable {
        case queued = "等待中"
        case downloading = "下載中"
        case paused = "已暫停"
        case completed = "已完成"
        case failed = "失敗"
    }
    var id: String { track.id }
    var track: PlayableTrack
    var state: State
    var progress: Double
    var downloadedBytes: Int64
    var totalBytes: Int64
    var localFileName: String?
    var resumeData: Data?
    var errorMessage: String?
    var updatedAt: Date = Date()
}

struct AppSettings: Codable, Equatable {
    var streamingQuality: StreamingQuality = .automatic
    var cacheLimitMB: Int = 512
    var prefetchOnMobileData: Bool = false
    var backgroundPlayback: Bool = true
    var subtitlesEnabledByDefault: Bool = true
    var resumePlayback: Bool = true
    var highQualityThumbnails: Bool = true
    /// 播放器 OSD 資訊列：控制隱藏時仍長駐顯示時間、速度、進度、電量。
    var playerOSDEnabled: Bool = true
    /// 首頁地區：自動（IP 國家／裝置地區）或手動地區名。
    var homeRegion: String = "自動"

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        streamingQuality = try container.decodeIfPresent(StreamingQuality.self, forKey: .streamingQuality) ?? .automatic
        cacheLimitMB = try container.decodeIfPresent(Int.self, forKey: .cacheLimitMB) ?? 512
        prefetchOnMobileData = try container.decodeIfPresent(Bool.self, forKey: .prefetchOnMobileData) ?? false
        backgroundPlayback = try container.decodeIfPresent(Bool.self, forKey: .backgroundPlayback) ?? true
        subtitlesEnabledByDefault = try container.decodeIfPresent(Bool.self, forKey: .subtitlesEnabledByDefault) ?? true
        resumePlayback = try container.decodeIfPresent(Bool.self, forKey: .resumePlayback) ?? true
        highQualityThumbnails = try container.decodeIfPresent(Bool.self, forKey: .highQualityThumbnails) ?? true
        playerOSDEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerOSDEnabled) ?? true
        homeRegion = try container.decodeIfPresent(String.self, forKey: .homeRegion) ?? "自動"
    }
}

enum Formatters {
    static func bytes(_ value: Int64?) -> String {
        guard let value else { return "大小未知" }
        if value <= 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
    static func duration(_ seconds: TimeInterval?) -> String {
        // 0 秒係有效位置（起播 00:00），唔係未知；只有 nil／負數／NaN 先未知。
        // build 11 OSD 同進度左邊喺 0 秒顯示「長度未知」就係呢度。
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "長度未知" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
    static func count(_ value: Int?) -> String {
        guard let value else { return "—" }
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1fK", Double(value) / 1_000) }
        return "\(value)"
    }
    static func cleanHTML(_ value: String?) -> String {
        guard var value, !value.isEmpty else { return "" }
        value = value.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        value = value.replacingOccurrences(of: "</p>\\s*<p[^>]*>", with: "\n\n", options: [.regularExpression, .caseInsensitive])
        value = value.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "]
        for (key, replacement) in entities { value = value.replacingOccurrences(of: key, with: replacement) }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
