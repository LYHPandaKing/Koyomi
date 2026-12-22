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
    private static let parallelParts = 8 // 每份 512KiB，慢連接拖累範圍細

    struct Route {
        var upstream: URL
        var size: Int64
        var cacheKey: String
        var fileExtension: String = ""
        var mimeType: String = "application/octet-stream"
    }

    /// 上游實際下載總位元組（供 OSD 加載速度計算；快取命中不計）。
    private let counterLock = NSLock()
    private var downloadedBytesTotal: Int64 = 0
    var totalDownloadedBytes: Int64 {
        counterLock.lock(); defer { counterLock.unlock() }
        return downloadedBytesTotal
    }
    private func addDownloaded(_ bytes: Int) {
        counterLock.lock(); downloadedBytesTotal += Int64(bytes); counterLock.unlock()
    }

    static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "m4a", "aac": return "audio/mp4"
        case "flac": return "audio/flac"
        case "ogg", "oga", "opus": return "audio/ogg"
        case "wav": return "audio/wav"
        default: return "application/octet-stream"
        }
    }

    /// 進行中的分部下載（去重）：預熱同播放器同時要同一段時共用同一任務，
    /// 舊做法重複下載同一段，互相搶頻寬，起播速度跌到接近零。
    private let inFlightLock = NSLock()
    private var inFlight: [String: Task<Data?, Never>] = [:]

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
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
        let ext = (track.fileName as NSString).pathExtension.lowercased()
        queue.sync {
            routes[key] = Route(upstream: upstream, size: size, cacheKey: key,
                                fileExtension: ext, mimeType: Self.mimeType(forExtension: ext))
        }
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        return URL(string: "http://127.0.0.1:\(port)/stream/\(key)\(suffix)")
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
    func prioritize(track: PlayableTrack, position: TimeInterval, secondsAhead: TimeInterval = 0) {
        guard let upstream = track.remoteURL, let size = track.size, size > 0,
              let duration = track.duration, duration > 0 else { return }
        let key = Self.cacheKey(for: track)
        let offset = Int64(min(max(0, position / duration), 1) * Double(size))
        let firstSegment = offset / Self.segmentBytes
        warmTasks[key]?.cancel()
        let ext = (track.fileName as NSString).pathExtension.lowercased()
        let route = Route(upstream: upstream, size: size, cacheKey: key,
                          fileExtension: ext, mimeType: Self.mimeType(forExtension: ext))
        queue.sync { routes[key] = route }
        let lastSegment = (size - 1) / Self.segmentBytes
        warmTasks[key] = Task { [weak self] in
            guard let self else { return }
            // 第一批：起播段＋檔尾索引段（MKV cues／MP4 moov）平行。
            var firstBatch = [firstSegment]
            if lastSegment != firstSegment { firstBatch.append(lastSegment) }
            await withTaskGroup(of: Void.self) { group in
                for index in firstBatch {
                    group.addTask { _ = await self.segmentData(route: route, index: index) }
                }
            }
            guard !Task.isCancelled else { return }
            // 其後逐段順序暖連續段（每段內 8 份平行），唔再一次過開
            // 十幾段幾十條連接互相搶頻寬同排隊。預載 60 秒就暖足
            // 覆蓋 60 秒碼率嘅連續段，達標先播。
            let bytesPerSecond = Double(size) / duration
            let aheadBytes = secondsAhead > 0
                ? Int64(bytesPerSecond * secondsAhead)
                : 3 * Self.segmentBytes
            let endOffset = min(size, offset + aheadBytes)
            var index = firstSegment + 1
            while index * Self.segmentBytes < endOffset, index <= lastSegment {
                if Task.isCancelled { return }
                _ = await self.segmentData(route: route, index: index)
                index += 1
            }
            // 大索引尾段最後補（Aniplex moov 26MiB 類），唔搶起播頻寬。
            if lastSegment - 1 > firstSegment {
                _ = await self.segmentData(route: route, index: lastSegment - 1)
            }
        }
    }

    /// 由指定位置起連續已快取段可覆蓋幾多秒（預載達標判斷用，
    /// 唔依賴暫停時未必推進嘅 playableTime）。
    func cachedAheadSeconds(track: PlayableTrack, position: TimeInterval) -> TimeInterval {
        guard let size = track.size, size > 0, let duration = track.duration, duration > 0 else { return 0 }
        let key = Self.cacheKey(for: track)
        let offset = Int64(min(max(0, position / duration), 1) * Double(size))
        var index = offset / Self.segmentBytes
        var cachedBytes: Int64 = 0
        while index * Self.segmentBytes < size {
            let route = Route(upstream: track.remoteURL ?? URL(fileURLWithPath: "/"), size: size, cacheKey: key)
            let url = segmentURL(route: route, index: index)
            let expected = min(Self.segmentBytes, size - index * Self.segmentBytes)
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            guard (attrs?[.size] as? NSNumber)?.int64Value == expected else { break }
            cachedBytes += expected
            index += 1
        }
        return Double(cachedBytes) / (Double(size) / duration)
    }

    /// 目標位置分段是否已在快取：已快取 seek 不應再顯示緩衝等待。
    func isCached(track: PlayableTrack, position: TimeInterval) -> Bool {
        guard let size = track.size, size > 0, let duration = track.duration, duration > 0 else { return false }
        let key = Self.cacheKey(for: track)
        let offset = Int64(min(max(0, position / duration), 1) * Double(size))
        let index = offset / Self.segmentBytes
        let route = Route(upstream: track.remoteURL ?? URL(fileURLWithPath: "/"), size: size, cacheKey: key)
        let url = segmentURL(route: route, index: index)
        let expected = min(Self.segmentBytes, size - index * Self.segmentBytes)
        let attrs = try? fileManager.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value == expected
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
        let key = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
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
            "Content-Type": route.mimeType,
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
        // 逐段供應：每段拆四份平行下載，按次序即到即寫出——第一份到就
        // 開始供應，唔使等齊成段 4MiB 先有第一個 byte（起播慢根源之一）。
        var offset = rangeStart
        while offset <= rangeEnd {
            let index = offset / Self.segmentBytes
            let segmentStart = index * Self.segmentBytes
            let segmentEnd = min(segmentStart + Self.segmentBytes, route.size) - 1
            let sliceEnd = min(segmentEnd, rangeEnd)
            guard await sendSegmentSlice(connection, route: route, index: index,
                                         from: offset, to: sliceEnd) else {
                connection.cancel()
                return
            }
            offset = sliceEnd + 1
        }
        connection.cancel()
    }

    // MARK: - Segments

    private func segmentURL(route: Route, index: Int64) -> URL {
        segmentFolder.appendingPathComponent("\(route.cacheKey)-\(index).seg")
    }

    /// 供應一段之內 [from, to] 範圍：四份平行下載，按次序即到即寫出；
    /// 齊段時順手寫入快取。任何一份最終失敗回 false，由播放器重試請求，
    /// 代理內部已先重試三次。
    private func sendSegmentSlice(_ connection: NWConnection, route: Route, index: Int64,
                                  from: Int64, to: Int64) async -> Bool {
        let start = index * Self.segmentBytes
        let end = min(start + Self.segmentBytes, route.size) - 1
        let expected = Int(end - start + 1)
        let fileURL = segmentURL(route: route, index: index)
        if let cached = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]), cached.count == expected {
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
            let slice = cached.subdata(in: Int(from - start)..<Int(to - start) + 1)
            return await sendInChunks(connection, slice)
        }
        let partSize = (expected + Self.parallelParts - 1) / Self.parallelParts
        var tasks: [(start: Int64, end: Int64, task: Task<Data?, Never>)] = []
        for part in 0..<Self.parallelParts {
            let partStart = start + Int64(part * partSize)
            if partStart > end { break }
            let partEnd = min(partStart + Int64(partSize), end + 1) - 1
            tasks.append((partStart, partEnd, fetchRangeTask(route: route, start: partStart, end: partEnd)))
        }
        var combined = Data()
        combined.reserveCapacity(expected)
        var complete = true
        for entry in tasks {
            guard let data = await entry.task.value else { return false }
            combined.append(data)
            // 只寫出請求範圍內的部份，其餘留作快取組裝。
            let overlapStart = max(from, entry.start)
            let overlapEnd = min(to, entry.end)
            if overlapStart <= overlapEnd {
                let slice = data.subdata(in: Int(overlapStart - entry.start)..<Int(overlapEnd - entry.start) + 1)
                if !(await sendInChunks(connection, slice)) { complete = false; break }
            }
        }
        if complete && combined.count == expected {
            let toWrite = combined
            Task.detached(priority: .utility) { try? toWrite.write(to: fileURL, options: [.atomic]) }
        }
        return complete
    }

    private func sendInChunks(_ connection: NWConnection, _ data: Data) async -> Bool {
        var chunkStart = 0
        while chunkStart < data.count {
            let chunkEnd = min(chunkStart + 256 * 1024, data.count)
            if !(await sendData(connection, data.subdata(in: chunkStart..<chunkEnd))) {
                return false
            }
            chunkStart = chunkEnd
        }
        return true
    }

    private func segmentData(route: Route, index: Int64) async -> Data? {
        let start = index * Self.segmentBytes
        guard start < route.size else { return nil }
        let end = min(start + Self.segmentBytes, route.size) - 1
        let expected = Int(end - start + 1)
        let fileURL = segmentURL(route: route, index: index)
        if let cached = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]), cached.count == expected {
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
            return cached
        }
        let partSize = (expected + Self.parallelParts - 1) / Self.parallelParts
        var tasks: [Task<Data?, Never>] = []
        for part in 0..<Self.parallelParts {
            let partStart = start + Int64(part * partSize)
            if partStart > end { break }
            let partEnd = min(partStart + Int64(partSize), end + 1) - 1
            tasks.append(fetchRangeTask(route: route, start: partStart, end: partEnd))
        }
        var combined = Data()
        combined.reserveCapacity(expected)
        for task in tasks {
            guard let data = await task.value else { return nil }
            combined.append(data)
        }
        guard combined.count == expected else { return nil }
        let toWrite = combined
        Task.detached(priority: .utility) { try? toWrite.write(to: fileURL, options: [.atomic]) }
        return combined
    }

    /// 一份 Range 下載（去重＋重試）：同一範圍同時被預熱同播放器請求時
    /// 共用同一任務；失敗自動重試三次（短暫停頓），唔好一份失敗就令
    /// 成段作廢、播放器無限緩衝。完成即計入下載量，OSD 速度反映實況。
    private func fetchRangeTask(route: Route, start: Int64, end: Int64) -> Task<Data?, Never> {
        let key = "\(route.cacheKey)|\(start)-\(end)"
        inFlightLock.lock()
        if let existing = inFlight[key] {
            inFlightLock.unlock()
            return existing
        }
        let task = Task<Data?, Never> { [session] in
            defer {
                self.inFlightLock.lock()
                self.inFlight[key] = nil
                self.inFlightLock.unlock()
            }
            for attempt in 0..<3 {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 700_000_000)
                }
                var request = URLRequest(url: route.upstream)
                request.timeoutInterval = 30
                request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
                // 串流接收＋停滯取消：IA 個別連接實測可慢至約 24KB/s，
                // session.data 等齊成份先回，慢連接拖住成段幾十秒。
                // 5 秒無新數據、或 6 秒平均低過 48KB/s 就取消換連接重試；
                // 位元組即到即計入 OSD 速度（重試只計新增部份）。
                let expected = Int(end - start + 1)
                var counted = 0
                let fetcher = RangeFetcher(session: session)
                if let data = await fetcher.fetch(request: request, expected: expected,
                                                  onBytes: { received in
                                                      if received > counted {
                                                          self.addDownloaded(received - counted)
                                                          counted = received
                                                      }
                                                  }),
                   data.count == expected {
                    return data
                }
            }
            return nil
        }
        inFlight[key] = task
        inFlightLock.unlock()
        return task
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

