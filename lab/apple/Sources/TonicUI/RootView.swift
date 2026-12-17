import SwiftUI

/// App 的根视图。三个 target 都从这里进来，只有 `@main` 那一行不同。
///
/// 显式标 `@MainActor`：`AppSession` 的 init 是主 actor 隔离的，
/// 靠「View 协议自带 @MainActor」去推断太隐晦，写清楚省得以后又踩隔离错误。
@MainActor
public struct RootView: View {
    @State private var session: AppSession

    /// 允许外部注入会话（预览、UI 测试、macOS 菜单命令要拿到同一个实例）。
    public init(session: AppSession? = nil) {
        _session = State(initialValue: session ?? AppSession())
    }

    public var body: some View {
        AppShell()
            .preferredColorScheme(.dark)
            .environment(session)
            .task {
                session.start()
            }
    }
}
