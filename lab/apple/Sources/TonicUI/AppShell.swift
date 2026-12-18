import SwiftUI
import TonicCore
import TonicDesign
#if os(iOS)
import UIKit
#endif

/// 三端共用的外壳。
///
/// 布局决策只认 `horizontalSizeClass`：
/// - macOS / iPad 全屏 → `NavigationSplitView`（侧栏常驻）
/// - iPhone、iPad 分屏 → 系统 `TabView`（原生玻璃标签栏，iOS 26 上还会随滚动收起）+ 上方一条迷你播放器
///
/// 这样 iPad 转屏、分屏拖拽时是自动切换的，不用判断 `UIDevice.idiom`。
public struct AppShell: View {
    @Environment(AppSession.self) private var session
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selection: AppSection = .discover
    /// 各标签页独立导航栈：切离某个标签页（或再次点按当前标签页）时自动退回根页面，
    /// 避免在歌单详情里切走再切回来时一直停留在旧子页面。
    @State private var discoverPath = NavigationPath()
    @State private var libraryPath = NavigationPath()
    @State private var profilePath = NavigationPath()
    @State private var searchPath = NavigationPath()
    @State private var splitPath = NavigationPath()
    /// 全屏播放页提升到根外壳统一托管：切歌、自动连播或 iOS 26 底部 accessory 重绘时绝不会误关播放页。
    @State private var showNowPlaying = false

