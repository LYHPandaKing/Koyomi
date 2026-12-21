import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var upload: UploadManager
    @State private var newPlaylistName = ""
    @State private var showNewPlaylist = false
    @State private var playlistToDelete: Playlist?
    @State private var showClearHistory = false

    var body: some View {
        NavigationStack {
            List {
                Section("我的上載") {
                    if upload.hasLoginSession {
                        NavigationLink {
                            MyUploadsManageView()
                        } label: {
                            HStack {
                                Image(systemName: "tray.full").frame(width: 28)
                                VStack(alignment: .leading) {
                                    Text("帳戶：\(upload.accountName ?? "已登入")")
                                    Text("查看及管理自己上載的項目").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        NavigationLink {
                            LoginView()
                        } label: {
                            Label("登入 Internet Archive 查看我的上載", systemImage: "person.crop.circle.badge.plus")
                        }
                    }
                }

                Section("播放清單") {
                    if library.playlists.isEmpty {
                        Text("尚未建立播放清單。").foregroundStyle(.secondary)
                    }
                    ForEach(library.playlists) { playlist in
                        NavigationLink(value: playlist.id) {
                            HStack {
                                Image(systemName: "music.note.list").frame(width: 28)
                                VStack(alignment: .leading) {
                                    Text(playlist.name)
                                    Text("\(playlist.tracks.count) 首／集").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) { playlistToDelete = playlist } label: {
                                Label("刪除", systemImage: "trash")
                            }
                        }
                    }
                    Button {
                        showNewPlaylist = true
                    } label: {
                        Label("建立播放清單", systemImage: "plus.circle")
                    }
                }

                Section("收藏") {
                    if library.favorites.isEmpty {
                        Text("尚未收藏項目或檔案。").foregroundStyle(.secondary)
                    }
                    ForEach(library.favorites) { favorite in
                        if let item = favorite.item {
                            NavigationLink(value: item) {
                                HStack(spacing: 12) {
                                    CoverImage(url: item.coverURL, size: 48)
                                    VStack(alignment: .leading) {
                                        Text(item.title).lineLimit(1)
                                        Text(item.creator ?? item.identifier).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        } else if let track = favorite.track {
                            TrackRow(track: track) { player.play(track: track) }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { library.removeFavorite(id: library.favorites[index].id) }
                    }
                }

                Section {
                    if library.history.isEmpty {
                        Text("尚未有播放紀錄。").foregroundStyle(.secondary)
                    }
                    ForEach(library.history) { record in
                        TrackRow(track: record.track, subtitle: historySubtitle(record)) {
                            player.play(track: record.track)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { library.removeHistory(id: library.history[index].id) }
                    }
                    if !library.history.isEmpty {
                        Button(role: .destructive) { showClearHistory = true } label: {
                            Label("清除全部歷史", systemImage: "trash")
                        }
                    }
                } header: {
                    Text("最近播放及續播")
                }
            }
            .navigationTitle("資料庫")
            .navigationDestination(for: UUID.self) { id in
                if let playlist = library.playlists.first(where: { $0.id == id }) {
                    PlaylistDetailView(playlistID: playlist.id)
                }
            }
            .navigationDestination(for: ArchiveItemSummary.self) { item in
                ItemDetailView(summary: item)
            }
            .alert("建立播放清單", isPresented: $showNewPlaylist) {
                TextField("名稱", text: $newPlaylistName)
                Button("取消", role: .cancel) { newPlaylistName = "" }
                Button("建立") {
                    library.createPlaylist(name: newPlaylistName)
                    newPlaylistName = ""
                }
            }
            .confirmationDialog("刪除播放清單？", isPresented: Binding(get: { playlistToDelete != nil }, set: { if !$0 { playlistToDelete = nil } }), titleVisibility: .visible) {
                Button("刪除「\(playlistToDelete?.name ?? "")」", role: .destructive) {
                    if let playlistToDelete { library.deletePlaylist(id: playlistToDelete.id) }
                    playlistToDelete = nil
                }
                Button("取消", role: .cancel) { playlistToDelete = nil }
            } message: {
                Text("只會刪除清單，不會刪除 Internet Archive 檔案或已下載檔案。")
            }
            .confirmationDialog("清除全部播放歷史？", isPresented: $showClearHistory, titleVisibility: .visible) {
                Button("清除歷史", role: .destructive) { library.clearHistory() }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func historySubtitle(_ record: HistoryRecord) -> String {
        if record.completed { return "已完成 · \(record.track.itemTitle)" }
        return "續播 \(Formatters.duration(record.position)) / \(Formatters.duration(record.duration)) · \(record.track.itemTitle)"
    }
}

struct PlaylistDetailView: View {
    var playlistID: UUID
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @Environment(\.editMode) private var editMode
    @State private var renameText = ""
    @State private var showRename = false

    private var playlist: Playlist? { library.playlists.first { $0.id == playlistID } }

    var body: some View {
        List {
            if let playlist {
                Section {
                    HStack {
                        Button {
                            player.play(tracks: playlist.tracks)
                        } label: { Label("全部播放", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .disabled(playlist.tracks.isEmpty)
                        Button {
                            player.shuffleEnabled = true
                            player.play(tracks: playlist.tracks.shuffled())
                        } label: { Label("隨機播放", systemImage: "shuffle") }
                        .buttonStyle(.bordered)
                        .disabled(playlist.tracks.isEmpty)
                    }
                }
                Section("內容") {
                    if playlist.tracks.isEmpty {
                        Text("清單是空的。").foregroundStyle(.secondary)
                    }
                    ForEach(playlist.tracks) { track in
                        TrackRow(track: track) {
                            if let index = playlist.tracks.firstIndex(where: { $0.id == track.id }) {
                                player.play(tracks: playlist.tracks, startIndex: index)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { library.remove(trackID: playlist.tracks[index].id, from: playlistID) }
                    }
                    .onMove { offsets, destination in
                        library.moveTracks(in: playlistID, fromOffsets: offsets, toOffset: destination)
                    }
                }
            } else {
                ContentUnavailableView("清單不存在", systemImage: "music.note.list")
            }
        }
        .navigationTitle(playlist?.name ?? "播放清單")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("改名") {
                    renameText = playlist?.name ?? ""
                    showRename = true
                }
                EditButton()
            }
        }
        .alert("重新命名", isPresented: $showRename) {
            TextField("名稱", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("儲存") { library.renamePlaylist(id: playlistID, name: renameText) }
        }
    }
}

struct TrackRow: View {
    var track: PlayableTrack
    var subtitle: String?
    var action: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var downloads: DownloadManager
    @State private var showPlaylistPicker = false

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(url: track.coverURL, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).lineLimit(1)
                Text(subtitle ?? [track.creator, track.itemTitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text([track.format, Formatters.bytes(track.size), track.duration.map(Formatters.duration)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if downloads.localURL(for: track) != nil {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
                    .accessibilityLabel("已下載")
            }
            Button(action: action) {
                Image(systemName: "play.circle.fill").font(.title2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放 \(track.title)")
            Menu {
                Button("加入隊列", systemImage: "text.append") { player.enqueue([track]) }
                Button("加入播放清單", systemImage: "music.note.list") { showPlaylistPicker = true }
                Button(library.isFavorite(trackID: track.id) ? "取消收藏" : "收藏", systemImage: "heart") {
                    library.toggleFavorite(track: track)
                }
                if downloads.record(for: track)?.state != .completed {
                    Button("下載離線", systemImage: "arrow.down.circle") { downloads.download(track: track) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("更多操作")
        }
        .sheet(isPresented: $showPlaylistPicker) {
            PlaylistPickerView(track: track)
        }
    }
}

struct DownloadsView: View {
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var player: PlayerController
    @State private var recordToDelete: DownloadRecord?

    var body: some View {
        NavigationStack {
            List {
                Section("儲存空間") {
                    LabeledContent("已下載檔案", value: Formatters.bytes(downloads.storageUsed))
                    Text("下載檔案與串流快取分開保存，不會被快取清理刪除。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("下載") {
                    if downloads.records.isEmpty {
                        ContentUnavailableView("尚未下載", systemImage: "arrow.down.circle", description: Text("在項目詳情選擇「下載離線」。"))
                    }
                    ForEach(downloads.records) { record in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                CoverImage(url: record.track.coverURL, size: 48)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(record.track.title).lineLimit(1)
                                    Text("\(record.state.rawValue) · \(Formatters.bytes(record.downloadedBytes)) / \(Formatters.bytes(record.totalBytes))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let error = record.errorMessage {
                                        Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                                    }
                                }
                                Spacer()
                                if record.state == .completed {
                                    Button { player.play(track: record.track) } label: {
                                        Image(systemName: "play.circle.fill").font(.title2)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("離線播放")
                                }
                            }
                            if record.state == .downloading || record.state == .paused {
                                ProgressView(value: record.progress)
                            }
                            HStack {
                                switch record.state {
                                case .downloading:
                                    Button("暫停") { downloads.pause(trackID: record.id) }
                                    Button("取消", role: .destructive) { downloads.cancel(trackID: record.id) }
                                case .paused, .failed, .queued:
                                    Button(record.state == .failed ? "重試" : "繼續") { downloads.resume(trackID: record.id) }
                                case .completed:
                                    if let url = downloads.localURL(for: record.track) {
                                        ShareLink(item: url) {
                                            Label("匯出／分享", systemImage: "square.and.arrow.up")
                                        }
                                    }
                                }
                                Spacer()
                                Button("刪除", role: .destructive) { recordToDelete = record }
                            }
                            .font(.subheadline)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("下載")
            .confirmationDialog("刪除已下載檔案？", isPresented: Binding(get: { recordToDelete != nil }, set: { if !$0 { recordToDelete = nil } }), titleVisibility: .visible) {
                Button("刪除", role: .destructive) {
                    if let recordToDelete { downloads.delete(trackID: recordToDelete.id) }
                    recordToDelete = nil
                }
                Button("取消", role: .cancel) { recordToDelete = nil }
            } message: {
                Text("只刪除此裝置上的副本，不影響 Internet Archive 原始檔案。")
            }
        }
    }
}
