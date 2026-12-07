import SwiftUI

/// 页面底部挂的播放器：iPhone 是悬浮迷你条，iPad / macOS 是整条播放条。
///
/// 必须挂在**页面自己**身上，不能挂到 `NavigationStack` 外层。
/// iOS 26 上 `safeAreaInset` 加在 NavigationStack 本身时，栈里页面
/// （尤其 push 出来的歌单详情）的 scroll content inset 不会跟着更新
/// （Apple 的已知问题），滚动到底时最后一首就藏在播放器按钮下面。
/// 挂在页面上就是普通 safe area：`ScrollView` / `List` / `Form` 会自动留出这段。
struct PlayerBottomBar: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        #if os(macOS)
        PlayerBar()
        #else
        // 和 AppShell 的布局判断保持一致：窄屏用迷你条，分栏用整条播放条。
        if horizontalSizeClass == .regular {
            PlayerBar()
        } else {
            MiniPlayerBar()
        }
        #endif
    }
}

extension View {
    /// 给当前页面挂上底部播放器，并让滚动内容自动避开它。
    ///
    /// 没在播歌时两个播放器都是零高度，`safeAreaInset` 不会占位，这里不用额外判断。
    func playerBarInset() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { PlayerBottomBar() }
    }
}