    public init() {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            // iOS 26 液态玻璃搜索栏右侧已有独立的圆形「×」按钮；
            // 在视图创建前隐藏 UISearchBar 输入框内部自带的小清除叉号，避免输入文字时出现两个叉号。
            UISearchTextField.appearance().clearButtonMode = .never
            UITextField.appearance(whenContainedInInstancesOf: [UISearchBar.self]).clearButtonMode = .never
            UISearchBar.appearance().setImage(UIImage(), for: .clear, state: .normal)
            UISearchBar.appearance().setImage(UIImage(), for: .clear, state: .highlighted)
        }
        #endif
    }

    public var body: some View {
        content
            .environment(\.openNowPlaying) { showNowPlaying = true }
            .overlay(alignment: .top) { errorBanner }
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView()
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        splitLayout
        #else
        if horizontalSizeClass == .regular {
            splitLayout
        } else {
            tabLayout
        }
        #endif
    }

    /// 全局错误提示。
    ///
    /// 列表的写操作是乐观更新 + 回滚的，失败时必须让用户知道「刚才那下没成」，
    /// 否则红心闪一下就还原，看起来像 App 抽风。
    @ViewBuilder
    private var errorBanner: some View {
        if let message = session.lastError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("知道了") { session.dismissError() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .tonicGlass(in: Capsule())
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: - 分栏（macOS / iPad）

    private var splitLayout: some View {
        NavigationSplitView {
            List(AppSection.sidebarCases, selection: selectionBinding) { section in
                Label(section.title, systemImage: section.symbol)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 176, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom, spacing: 0) { sidebarFooter }
        } detail: {
            // 播放条不挂在这里：iOS 26 上把 `safeAreaInset` 加到 NavigationStack
            // 外层时，栈内页面的 scroll content inset 不会更新，歌单最后一首会被
            // 播放条盖住（Apple 的已知问题）。改由每个页面自己用 `playerBarInset()`
            // 挂在内容上，push 出来的页面也能正确留白。
            NavigationStack(path: $splitPath) {
                destination
            }
        }
    }

    private var selectionBinding: Binding<AppSection?> {
        Binding(
            get: { selection },
            set: { value in
                guard let value else { return }
                if !splitPath.isEmpty { splitPath = NavigationPath() }
                selection = value
            }
        )
    }

    private var tabSelectionBinding: Binding<AppSection> {
        Binding(
            get: { selection },
            set: { newValue in
                let previous = selection
                resetNavigationPath(for: previous)
                if newValue == previous {
                    resetNavigationPath(for: newValue)
                }
                selection = newValue
            }
        )
    }

    private func resetNavigationPath(for section: AppSection) {
        switch section {
        case .discover:
            if !discoverPath.isEmpty { discoverPath = NavigationPath() }
        case .library:
            if !libraryPath.isEmpty { libraryPath = NavigationPath() }
        case .profile:
            if !profilePath.isEmpty { profilePath = NavigationPath() }
        case .search:
            if !searchPath.isEmpty { searchPath = NavigationPath() }
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(ServerAddress.display(session.api.baseURL))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - 标签页（iPhone）

    #if !os(macOS)

    /// 系统标签栏跟着页面滚动收起 / 展开（Apple Music 那个两态）。
    ///
    /// 编译基线是 iOS 18：老 Xcode 里根本没有这个 API，老系统上也不该生效，
    /// 所以两头都得兜住，不能直接写 `.tabBarMinimizeBehavior(...)`。
    private struct MinimizeTabBarOnScroll: ViewModifier {
        let showMiniPlayer: Bool

        func body(content: Content) -> some View {
            #if compiler(>=6.2)
            if #available(iOS 26.1, *) {
                content
                    .tabBarMinimizeBehavior(.onScrollDown)
                    .tabViewBottomAccessory(isEnabled: showMiniPlayer) {
                        TabMiniPlayerAccessory()
                    }
            } else if #available(iOS 26.0, *) {
                content.tabBarMinimizeBehavior(.onScrollDown)
            } else {
                content
            }
            #else
            content
            #endif
        }
    }

    /// 标签栏用系统 `TabView`，不自己画：iOS 26 上它本身就是液态玻璃，选中态、
    /// 收起 / 展开的过渡、可访问性、iPad 上的侧栏适配都是系统给的。
    ///
    /// 这一整段必须在 `#if !os(macOS)` 里：`Tab` / `.tabBarMinimizeBehavior` 这些
    /// 在 macOS 上是 unavailable，虽然 `content` 里不会走到这里，但定义本身也要编译。
    ///
    /// 迷你播放器不在这里挂：它和播放条一样，由每个页面自己 `playerBarInset()`
    /// 挂在内容上。挂在 NavigationStack 外层时，push 进歌单详情等页面后，
    /// iOS 26 不会把这层安全区传给栈里的滚动视图，底部的歌就被盖住了。
    @ViewBuilder
    private var tabLayout: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            @Bindable var search = session.search
            // iOS 26+ 派别：使用系统原生 role: .search 将搜索独立为右下角液态玻璃圆钮，
            // 点按时自动折叠左侧标签栏并展开为底部液态玻璃搜索框（与 Apple Music 一致）。
            TabView(selection: tabSelectionBinding) {
                Tab(value: AppSection.discover) {
                    NavigationStack(path: $discoverPath) {
                        DiscoverView(showsSearchToolbar: false)
                    }
                } label: {
                    Label(AppSection.discover.title, systemImage: AppSection.discover.symbol)
                }

                Tab(value: AppSection.library) {
                    NavigationStack(path: $libraryPath) {
                        LibraryView(
                            onRequestLogin: { selection = .profile },
                            onOpenKind: { libraryPath.append($0) }
                        )
                    }
                } label: {
                    Label(AppSection.library.title, systemImage: AppSection.library.symbol)
                }

                Tab(value: AppSection.profile) {
                    NavigationStack(path: $profilePath) {
                        ProfileView()
                    }
                } label: {
                    Label(AppSection.profile.title, systemImage: AppSection.profile.symbol)
                }

                Tab(value: AppSection.search, role: .search) {
                    NavigationStack(path: $searchPath) {
                        SearchView(useNativeSearchBar: true)
                    }
                    .searchable(text: $search.query, prompt: "搜索歌曲、歌手、专辑")
                    .onSubmit(of: .search) { session.runSearch() }
                }
            }
            .tint(TonicColor.accent)
            .modifier(MinimizeTabBarOnScroll(showMiniPlayer: session.player.current != nil))
        } else {
            legacyTabLayout
        }
        #else
        legacyTabLayout
        #endif
    }

    private var legacyTabLayout: some View {
        TabView(selection: tabSelectionBinding) {
            Tab(value: AppSection.discover) {
                NavigationStack(path: $discoverPath) {
                    DiscoverView(showsSearchToolbar: true)
                }
            } label: {
                Label(AppSection.discover.title, systemImage: AppSection.discover.symbol)
            }

            Tab(value: AppSection.library) {
                NavigationStack(path: $libraryPath) {
                    LibraryView(
                        onRequestLogin: { selection = .profile },
                        onOpenKind: { libraryPath.append($0) }
                    )
                }
            } label: {
                Label(AppSection.library.title, systemImage: AppSection.library.symbol)
            }

            Tab(value: AppSection.profile) {
                NavigationStack(path: $profilePath) {
                    ProfileView()
                }
            } label: {
                Label(AppSection.profile.title, systemImage: AppSection.profile.symbol)
            }
        }
        .tint(TonicColor.accent)
        .modifier(MinimizeTabBarOnScroll(showMiniPlayer: session.player.current != nil))
    }
    #endif

    // MARK: - 共用

    @ViewBuilder
    private var destination: some View {
        switch selection {
        case .discover:
            DiscoverView()
        case .library:
            LibraryView(
                onRequestLogin: { selection = .profile },
                onOpenKind: { splitPath.append($0) }
            )
        case .profile:
            ProfileView()
        case .search:
            SearchView()
        }
    }

    private var statusColor: Color {
        switch session.serverStatus {
        case .online: return .green
        case .checking: return .orange
        case .unknown: return .gray
        case .offline: return .red
        }
    }

    private var statusText: String {
        switch session.serverStatus {
        case .online: return "已连接"
        case .checking: return "连接中…"
        case .unknown: return "未连接"
        case .offline: return "离线"
        }
    }
}

private struct OpenNowPlayingKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var openNowPlaying: (() -> Void)? {
        get { self[OpenNowPlayingKey.self] }
        set { self[OpenNowPlayingKey.self] = newValue }
    }
}
