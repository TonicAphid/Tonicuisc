import Foundation

/// App 级常量。
///
/// 这里刻意不放任何 UI 相关的东西：`TonicCore` 要能被单元测试直接 `import`，
/// 一旦掺进 SwiftUI 就会把整条依赖链拽进测试进程。
public enum AppInfo {
    public static let displayName = "Tonicuisc"
    public static let bundleIdentifier = "com.tonicuisc.app"

    public static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    public static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    /// 后端日志里能直接看出是哪个平台、哪个版本的客户端在请求。
    /// 三个 target 的 Info.plist 都写了 `TonicPlatform`，方便排查问题。
    public static var userAgent: String {
        "\(displayName)/\(version) (\(Platform.current.rawValue); build \(build))"
    }
}

/// 当前运行在哪个 Apple 平台。
///
/// 注意：**布局不要依赖它**。iPhone 和 iPad 是同一套 SwiftUI 代码，
/// 分栏还是标签页应该由 `horizontalSizeClass` 决定；这里只用来记录日志 / 做平台专属功能。
public enum Platform: String, Sendable, CaseIterable {
    case macOS
    case iOS
    case iPadOS

    public static var current: Platform {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "TonicPlatform") as? String,
           let value = Platform(rawValue: raw) {
            return value
        }
        #if os(macOS)
        return .macOS
        #else
        return .iOS
        #endif
    }

    /// 这个平台有没有触摸屏。
    public var isTouchFirst: Bool {
        self != .macOS
    }
}
