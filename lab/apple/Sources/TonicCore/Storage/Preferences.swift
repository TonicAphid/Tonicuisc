import Foundation

/// 本地偏好。**纯值类型**：不持有 `UserDefaults`，也不做任何副作用，
/// 这样它既能在非隔离上下文里构造，也能直接进单元测试。
public struct Preferences: Sendable, Equatable {
    public var serverAddress: String
    public var playbackMode: PlaybackMode
    public var recentSearches: [String]
    /// 边听边存（弱网 / 断网时靠它）
    public var audioCacheEnabled: Bool
    /// 缓存上限，单位 MB
    public var audioCacheLimitMB: Int

    public static let maximumRecentSearches = 10
    public static let cacheLimitChoices = [256, 512, 1024, 2048]

    public init(
        serverAddress: String = ServerAddress.defaultAddress,
        playbackMode: PlaybackMode = .sequential,
        recentSearches: [String] = [],
        audioCacheEnabled: Bool = true,
        audioCacheLimitMB: Int = 512
    ) {
        self.serverAddress = serverAddress
        self.playbackMode = playbackMode
        self.recentSearches = recentSearches
        self.audioCacheEnabled = audioCacheEnabled
        self.audioCacheLimitMB = audioCacheLimitMB
    }

    /// 把一个关键词插到历史最前面：去重、限长。
    public mutating func remember(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > Self.maximumRecentSearches {
            recentSearches = Array(recentSearches.prefix(Self.maximumRecentSearches))
        }
    }

    public var serverURL: URL? {
        ServerAddress.normalize(serverAddress)
    }
}

/// 偏好落盘。
///
/// 用静态方法而不是实例：`UserDefaults` 不是 `Sendable`，把它塞进 `@Observable`
/// 的类里只会把隔离问题引进来。这里只在 AppSession 里同步读写，量也极小。
public enum PreferencesStorage {
    private enum Key {
        static let serverAddress = "tonic.preferences.serverAddress"
        static let playbackMode = "tonic.preferences.playbackMode"
        static let recentSearches = "tonic.preferences.recentSearches"
        static let cacheEnabled = "tonic.preferences.cacheEnabled"
        static let cacheLimit = "tonic.preferences.cacheLimitMB"
    }

    public static func load(from defaults: UserDefaults = .standard) -> Preferences {
        let address = defaults.string(forKey: Key.serverAddress) ?? ServerAddress.defaultAddress
        let mode = PlaybackMode(rawValue: defaults.string(forKey: Key.playbackMode) ?? "") ?? .sequential
        let searches = defaults.stringArray(forKey: Key.recentSearches) ?? []
        // object(forKey:) 才能区分「没设过」和「设成 false」，不然默认值会被读成关
        let cacheEnabled = defaults.object(forKey: Key.cacheEnabled) as? Bool ?? true
        let cacheLimit = defaults.object(forKey: Key.cacheLimit) as? Int ?? 512
        return Preferences(
            serverAddress: address,
            playbackMode: mode,
            recentSearches: searches,
            audioCacheEnabled: cacheEnabled,
            audioCacheLimitMB: cacheLimit
        )
    }

    public static func save(_ preferences: Preferences, to defaults: UserDefaults = .standard) {
        defaults.set(preferences.serverAddress, forKey: Key.serverAddress)
        defaults.set(preferences.playbackMode.rawValue, forKey: Key.playbackMode)
        defaults.set(preferences.recentSearches, forKey: Key.recentSearches)
        defaults.set(preferences.audioCacheEnabled, forKey: Key.cacheEnabled)
        defaults.set(preferences.audioCacheLimitMB, forKey: Key.cacheLimit)
    }
}
