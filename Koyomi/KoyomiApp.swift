import SwiftUI

@main
struct KoyomiApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var downloads = DownloadManager()
    @StateObject private var cache = StreamCacheManager()
    @StateObject private var player = PlayerController()
    @StateObject private var upload = UploadManager()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(downloads)
                .environmentObject(cache)
                .environmentObject(player)
                .environmentObject(upload)
                .task {
                    player.configure(library: library, downloads: downloads, cache: cache)
                    cache.enforceLimit(settings: library.settings)
                }
        }
    }
}

enum RootSection: String, CaseIterable, Identifiable {
    case explore = "探索"
    case library = "資料庫"
    case downloads = "下載"
    case upload = "上載"
    case settings = "設定"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .explore: return "safari"
        case .library: return "books.vertical"
        case .downloads: return "arrow.down.circle"
        case .upload: return "arrow.up.circle"
        case .settings: return "gearshape"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var player: PlayerController
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selection: RootSection? = .explore

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                mainContent
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    // Apple Music 式佔位：mini player 用 safeAreaInset 佔位，
                    // 所有分頁內容底部自動留空，捲到底最後一項完整可見可撳，
                    // 不再浮層遮擋；鍵盤彈出時亦隨安全區上移。
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if player.currentTrack != nil && !player.isExpanded {
                            MiniPlayerView()
                                .padding(.horizontal, 12)
                                .padding(.top, 4)
                                .padding(.bottom, horizontalSizeClass == .regular ? 16 : 8)
                        }
                    }

                if player.isExpanded {
                    ExpandedPlayerView()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(geometry.size.width > geometry.size.height ? 4 : 2)
                }

                if player.currentTrack != nil {
                    PlayerSurfaceView()
                        .frame(width: surfaceWidth(geometry), height: surfaceHeight(geometry))
                        .offset(x: surfaceX(geometry), y: surfaceY(geometry))
                        .zIndex(3)
                        .allowsHitTesting(player.isExpanded)
                        .animation(.easeInOut(duration: 0.25), value: player.isExpanded)
                }

            }
            // 橫向影片全屏貼邊，不被安全區縮成置中細窗。
            .ignoresSafeArea(edges: geometry.size.width > geometry.size.height && isLandscapeVideo ? .all : [])
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if horizontalSizeClass == .regular {
            NavigationSplitView {
                List(selection: $selection) {
                    ForEach(RootSection.allCases) { section in
                        Label(section.rawValue, systemImage: section.symbol)
                            .tag(section)
                    }
                }
                .navigationTitle("Koyomi")
            } detail: {
                sectionView(selection ?? .explore)
            }
        } else {
            TabView(selection: $selection) {
                ForEach(RootSection.allCases) { section in
                    sectionView(section)
                        .tabItem { Label(section.rawValue, systemImage: section.symbol) }
                        .tag(section)
                }
            }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: RootSection) -> some View {
        switch section {
        case .explore: ExploreView()
        case .library: LibraryView()
        case .downloads: DownloadsView()
        case .upload:
            NavigationStack { UploadView() }
        case .settings: SettingsView()
        }
    }

    private var isLandscapeVideo: Bool {
        player.isExpanded && (player.currentTrack?.isVideo ?? false)
    }

    private func surfaceWidth(_ geometry: GeometryProxy) -> CGFloat {
        if player.isExpanded {
            if geometry.size.width > geometry.size.height && isLandscapeVideo {
                return geometry.size.width
            }
            return min(geometry.size.width - 32, 900)
        }
        return 84
    }

    private func surfaceHeight(_ geometry: GeometryProxy) -> CGFloat {
        if player.isExpanded {
            if geometry.size.width > geometry.size.height && isLandscapeVideo {
                return geometry.size.height
            }
            return min(surfaceWidth(geometry) * 9 / 16, geometry.size.height * 0.42)
        }
        return 48
    }

    private func surfaceX(_ geometry: GeometryProxy) -> CGFloat {
        if player.isExpanded {
            if geometry.size.width > geometry.size.height && isLandscapeVideo { return 0 }
            return (geometry.size.width - surfaceWidth(geometry)) / 2
        }
        return 24
    }

    private func surfaceY(_ geometry: GeometryProxy) -> CGFloat {
        if player.isExpanded {
            if geometry.size.width > geometry.size.height && isLandscapeVideo { return 0 }
            return geometry.safeAreaInsets.top + 64
        }
        let bottomPadding: CGFloat = horizontalSizeClass == .regular ? 24 : 65
        return geometry.size.height - bottomPadding - surfaceHeight(geometry)
    }
}
