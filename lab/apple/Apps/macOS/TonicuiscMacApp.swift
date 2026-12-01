import SwiftUI
import TonicCore
import TonicUI

/// macOS 入口。
///
/// 和 iPad 版共用同一个 `AppSession` 实例：菜单栏命令必须操作**同一个**播放器，
/// 所以在 App 这一层持有会话，再注入给 `RootView`。
@main
struct TonicuiscMacApp: App {
    @State private var session = AppSession()

    var body: some Scene {
        WindowGroup {
            RootView(session: session)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            PlaybackCommands(session: session)
            SidebarCommands()
        }
    }
}
