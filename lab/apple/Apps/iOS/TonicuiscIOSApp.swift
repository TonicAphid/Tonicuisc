import SwiftUI
import TonicUI

/// iPhone 入口。
///
/// 三个 target 的 `@main` 只差这几行，其余全部复用 `TonicUI`——
/// 平台差异都收在 `AppShell` 的布局分支里。
@main
struct TonicuiscIOSApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
