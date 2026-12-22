import SwiftUI

@main
struct KoyomiApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var downloads = DownloadManager()
    @StateObject private var cache = StreamCacheManager()
    @StateObject private var player = PlayerController()
    @StateObject private var upload = UploadManager()

    init() {
        CrashReporter.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(downloads)
                .environmentObject(cache)
                .environmentObject(player)
                .environmentObject(player.progress)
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selection: RootSection? = .explore

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let fullWidth = geometry.size.width + insets.leading + insets.trailing
            let fullHeight = geometry.size.height + insets.top + insets.bottom
            let landscapeSurface = isLandscapeSurface(geometry)
            ZStack(alignment: .topLeading) {
                mainContent
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    // 只留固定高度佔位令內容捲到底不被遮；mini 卡本身在
                    // Root 層錨定（與播放畫面同一座標系），縮下／旋轉／
                    // 截圖後位置都正確，不會沉到螢幕底外。
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if player.currentTrack != nil && !player.isExpanded {
                            // 佔位要計埋 tab bar：內容區底 = tab bar 頂，
                            // mini 卡高 64＋上下間距，佔位不足會遮住最底一行
                            // （build 8 遮「清除全部歷史」根源）。
                            Color.clear.frame(height: horizontalSizeClass == .regular ? 84 : 128)
                        }
                    }

                if player.isExpanded {
                    // 全黑底填滿包括安全區，橫向全屏絕不露出白邊／白塊。
                    if player.currentTrack?.isVideo == true {
                        Color.black
                            .frame(width: fullWidth, height: fullHeight)
                            .offset(x: -insets.leading, y: -insets.top)
                            .zIndex(1)
                    }
                    ExpandedPlayerView(safeInsets: insets)
                        .frame(width: landscapeSurface ? fullWidth : geometry.size.width,
                               height: landscapeSurface ? fullHeight : geometry.size.height)
                        .offset(x: landscapeSurface ? -insets.leading : 0,
                                y: landscapeSurface ? -insets.top : 0)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        // 控制層必須喺播放畫面之上，否則畫面手勢層食晒點按，
                        // 掣全部撳唔到（build 7 橫向無法返回根源）。
                        // 控制層空白處無形狀／手勢，點按會穿透去畫面手勢。
                        .zIndex(4)
                }

                if player.currentTrack != nil && !player.isExpanded {
                    MiniPlayerView()
                        .frame(width: max(geometry.size.width - 24, 0), height: 64)
                        .offset(x: 12, y: miniPlayerY(geometry))
                        .zIndex(2)
                }

                if player.currentTrack != nil {
                    PlayerSurfaceView()
                        .frame(width: surfaceWidth(geometry), height: surfaceHeight(geometry))
                        .offset(x: surfaceX(geometry), y: surfaceY(geometry))
                        .zIndex(3)
                        .allowsHitTesting(player.isExpanded)
                }
            }
            .statusBarHidden(player.isExpanded && (player.currentTrack?.isVideo ?? false))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                player.startPictureInPictureOnBackground()
            } else if phase == .active {
                player.restoreFromPictureInPicture()
            }
        }
    }

    /// Mini 卡錨定 tab bar 上方：卡高 64，底部留 8。
    private func miniPlayerY(_ geometry: GeometryProxy) -> CGFloat {
        let tabBarHeight: CGFloat = horizontalSizeClass == .regular ? 0 : 49
        let bottomPadding: CGFloat = horizontalSizeClass == .regular ? 16 : 8
        return geometry.size.height - tabBarHeight - bottomPadding - 64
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

    /// 橫向全屏（包括截圖等 overlay 暫時壓回直向、但鎖定仍在時）：
    /// 畫面以全螢幕尺寸貼邊，連安全區一併填滿。
    private func isLandscapeSurface(_ geometry: GeometryProxy) -> Bool {
        // 鎖定橫向但介面被 overlay 暫壓直向時（裝置仍橫置）先用橫向尺寸；
        // 裝置已直向就嚴格用直向尺寸，唔好用橫向闊度排直向爆出畫面。
        isLandscapeVideo && (geometry.size.width > geometry.size.height
                             || (player.isLandscapeFullscreen
                                 && UIDevice.current.orientation.isLandscape))
    }

    private func fullSize(_ geometry: GeometryProxy) -> CGSize {
        let insets = geometry.safeAreaInsets
        let width = geometry.size.width + insets.leading + insets.trailing
        let height = geometry.size.height + insets.top + insets.bottom
        // 鎖定橫向但介面暫時直向時，仍以橫向全螢幕尺寸置中顯示。
        if isLandscapeSurface(geometry) {
            return CGSize(width: max(width, height), height: min(width, height))
        }
        return CGSize(width: width, height: height)
    }

    private func surfaceWidth(_ geometry: GeometryProxy) -> CGFloat {
        if player.isExpanded {
            if isLandscapeSurface(geometry) { return fullSize(geometry).width }
            // 直向影片全闊置頂（iPad 上限 900 置中）。
            return min(geometry.size.width, 900)
        }
        return 84
    }

    private func surfaceHeight(_ geometry: GeometryProxy) -> CGFloat {
        if player.isExpanded {
            if isLandscapeSurface(geometry) { return fullSize(geometry).height }
            return surfaceWidth(geometry) * 9 / 16
        }
        return 48
    }

    private func surfaceX(_ geometry: GeometryProxy) -> CGFloat {
        if player.isExpanded {
            if isLandscapeSurface(geometry) {
                return (geometry.size.width - surfaceWidth(geometry)) / 2
            }
            return (geometry.size.width - surfaceWidth(geometry)) / 2
        }
        return 24
    }

    private func surfaceY(_ geometry: GeometryProxy) -> CGFloat {
        if player.isExpanded {
            if isLandscapeSurface(geometry) {
                return (geometry.size.height - surfaceHeight(geometry)) / 2
            }
            // 直向影片置中全闊，頂底控制貼安全區。
            return (geometry.size.height - surfaceHeight(geometry)) / 2
        }
        // 與 mini 卡同一錨點：卡內左側縮圖位置（卡 padding 12、垂直置中）。
        return miniPlayerY(geometry) + (64 - surfaceHeight(geometry)) / 2
    }
}
