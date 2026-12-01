import SwiftUI
import TonicCore
import TonicDesign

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

    public init() {}

    public var body: some View {
        content
            .overlay(alignment: .top) { errorBanner }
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
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(TonicColor.separator.opacity(0.5), lineWidth: 0.5))
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: - 分栏（macOS / iPad）

    private var splitLayout: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: selectionBinding) { section in
                Label(section.title, systemImage: section.symbol)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 176, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom, spacing: 0) { sidebarFooter }
        } detail: {
            // 挂在 NavigationStack 外层：这样 push 进歌单详情 / 我喜欢的等页面时
            // 播放条跟着保留，而不是只贴在首屏。
            NavigationStack {
                destination
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { PlayerBar() }
        }
    }

    private var selectionBinding: Binding<AppSection?> {
        Binding(
            get: { selection },
            set: { value in
                if let value { selection = value }
            }
        )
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
        func body(content: Content) -> some View {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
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
    /// 我们只额外在它上方贴一条迷你播放器（`miniPlayerInset`）。
    ///
    /// 这一整段必须在 `#if !os(macOS)` 里：`Tab` / `.tabBarMinimizeBehavior` 这些
    /// 在 macOS 上是 unavailable，虽然 `content` 里不会走到这里，但定义本身也要编译。
    ///
    /// 迷你播放器挂在 `NavigationStack` **外层**：挂在根视图上时，push 到「我喜欢的」
    /// 「收藏」「历史播放」、歌单详情这些页面播放条就没了（那些页面不是根视图）。
    private var tabLayout: some View {
        TabView(selection: $selection) {
            Tab(value: AppSection.discover) {
                NavigationStack {
                    DiscoverView()
                }
                .miniPlayerInset()
            } label: {
                Label(AppSection.discover.title, systemImage: AppSection.discover.symbol)
            }

            Tab(value: AppSection.library) {
                NavigationStack {
                    LibraryView(onRequestLogin: { selection = .profile })
                }
                .miniPlayerInset()
            } label: {
                Label(AppSection.library.title, systemImage: AppSection.library.symbol)
            }

            Tab(value: AppSection.profile) {
                NavigationStack {
                    ProfileView()
                }
                .miniPlayerInset()
            } label: {
                Label(AppSection.profile.title, systemImage: AppSection.profile.symbol)
            }
        }
        .tint(TonicColor.accent)
        .modifier(MinimizeTabBarOnScroll())
    }
    #endif

    // MARK: - 共用

    @ViewBuilder
    private var destination: some View {
        switch selection {
        case .discover:
            DiscoverView()
        case .library:
            LibraryView(onRequestLogin: { selection = .profile })
        case .profile:
            ProfileView()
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