/// 單份 Range 串流下載：逐塊接收、停滯／過慢自動取消俾呼叫方換連接重試。
private final class RangeFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let session: URLSession
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Data?, Never>?
    private var buffer = Data()
    private var expected = 0
    private var onBytes: ((Int) -> Void)?
    private var startedAt = Date()
    private var lastDataAt = Date()
    private var watchdog: Task<Void, Never>?
    private var finished = false
    private let lock = NSLock()

    init(session: URLSession) { self.session = session }

    func fetch(request: URLRequest, expected: Int,
               onBytes: @escaping (Int) -> Void) async -> Data? {
        self.expected = expected
        self.onBytes = onBytes
        buffer.reserveCapacity(expected)
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let task = session.dataTask(with: request)
            task.delegate = self
            self.task = task
            startedAt = Date()
            lastDataAt = Date()
            task.resume()
            watchdog = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self else { return }
                    self.lock.lock()
                    let done = self.finished
                    let idle = Date().timeIntervalSince(self.lastDataAt)
                    let elapsed = Date().timeIntervalSince(self.startedAt)
                    let received = self.buffer.count
                    self.lock.unlock()
                    if done { return }
                    let tooSlow = elapsed > 6 && Double(received) / elapsed < 48 * 1024
                    if idle > 5 || tooSlow {
                        self.task?.cancel()
                        return
                    }
                }
            }
        }
    }

    private func finish(_ data: Data?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        watchdog?.cancel()
        continuation?.resume(returning: data)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, http.statusCode != 206 {
            completionHandler(.cancel)
            finish(nil)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        buffer.append(data)
        lastDataAt = Date()
        let received = buffer.count
        lock.unlock()
        onBytes?(received)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let data = buffer
        lock.unlock()
        finish(error == nil && data.count == expected ? data : nil)
    }
}
