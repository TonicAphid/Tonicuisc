import Foundation
import os

/// 统一日志出口。
///
/// 用 `os.Logger` 而不是 `print`：真机上 `print` 会拖慢滚动，而 Logger 是编译期结构化、
/// 发布版也能按 subsystem 过滤。Console.app 里筛 `subsystem:com.tonicuisc.app` 即可。
public enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? AppInfo.bundleIdentifier

    public static let network = Logger(subsystem: subsystem, category: "network")
    public static let auth = Logger(subsystem: subsystem, category: "auth")
    public static let player = Logger(subsystem: subsystem, category: "player")
    public static let library = Logger(subsystem: subsystem, category: "library")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
}
