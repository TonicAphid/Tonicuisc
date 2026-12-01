import SwiftUI
import TonicCore
import TonicUI

/// iPad 入口。
///
/// 和 iPhone 是同一份界面代码：竖屏 / 分屏窄的时候自动落到 `TabView`，
/// 全屏时自动变成侧栏分栏。这里只多挂了一组外接键盘能用的播放命令。
@main
struct TonicuiscIPadApp: App {
    @State private var session = AppSession()

    var body: some Scene {
        WindowGroup {
            RootView(session: session)
        }
        .commands {
            PlaybackCommands(session: session)
        }
    }
}
