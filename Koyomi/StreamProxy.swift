import Foundation
import Network

/// 本機串流代理：播放器向 127.0.0.1 發 Range 請求，代理以多條平行連接
/// 向 Internet Archive 直連伺服器攞分段，並把分段寫入快取。
/// 實測單連接加跳轉明顯慢過平行 Range；代理令原檔串流同 seek 都受惠，
/// 而且重播／seek 回已快取位置即時供應，不再等網絡。
final class StreamProxy: @unchecked Sendable {
    static let shared = StreamProxy()

    private let queue = DispatchQueue(label: "com.koyomi.stream-proxy")
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var routes: [String: Route] = [:]
    private var warmTasks: [String: Task<Void, Never>] = [:]
    private let session: URLSession
    private let fileManager = FileManager.default
    /// 分段大小：4 MiB 一段，每段再拆 4 條平行連接。
    static let segmentBytes: Int64 = 4 * 1024 * 1024
    private static let parallelParts = 4

    struct Route {
        var upstream: URL
        var size: Int64
        var cacheKey: String
    }

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = true
        session = URLSession(configuration: configuration)
    }

    var segmentFolder: URL {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let folder = base.appendingPathComponent("KoyomiSegments", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 為一首／一集登記代理路線，回傳播放器應用的本機 URL；代理起不到就回 nil，呼叫方退回直連。
    func proxyURL(for track: PlayableTrack) -> URL? {
        guard let upstream = track.remoteURL, upstream.scheme == "https" || upstream.scheme == "http",
              let size = track.size, size > 8 * 1024 * 1024 else { return nil }
        guard startIfNeeded() else { return nil }
        let key = Self.cacheKey(for: track)
        queue.sync { routes[key] = Route(upstream: upstream, size: size, cacheKey: key) }
        return URL(string: "http://127.0.0.1:\(port)/stream/\(key)")
    }

    static func cacheKey(for track: PlayableTrack) -> String {
        let raw = track.id
        var hash: UInt64 = 1469598103934665603
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(hash, radix: 16)
    }

    /// seek／起播時預先暖目標位置起數段，取消先前暖段，優先供應新位置。
    func prioritize(track: PlayableTrack, position: TimeInterval) {
        guard let upstream = track.remoteURL, let size = track.size, size > 0,
              let duration = track.duration, duration > 0 else { return }
        let key = Self.cacheKey(for: track)
        let offset = Int64(min(max(0, position / duration), 1) * Double(size))
        let firstSegment = offset / Self.segmentBytes
        warmTasks[key]?.cancel()
        let route = Route(upstream: upstream, size: size, cacheKey: key)
        warmTasks[key] = Task { [weak self] in
            guard let self else { return }
            for index in firstSegment..<(firstSegment + 3) {
                if Task.isCancelled { return }
                _ = await self.segmentData(route: route, index: index)
            }
        }
    }

    func cancelWarm(track: PlayableTrack) {
        warmTasks[Self.cacheKey(for: track)]?.cancel()
    }

    /// 分段快取用量及按上限清理（最舊先刪）。
    func enforceSegmentLimit(limitMB: Int) {
        let limit = Int64(limitMB) * 1024 * 1024
        let urls = (try? fileManager.contentsOfDirectory(at: segmentFolder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        var entries: [(url: URL, size: Int64, date: Date)] = urls.map { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (url, Int64(values?.fileSize ?? 0), values?.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        entries.sort { $0.date < $1.date }
        for entry in entries where total > limit {
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    var segmentUsageBytes: Int64 {
        let urls = (try? fileManager.contentsOfDirectory(at: segmentFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func clearSegments() {
        warmTasks.values.forEach { $0.cancel() }
        warmTasks.removeAll()
        try? fileManager.removeItem(at: segmentFolder)
        try? fileManager.createDirectory(at: segmentFolder, withIntermediateDirectories: true)
    }

    // MARK: - Listener

    private func startIfNeeded() -> Bool {
        if listener != nil, port != 0 { return true }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: .any)
            let semaphore = DispatchSemaphore(value: 0)
            var started = false
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.port = listener.port?.rawValue ?? 0
                    started = self?.port != 0
                    semaphore.signal()
                case .failed, .cancelled:
                    semaphore.signal()
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
            _ = semaphore.wait(timeout: .now() + 3)
            guard started else {
                listener.cancel()
                return false
            }
            self.listener = listener
            return true
        } catch {
            return false
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(connection, buffer: Data())
    }

    private func receiveRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let header = String(data: buffer[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
                Task { await self.respond(connection, header: header) }
            } else if isComplete || error != nil || buffer.count > 64 * 1024 {
                connection.cancel()
            } else {
                self.receiveRequest(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, header: String) async {
        let lines = header.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { connection.cancel(); return }
        let parts = requestLine.split(separator: " ").map(String.init)
        guard parts.count >= 2 else { connection.cancel(); return }
        let method = parts[0].uppercased()
        let path = parts[1]
        let key = (path as NSString).lastPathComponent
        let route = queue.sync { routes[key] }
        guard let route else {
            send(connection, status: "404 Not Found", headers: ["Content-Length": "0"], body: nil)
            return
        }
        var rangeStart: Int64 = 0
        var rangeEnd: Int64 = route.size - 1
        var isRange = false
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, pair[0].lowercased() == "range" else { continue }
            // bytes=start-end / bytes=start- / bytes=-suffix
            let value = pair[1].replacingOccurrences(of: "bytes=", with: "")
            let bounds = value.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if bounds.count == 2 {
                isRange = true
                if bounds[0].isEmpty, let suffix = Int64(bounds[1]) {
                    rangeStart = max(0, route.size - suffix)
                    rangeEnd = route.size - 1
                } else {
                    rangeStart = Int64(bounds[0]) ?? 0
                    rangeEnd = bounds[1].isEmpty ? route.size - 1 : min(Int64(bounds[1]) ?? route.size - 1, route.size - 1)
                }
            }
        }
        guard rangeStart <= rangeEnd, rangeStart < route.size else {
            send(connection, status: "416 Range Not Satisfiable",
                 headers: ["Content-Range": "bytes */\(route.size)", "Content-Length": "0"], body: nil)
            return
        }
        let length = rangeEnd - rangeStart + 1
        var headers: [String: String] = [
            "Content-Length": "\(length)",
            "Accept-Ranges": "bytes",
            "Content-Type": "application/octet-stream",
            "Connection": "close"
        ]
        if isRange {
            headers["Content-Range"] = "bytes \(rangeStart)-\(rangeEnd)/\(route.size)"
        }
        let status = isRange ? "206 Partial Content" : "200 OK"
        guard sendHeaders(connection, status: status, headers: headers) else { return }
        if method == "HEAD" {
            connection.cancel()
            return
        }
        // 逐段供應：段內平行下載，段與段之間順序寫出，播放器可邊收邊播。
        var offset = rangeStart
        while offset <= rangeEnd {
            let index = offset / Self.segmentBytes
            guard let segment = await segmentData(route: route, index: index) else {
                connection.cancel()
                return
            }
            let segmentStart = index * Self.segmentBytes
            let sliceStart = Int(offset - segmentStart)
            let sliceEnd = min(segment.count, Int(rangeEnd - segmentStart) + 1)
            guard sliceStart < sliceEnd else { break }
            let slice = segment.subdata(in: sliceStart..<sliceEnd)
            let sent = await sendData(connection, slice)
            if !sent { return }
            offset = segmentStart + Int64(sliceEnd)
        }
        connection.cancel()
    }

    // MARK: - Segments

    private func segmentURL(route: Route, index: Int64) -> URL {
        segmentFolder.appendingPathComponent("\(route.cacheKey)-\(index).seg")
    }

    private func segmentData(route: Route, index: Int64) async -> Data? {
        let start = index * Self.segmentBytes
        guard start < route.size else { return nil }
        let end = min(start + Self.segmentBytes, route.size) - 1
        let expected = Int(end - start + 1)
        let fileURL = segmentURL(route: route, index: index)
        if let cached = try? Data(contentsOf: fileURL), cached.count == expected {
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
            return cached
        }
        // 一段拆四份平行攞，合併後寫入快取再供應。
        let parts = Self.parallelParts
        let partSize = (expected + parts - 1) / parts
        let fetched: [Int: Data] = await withTaskGroup(of: (Int, Data?).self) { group in
            for part in 0..<parts {
                let partStart = start + Int64(part * partSize)
                if partStart > end { break }
                let partEnd = min(partStart + Int64(partSize), end + 1) - 1
                group.addTask { [session] in
                    var request = URLRequest(url: route.upstream)
                    request.setValue("bytes=\(partStart)-\(partEnd)", forHTTPHeaderField: "Range")
                    request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
                    guard let (data, response) = try? await session.data(for: request),
                          let http = response as? HTTPURLResponse,
                          http.statusCode == 206,
                          data.count == Int(partEnd - partStart + 1) else {
                        return (part, nil)
                    }
                    return (part, data)
                }
            }
            var results: [Int: Data] = [:]
            for await (part, data) in group {
                if let data { results[part] = data }
            }
            return results
        }
        var combined = Data()
        combined.reserveCapacity(expected)
        for part in 0..<parts {
            let partStart = start + Int64(part * partSize)
            if partStart > end { break }
            guard let data = fetched[part] else { return nil }
            combined.append(data)
        }
        guard combined.count == expected else { return nil }
        try? combined.write(to: fileURL, options: [.atomic])
        return combined
    }

    // MARK: - Sending

    @discardableResult
    private func sendHeaders(_ connection: NWConnection, status: String, headers: [String: String]) -> Bool {
        var text = "HTTP/1.1 \(status)\r\n"
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            text += "\(name): \(value)\r\n"
        }
        text += "\r\n"
        let semaphore = DispatchSemaphore(value: 0)
        var ok = false
        connection.send(content: Data(text.utf8), completion: .contentProcessed { error in
            ok = error == nil
            semaphore.signal()
        })
        _ = semaphore.wait(timeout: .now() + 10)
        return ok
    }

    private func send(_ connection: NWConnection, status: String, headers: [String: String], body: Data?) {
        _ = sendHeaders(connection, status: status, headers: headers)
        connection.cancel()
    }

    private func sendData(_ connection: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }
}
