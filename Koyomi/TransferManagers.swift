import Foundation
import Network

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    @Published var records: [DownloadRecord] = [] { didSet { saveRecords() } }
    @Published var storageUsed: Int64 = 0

    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var isLoading = false
    private let fileManager = FileManager.default

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: "com.koyomi.app.downloads")
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        loadRecords()
        refreshStorage()
        Task { await restoreTasks() }
    }

    var downloadsFolder: URL {
        let base = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let folder = base.appendingPathComponent("KoyomiDownloads", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private var recordsURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let folder = base.appendingPathComponent("Koyomi", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("downloads.json")
    }

    func record(for track: PlayableTrack) -> DownloadRecord? { records.first { $0.id == track.id } }
    func localURL(for track: PlayableTrack) -> URL? {
        guard let record = record(for: track), record.state == .completed, let name = record.localFileName else { return nil }
        let url = downloadsFolder.appendingPathComponent(name)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func download(track: PlayableTrack) {
        guard let url = track.remoteURL else { return }
        if let existing = record(for: track), existing.state == .completed { return }
        var record = record(for: track) ?? DownloadRecord(track: track, state: .queued, progress: 0, downloadedBytes: 0, totalBytes: track.size ?? 0, localFileName: nil, resumeData: nil, errorMessage: nil)
        record.state = .downloading
        record.errorMessage = nil
        upsert(record)
        let task: URLSessionDownloadTask
        if let resumeData = record.resumeData {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            var request = URLRequest(url: url)
            request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
            task = session.downloadTask(with: request)
        }
        task.taskDescription = track.id
        tasks[track.id] = task
        task.resume()
    }

    func pause(trackID: String) {
        guard let task = tasks[trackID] else { return }
        task.cancel(byProducingResumeData: { [weak self] data in
            Task { @MainActor in
                guard let self, var record = self.records.first(where: { $0.id == trackID }) else { return }
                record.state = .paused
                record.resumeData = data
                record.updatedAt = Date()
                self.upsert(record)
                self.tasks[trackID] = nil
            }
        })
    }

    func resume(trackID: String) {
        guard let record = records.first(where: { $0.id == trackID }) else { return }
        download(track: record.track)
    }

    func cancel(trackID: String) {
        tasks[trackID]?.cancel()
        tasks[trackID] = nil
        if var record = records.first(where: { $0.id == trackID }) {
            record.state = .paused
            record.resumeData = nil
            record.progress = 0
            record.downloadedBytes = 0
            upsert(record)
        }
    }

    func delete(trackID: String) {
        tasks[trackID]?.cancel()
        tasks[trackID] = nil
        if let record = records.first(where: { $0.id == trackID }), let name = record.localFileName {
            try? fileManager.removeItem(at: downloadsFolder.appendingPathComponent(name))
        }
        records.removeAll { $0.id == trackID }
        refreshStorage()
    }

    func refreshStorage() {
        let urls = (try? fileManager.contentsOfDirectory(at: downloadsFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        storageUsed = urls.reduce(0) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    private func restoreTasks() async {
        let allTasks = await session.allTasks
        for task in allTasks {
            guard let id = task.taskDescription, let downloadTask = task as? URLSessionDownloadTask else { continue }
            tasks[id] = downloadTask
            if var record = records.first(where: { $0.id == id }), record.state != .completed {
                record.state = .downloading
                upsert(record)
            }
        }
    }

    private func loadRecords() {
        isLoading = true
        defer { isLoading = false }
        if let data = try? Data(contentsOf: recordsURL),
           let decoded = try? JSONDecoder().decode([DownloadRecord].self, from: data) {
            records = decoded.map { record in
                var copy = record
                if copy.state == .downloading { copy.state = .paused }
                return copy
            }
        }
    }

    private func saveRecords() {
        guard !isLoading, let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: recordsURL, options: [.atomic])
    }

    private func upsert(_ record: DownloadRecord) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.insert(record, at: 0)
        }
    }

    private func sanitizedFileName(for track: PlayableTrack) -> String {
        let raw = "\(track.identifier)__\(track.fileName)"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        Task { @MainActor in
            guard var record = records.first(where: { $0.id == id }) else { return }
            record.state = .downloading
            record.downloadedBytes = totalBytesWritten
            if totalBytesExpectedToWrite > 0 { record.totalBytes = totalBytesExpectedToWrite }
            record.progress = record.totalBytes > 0 ? min(1, Double(totalBytesWritten) / Double(record.totalBytes)) : 0
            record.updatedAt = Date()
            upsert(record)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        let temporaryCopy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.copyItem(at: location, to: temporaryCopy)
        Task { @MainActor in
            guard var record = records.first(where: { $0.id == id }) else {
                try? FileManager.default.removeItem(at: temporaryCopy)
                return
            }
            let fileName = sanitizedFileName(for: record.track)
            let destination = downloadsFolder.appendingPathComponent(fileName)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: temporaryCopy, to: destination)
                record.state = .completed
                record.progress = 1
                record.localFileName = fileName
                record.resumeData = nil
                record.errorMessage = nil
                record.downloadedBytes = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                if record.totalBytes == 0 { record.totalBytes = record.downloadedBytes }
            } catch {
                record.state = .failed
                record.errorMessage = error.localizedDescription
            }
            record.updatedAt = Date()
            upsert(record)
            tasks[id] = nil
            refreshStorage()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        Task { @MainActor in
            guard var record = records.first(where: { $0.id == id }) else { return }
            record.state = .failed
            record.errorMessage = error.localizedDescription
            if let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                record.resumeData = resumeData
                record.state = .paused
            }
            record.updatedAt = Date()
            upsert(record)
            tasks[id] = nil
        }
    }
}

struct CacheEntry: Codable, Hashable {
    var key: String
    var fileName: String
    var size: Int64
    var lastAccess: Date
    var isComplete: Bool
}

@MainActor
final class StreamCacheManager: NSObject, ObservableObject {
    @Published var usageBytes: Int64 = 0
    @Published var cachedKeys: Set<String> = []
    @Published var isExpensiveNetwork = false
    @Published var isConstrainedNetwork = false

    private var entries: [String: CacheEntry] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var generation = 0
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.koyomi.network-monitor")
    private let fileManager = FileManager.default
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.waitsForConnectivity = true
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    override init() {
        super.init()
        loadIndex()
        refreshUsage()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.isExpensiveNetwork = path.isExpensive
                self?.isConstrainedNetwork = path.isConstrained
            }
        }
        monitor.start(queue: monitorQueue)
    }

    var cacheFolder: URL {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let folder = base.appendingPathComponent("KoyomiStreamCache", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private var indexURL: URL { cacheFolder.appendingPathComponent("index.json") }

    func completeLocalURL(for track: PlayableTrack) -> URL? {
        guard let entry = entries[track.id], entry.isComplete else { return nil }
        let url = cacheFolder.appendingPathComponent(entry.fileName)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        touch(track.id)
        return url
    }

    func isCached(_ track: PlayableTrack) -> Bool { completeLocalURL(for: track) != nil }

    func prefetch(tracks: [PlayableTrack], settings: AppSettings, currentTrackID: String?) {
        generation += 1
        let currentGeneration = generation
        let wantedIDs = Set(tracks.map(\.id))
        for (id, task) in tasks where !wantedIDs.contains(id) {
            task.cancel()
            tasks[id] = nil
        }
        guard settings.backgroundPlayback else { return }
        if (isExpensiveNetwork || isConstrainedNetwork) && !settings.prefetchOnMobileData { return }
        let limitBytes = Int64(settings.cacheLimitMB) * 1024 * 1024
        for track in tracks where track.id != currentTrackID {
            guard currentGeneration == generation else { return }
            guard completeLocalURL(for: track) == nil, tasks[track.id] == nil, let url = track.remoteURL else { continue }
            let expected = track.size ?? 0
            // 音樂衍生版通常較小，可完整預載；大型影片只預載開頭，避免快取被單一檔案佔滿。
            let fullLimit: Int64 = track.isVideo ? 180 * 1024 * 1024 : 96 * 1024 * 1024
            let shouldPartial = expected > fullLimit || expected > limitBytes / 2
            var request = URLRequest(url: url)
            request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
            if shouldPartial {
                let partialBytes: Int64 = track.isVideo ? 12 * 1024 * 1024 : 8 * 1024 * 1024
                request.setValue("bytes=0-\(partialBytes - 1)", forHTTPHeaderField: "Range")
            }
            let task = session.downloadTask(with: request)
            task.taskDescription = track.id + (shouldPartial ? "|partial" : "|full")
            task.priority = URLSessionTask.lowPriority
            tasks[track.id] = task
            task.resume()
        }
        enforceLimit(settings: settings, protecting: Set(tracks.map(\.id)).union(currentTrackID.map { [$0] } ?? []))
    }

    func cancelPrefetch() {
        generation += 1
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
    }

    func clearCache() {
        cancelPrefetch()
        StreamProxy.shared.clearSegments()
        for entry in entries.values {
            try? fileManager.removeItem(at: cacheFolder.appendingPathComponent(entry.fileName))
        }
        entries.removeAll()
        cachedKeys.removeAll()
        saveIndex()
        refreshUsage()
    }

    func enforceLimit(settings: AppSettings, protecting: Set<String> = []) {
        let limit = Int64(settings.cacheLimitMB) * 1024 * 1024
        var total = entries.values.reduce(0) { $0 + $1.size }
        let sorted = entries.values.sorted { $0.lastAccess < $1.lastAccess }
        for entry in sorted where total > limit {
            if protecting.contains(entry.key) { continue }
            try? fileManager.removeItem(at: cacheFolder.appendingPathComponent(entry.fileName))
            total -= entry.size
            entries[entry.key] = nil
            cachedKeys.remove(entry.key)
        }
        saveIndex()
        refreshUsage()
        StreamProxy.shared.enforceSegmentLimit(limitMB: settings.cacheLimitMB)
    }

    private func touch(_ key: String) {
        guard var entry = entries[key] else { return }
        entry.lastAccess = Date()
        entries[key] = entry
        saveIndex()
    }

    private func loadIndex() {
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([String: CacheEntry].self, from: data) {
            entries = decoded.filter { fileManager.fileExists(atPath: cacheFolder.appendingPathComponent($0.value.fileName).path) }
            cachedKeys = Set(entries.values.filter(\.isComplete).map(\.key))
        }
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: indexURL, options: [.atomic])
        }
    }

    private func refreshUsage() {
        usageBytes = entries.values.reduce(0) { $0 + $1.size } + StreamProxy.shared.segmentUsageBytes
    }

    private func sanitizedFileName(for key: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return String(key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }
}

extension StreamCacheManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let description = downloadTask.taskDescription else { return }
        let parts = description.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let key = parts[0]
        let isComplete = parts[1] == "full"
        let temporaryCopy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.copyItem(at: location, to: temporaryCopy)
        Task { @MainActor in
            let fileName = sanitizedFileName(for: key) + (isComplete ? "" : ".partial")
            let destination = cacheFolder.appendingPathComponent(fileName)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.moveItem(at: temporaryCopy, to: destination)
                let size = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                entries[key] = CacheEntry(key: key, fileName: fileName, size: size, lastAccess: Date(), isComplete: isComplete)
                if isComplete { cachedKeys.insert(key) }
                saveIndex()
                refreshUsage()
            } catch {
                try? FileManager.default.removeItem(at: temporaryCopy)
            }
            tasks[key] = nil
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let description = task.taskDescription else { return }
        let key = String(description.split(separator: "|", maxSplits: 1).first ?? "")
        Task { @MainActor in tasks[key] = nil }
    }
}
