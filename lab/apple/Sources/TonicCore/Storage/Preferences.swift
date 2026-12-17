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
    /// 忽略系统的「减弱动态效果」。
    ///
    /// 这个 App 的观感大半靠动效撑着：歌词逐行波浪、卡拉OK 扫光、远景模糊层次、
    /// 封面呼吸……系统开关一开，这些会被系统级全部关掉，看起来像「坏了」。
    /// 所以默认在 App 内覆盖系统开关；真想省电 / 怕晃眼，去设置里关掉这一项。
    public var ignoreSystemReduceMotion: Bool
    /// 置顶的歌单 id（最近置顶的在前）。
    ///
    /// 只在本机排序，不同步服务端：服务端没有「置顶」字段，而且歌单列表本来就按
    /// 「最近更新」排序——为了置顶去改 `updated` 会让歌单显示成「刚刚更新」，更怪。
    public var pinnedPlaylistIDs: [String]
    /// 每首歌的手动歌词偏移（秒）。key 为歌曲 id；正数让歌词提前，负数让歌词延后。
    public var lyricOffsets: [String: Double]
    /// App 关闭前最后播放的那首歌：重新打开时直接显示在底部播放栏（不恢复历史播放进度）。
    public var lastPlayedSong: Song?

    public static let maximumRecentSearches = 10
    public static let cacheLimitChoices = [256, 512, 1024, 2048]

    public init(
        serverAddress: String = ServerAddress.defaultAddress,
        playbackMode: PlaybackMode = .sequential,
        recentSearches: [String] = [],
        audioCacheEnabled: Bool = true,
        audioCacheLimitMB: Int = 512,
        ignoreSystemReduceMotion: Bool = true,
        pinnedPlaylistIDs: [String] = [],
        lyricOffsets: [String: Double] = [:],
        lastPlayedSong: Song? = nil
    ) {
        self.serverAddress = serverAddress
        self.playbackMode = playbackMode
        self.recentSearches = recentSearches
        self.audioCacheEnabled = audioCacheEnabled
        self.audioCacheLimitMB = audioCacheLimitMB
        self.ignoreSystemReduceMotion = ignoreSystemReduceMotion
        self.pinnedPlaylistIDs = pinnedPlaylistIDs
        self.lyricOffsets = lyricOffsets
        self.lastPlayedSong = lastPlayedSong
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
        static let ignoreReduceMotion = "tonic.preferences.ignoreSystemReduceMotion"
        static let pinnedPlaylists = "tonic.preferences.pinnedPlaylists"
        static let lyricOffsets = "tonic.preferences.lyricOffsets"
        static let lastPlayedSong = "tonic.preferences.lastPlayedSong"
    }

    public static func load(from defaults: UserDefaults = .standard) -> Preferences {
        let address = defaults.string(forKey: Key.serverAddress) ?? ServerAddress.defaultAddress
        let mode = PlaybackMode(rawValue: defaults.string(forKey: Key.playbackMode) ?? "") ?? .sequential
        let searches = defaults.stringArray(forKey: Key.recentSearches) ?? []
        // object(forKey:) 才能区分「没设过」和「设成 false」，不然默认值会被读成关
        let cacheEnabled = defaults.object(forKey: Key.cacheEnabled) as? Bool ?? true
        let cacheLimit = defaults.object(forKey: Key.cacheLimit) as? Int ?? 512
        // 旧版本没有这个键：没设过时按「忽略系统减弱动态效果」处理（App 内默认开满动效）
        let ignoreReduceMotion = defaults.object(forKey: Key.ignoreReduceMotion) as? Bool ?? true
        let pinned = defaults.stringArray(forKey: Key.pinnedPlaylists) ?? []
        var lyricOffsets: [String: Double] = [:]
        if let raw = defaults.dictionary(forKey: Key.lyricOffsets) {
            for (key, value) in raw {
                if let seconds = value as? Double {
                    lyricOffsets[key] = seconds
                } else if let number = value as? NSNumber {
                    lyricOffsets[key] = number.doubleValue
                }
            }
        }
        return Preferences(
            serverAddress: address,
            playbackMode: mode,
            recentSearches: searches,
            audioCacheEnabled: cacheEnabled,
            audioCacheLimitMB: cacheLimit,
            ignoreSystemReduceMotion: ignoreReduceMotion,
            pinnedPlaylistIDs: pinned,
            lyricOffsets: lyricOffsets,
            lastPlayedSong: defaults.data(forKey: Key.lastPlayedSong).flatMap {
                try? JSONDecoder().decode(Song.self, from: $0)
            }
        )
    }

    public static func save(_ preferences: Preferences, to defaults: UserDefaults = .standard) {
        defaults.set(preferences.serverAddress, forKey: Key.serverAddress)
        defaults.set(preferences.playbackMode.rawValue, forKey: Key.playbackMode)
        defaults.set(preferences.recentSearches, forKey: Key.recentSearches)
        defaults.set(preferences.audioCacheEnabled, forKey: Key.cacheEnabled)
        defaults.set(preferences.audioCacheLimitMB, forKey: Key.cacheLimit)
        defaults.set(preferences.ignoreSystemReduceMotion, forKey: Key.ignoreReduceMotion)
        defaults.set(preferences.pinnedPlaylistIDs, forKey: Key.pinnedPlaylists)
        defaults.set(preferences.lyricOffsets, forKey: Key.lyricOffsets)
        if let song = preferences.lastPlayedSong, let data = try? JSONEncoder().encode(song) {
            defaults.set(data, forKey: Key.lastPlayedSong)
        } else {
            defaults.removeObject(forKey: Key.lastPlayedSong)
        }
    }
}
