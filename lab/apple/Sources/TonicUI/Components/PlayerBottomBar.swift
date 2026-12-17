import SwiftUI

/// 页面底部挂的播放器：
/// - macOS / iPad 宽屏（`regular`）：悬浮胶囊播放条 `PlayerBar`；
/// - iPhone / 窄屏（iOS 26.1+）：由 `AppShell` 的系统原生 `.tabViewBottomAccessory` 承接，
///   这里返回空视图避免重复叠两条；
/// - iPhone / 窄屏（iOS 18–26.0）：悬浮液态玻璃胶囊 `MiniPlayerBar`。
struct PlayerBottomBar: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        #if os(macOS)
        PlayerBar()
        #else
        if horizontalSizeClass == .regular {
            PlayerBar()
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.1, *) {
                EmptyView()
            } else {
                MiniPlayerBar()
            }
            #else
            MiniPlayerBar()
            #endif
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
