import Foundation

@MainActor
final class LibraryStore: ObservableObject {
    @Published var playlists: [Playlist] = [] { didSet { save() } }
    @Published var favorites: [FavoriteRecord] = [] { didSet { save() } }
    @Published var history: [HistoryRecord] = [] { didSet { save() } }
    @Published var settings: AppSettings = AppSettings() { didSet { saveSettings() } }

    private struct PersistedLibrary: Codable {
        var playlists: [Playlist] = []
        var favorites: [FavoriteRecord] = []
        var history: [HistoryRecord] = []
    }

    private var isLoading = false
    private let fileManager = FileManager.default

    init() {
        load()
    }

    private var libraryURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let folder = base.appendingPathComponent("Koyomi", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("library.json")
    }

    private func load() {
        isLoading = true
        defer { isLoading = false }
        if let data = try? Data(contentsOf: libraryURL),
           let decoded = try? JSONDecoder().decode(PersistedLibrary.self, from: data) {
            playlists = decoded.playlists
            favorites = decoded.favorites
            history = decoded.history
        }
        if let data = UserDefaults.standard.data(forKey: "koyomi.settings"),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = decoded
        }
    }

    private func save() {
        guard !isLoading else { return }
        let value = PersistedLibrary(playlists: playlists, favorites: favorites, history: history)
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: libraryURL, options: [.atomic])
    }

    private func saveSettings() {
        guard !isLoading, let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: "koyomi.settings")
    }

    func createPlaylist(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        playlists.append(Playlist(name: trimmed))
        playlists.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func renamePlaylist(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = trimmed
        playlists[index].updatedAt = Date()
    }

    func deletePlaylist(id: UUID) {
        playlists.removeAll { $0.id == id }
    }

    func add(track: PlayableTrack, to playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !playlists[index].tracks.contains(where: { $0.id == track.id }) {
            playlists[index].tracks.append(track)
        }
        playlists[index].updatedAt = Date()
    }

    func remove(trackID: String, from playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].tracks.removeAll { $0.id == trackID }
        playlists[index].updatedAt = Date()
    }

    func moveTracks(in playlistID: UUID, fromOffsets: IndexSet, toOffset: Int) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].tracks.move(fromOffsets: fromOffsets, toOffset: toOffset)
        playlists[index].updatedAt = Date()
    }

    func isFavorite(itemID: String) -> Bool { favorites.contains { $0.id == "item:\(itemID)" } }
    func isFavorite(trackID: String) -> Bool { favorites.contains { $0.id == "track:\(trackID)" } }

    func toggleFavorite(item: ArchiveItemSummary) {
        let id = "item:\(item.identifier)"
        if favorites.contains(where: { $0.id == id }) {
            favorites.removeAll { $0.id == id }
        } else {
            favorites.insert(FavoriteRecord(id: id, item: item, track: nil), at: 0)
        }
    }

    func toggleFavorite(track: PlayableTrack) {
        let id = "track:\(track.id)"
        if favorites.contains(where: { $0.id == id }) {
            favorites.removeAll { $0.id == id }
        } else {
            favorites.insert(FavoriteRecord(id: id, item: nil, track: track), at: 0)
        }
    }

    func removeFavorite(id: String) {
        favorites.removeAll { $0.id == id }
    }

    func recordProgress(track: PlayableTrack, position: TimeInterval, duration: TimeInterval, completed: Bool = false) {
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        let safePosition = min(max(0, position), duration)
        let isCompleted = completed || (duration >= 180 && safePosition / duration >= 0.97)
        let record = HistoryRecord(track: track, position: isCompleted ? 0 : safePosition, duration: duration, completed: isCompleted, updatedAt: Date())
        history.removeAll { $0.id == track.id }
        history.insert(record, at: 0)
        if history.count > 300 { history = Array(history.prefix(300)) }
    }

    func resumePosition(for track: PlayableTrack) -> TimeInterval {
        guard settings.resumePlayback,
              let record = history.first(where: { $0.id == track.id }),
              !record.completed,
              record.position > 10,
              record.duration > 0,
              record.position < record.duration - 10 else { return 0 }
        return record.position
    }

    func clearHistory() { history = [] }
    func removeHistory(id: String) { history.removeAll { $0.id == id } }
}
