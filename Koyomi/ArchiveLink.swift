import Foundation

enum ArchiveLinkDestination: Equatable {
    case item(identifier: String, fileName: String?)
    case collection(identifier: String)
    case uploader(String)
    case search(String)
    case invalid(String)
}

enum ArchiveLinkParser {
    /// 回傳 nil 表示輸入不是連結，應按一般關鍵字搜尋。
    static func parse(_ raw: String) -> ArchiveLinkDestination? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        let looksLikeHost = lower.hasPrefix("archive.org/") || lower.hasPrefix("www.archive.org/")
            || lower.contains(".archive.org/")
        guard hasScheme || looksLikeHost else { return nil }
        guard !text.contains(" ") else {
            return .invalid("連結格式不正確，請貼上完整的 Internet Archive 連結。")
        }

        let urlText = hasScheme ? text : "https://\(text)"
        guard let components = URLComponents(string: urlText),
              let host = components.host?.lowercased() else {
            return .invalid("連結格式不正確，請貼上完整的 Internet Archive 連結。")
        }
        guard host == "archive.org" || host == "www.archive.org" || host.hasSuffix(".archive.org") else {
            return .invalid("這不是 Internet Archive 連結。請貼上 archive.org 連結，或輸入關鍵字搜尋。")
        }

        // URLComponents.path 已作 percent-decoding。
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let queryItems = components.queryItems ?? []
        func queryValue(_ names: [String]) -> String? {
            for name in names {
                if let value = queryItems.first(where: { $0.name == name })?.value,
                   !value.trimmingCharacters(in: .whitespaces).isEmpty {
                    return value
                }
            }
            return nil
        }

        // 下載伺服器主機，例如 ia800300.us.archive.org/12/items/<identifier>/<file>
        if host != "archive.org" && host != "www.archive.org" {
            if let itemsIndex = parts.firstIndex(of: "items"), parts.count > itemsIndex + 1 {
                let identifier = parts[itemsIndex + 1]
                let file = parts.count > itemsIndex + 2 ? parts[(itemsIndex + 2)...].joined(separator: "/") : nil
                return .item(identifier: identifier, fileName: file)
            }
            if parts.count >= 2 {
                return .item(identifier: parts[0], fileName: parts[1...].joined(separator: "/"))
            }
            return .invalid("未能辨認此 Internet Archive 連結。")
        }

        guard let first = parts.first?.lowercased() else {
            return .invalid("未能辨認此 Internet Archive 連結。")
        }

        switch first {
        case "details":
            guard parts.count >= 2 else { break }
            let identifier = parts[1]
            if identifier.hasPrefix("@") {
                let user = String(identifier.dropFirst())
                if !user.isEmpty { return .uploader(user) }
                break
            }
            let file = parts.count >= 3 ? parts[2...].joined(separator: "/") : nil
            return .item(identifier: identifier, fileName: file)
        case "download", "stream":
            guard parts.count >= 2 else { break }
            let file = parts.count >= 3 ? parts[2...].joined(separator: "/") : nil
            return .item(identifier: parts[1], fileName: file)
        case "embed", "metadata":
            guard parts.count >= 2 else { break }
            return .item(identifier: parts[1], fileName: nil)
        case "services":
            if parts.count >= 3, parts[1].lowercased() == "img" {
                return .item(identifier: parts[2], fileName: nil)
            }
        case "collections", "collection":
            guard parts.count >= 2 else { break }
            return .collection(identifier: parts[1])
        case "advancedsearch.php", "search":
            if let query = queryValue(["q", "query"]) {
                return destination(forSearchQuery: query)
            }
            return .invalid("此搜尋連結沒有查詢內容。")
        default:
            break
        }
        return .invalid("未能辨認此 Internet Archive 連結。支援項目、檔案、集合、上載者及搜尋連結。")
    }

    private static func destination(forSearchQuery query: String) -> ArchiveLinkDestination {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let collection = fieldValue(in: trimmed, field: "collection") {
            return .collection(identifier: collection)
        }
        for field in ["_uploader_useritem", "_uploader_screenname", "uploader"] {
            if let uploader = fieldValue(in: trimmed, field: field), !uploader.contains("@") || uploader.hasPrefix("@") {
                return .uploader(uploader.hasPrefix("@") ? String(uploader.dropFirst()) : uploader)
            }
        }
        return .search(trimmed)
    }

    private static func fieldValue(in query: String, field: String) -> String? {
        // 支援 collection:abc、collection:"abc"、collection:(abc)
        let pattern = "(?i)\(field)\\s*:\\s*(?:\"([^\"]+)\"|\\(([^)]+)\\)|([^\\s)]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)) else {
            return nil
        }
        for index in 1...3 {
            if let range = Range(match.range(at: index), in: query) {
                let value = String(query[range]).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    /// 形似 identifier 的單一字串（例如 Tears-of-Steel），供介面提供「直接開啟」建議。
    static func identifierSuggestion(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 5, !text.contains(" "),
              text.contains("-") || text.contains("_") || text.contains(".") else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard text.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let first = text.first, first.isLetter || first.isNumber else { return nil }
        return text
    }
}
