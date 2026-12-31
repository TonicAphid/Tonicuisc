import Foundation
import Observation
import TonicCore

/// 组合根：把网络、播放器、登录、两个列表模型装配在一起。
///
/// 三端共用同一个 `AppSession`，差异只在 `AppShell` 的布局。
/// 之所以放在 UI 模块而不是 Core：它持有 `SearchModel` / `LibraryModel`（带界面状态），
/// 而 Core 要保持「纯到能跑单测」。
@MainActor
@Observable
public final class AppSession {
    public enum ServerStatus: Equatable, Sendable {
        case unknown
        case checking
        case online
        case offline(String)
    }

    public private(set) var api: TonicAPI
    public let credentials: any CredentialStore
    public private(set) var preferences: Preferences

    public let player: AudioPlayer
    public let deviceLogin: DeviceLogin
    public let search: SearchModel
    public let library: LibraryModel
    /// 音频磁盘缓存（边听边存）
    public let cache: AudioCache
    public private(set) var cacheStats: AudioCache.Stats = .init()
    /// 只在模块内用（播放页的歌词），不对外暴露。
    let lyrics: LyricsModel

    public private(set) var isAuthenticated: Bool
    public private(set) var serverStatus: ServerStatus = .unknown
    public private(set) var account: AccountProfile?
    public private(set) var devices: [DeviceInfo] = []
    public private(set) var lastError: String?
    /// 全局「加入歌单」弹层目标曲目（任意页面的歌曲菜单触发）。
    var pendingAddToPlaylistSong: Song?

    /// 整个会话图都在这一个 init 里建起来，**必须是 MainActor 隔离的**（别加 `nonisolated`）：
    /// `@Observable` 的属性在非隔离上下文里写不了（见 AudioPlayer.init 的注释）。
    /// 调用点都在主线程（`App` / `View` 的 init 本身就继承 @MainActor），不影响使用。
    public init(
        credentials: any CredentialStore = KeychainCredentialStore(),
        preferences: Preferences = PreferencesStorage.load()
    ) {
        let url = ServerAddress.normalize(preferences.serverAddress) ?? ServerAddress.fallbackURL
        let api = TonicAPI(baseURL: url, apiKey: credentials.load()?.apiKey)

        self.credentials = credentials
        self.preferences = preferences
        self.api = api
        self.isAuthenticated = !(credentials.load()?.apiKey ?? "").isEmpty
        self.cache = AudioCache(
            directory: AudioCache.defaultDirectory(),
            limitBytes: Int64(preferences.audioCacheLimitMB) * 1024 * 1024
        )
        self.player = AudioPlayer(api: api, mode: preferences.playbackMode)
        self.deviceLogin = DeviceLogin(api: api, credentials: credentials)
        self.search = SearchModel(api: api)
        self.library = LibraryModel(api: api)
        self.lyrics = LyricsModel(api: api)

        // 所有存储属性都就位了，现在才动 player 的内部状态
        self.player.cache = self.cache
        self.player.cacheWritesEnabled = preferences.audioCacheEnabled

        // 歌词异步加载就绪后立刻推一次给锁屏 / 控制中心（后台切歌或未打开播放页也能及时出词）
        self.lyrics.onReady = { [weak self] in
            self?.player.refreshNowPlaying()
        }

        // 控制中心 / CarPlay 的第二行显示当前这句歌词
        // 返回类型写死成 String?：闭包是可选类型，不标的话编译器会把 `return nil`
        // 当成「返回 String」直接报错。
        self.player.lyricProvider = { [weak self] () -> String? in
            guard let self else { return nil }
            let offset = self.player.current.map { self.lyricOffset(for: $0.id) } ?? 0
            return self.lyrics.currentLine(at: self.player.elapsed + offset)
        }

        self.player.onCurrentSongChanged = { [weak self] song in
            guard let self else { return }
            guard let song else {
                self.lyrics.reset()
                return
            }
            if self.preferences.lastPlayedSong != song {
                self.preferences.lastPlayedSong = song
                PreferencesStorage.save(self.preferences)
            }
            // 切歌即自动加载当前歌词并预取下一首，不依赖用户是否打开全屏播放页；
            // App 在后台自动连播或从控制中心 / 耳机切歌时，锁屏歌词同样实时更新。
            self.lyrics.load(songID: song.id)
            self.prefetchNextTrackLyrics()
        }

        if let lastSong = preferences.lastPlayedSong {
            self.player.restoreLastSong(lastSong)
            self.lyrics.load(songID: lastSong.id)
        }
    }

    /// 按当前播放顺序（兼容随机播放）预取队列下一首歌的歌词落盘。
    private func prefetchNextTrackLyrics() {
        let queue = player.queue
        let nextPos = queue.position + 1
        guard nextPos >= 0, nextPos < queue.order.count else { return }
        let songIndex = queue.order[nextPos]
        guard queue.songs.indices.contains(songIndex) else { return }
        lyrics.prefetch(songID: queue.songs[songIndex].id)
    }

    // MARK: - 生命周期

    /// App 出现在屏幕上时调一次。
    public func start() {
        player.activate()
        Task { await refreshServerStatus() }
        if isAuthenticated {
            Task { await refreshAccount() }
        }
    }

    public func refreshServerStatus() async {
        serverStatus = .checking
        let ok = await api.ping()
        serverStatus = ok ? .online : .offline("连不上 \(ServerAddress.display(api.baseURL))")
    }

    public func refreshAccount() async {
        do {
            account = try await api.profile()
            devices = try await api.devices()
            lastError = nil
            await library.refreshAll()
        } catch let error as APIError where error == .unauthorized {
            // Key 被吊销 / 服务端换了 Redis：本地凭证已经没用了，清掉去重新配对
            signOut()
        } catch is CancellationError {
            return
        } catch let error as APIError where error == .cancelled {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - 搜索

    public func runSearch(_ keyword: String? = nil) {
        let text = (keyword ?? search.query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        search.query = text
        search.submit()
        preferences.remember(text)
        PreferencesStorage.save(preferences)
    }

    public func clearSearchHistory() {
        preferences.recentSearches = []
        PreferencesStorage.save(preferences)
    }

    // MARK: - 服务器

    /// 返回 false 表示地址格式不对。
    @discardableResult
    public func applyServerAddress(_ raw: String) -> Bool {
        guard let url = ServerAddress.normalize(raw) else { return false }
        preferences.serverAddress = url.absoluteString
        PreferencesStorage.save(preferences)
        rebuildAPI(baseURL: url)
        search.reset()
        library.reset()
        serverStatus = .unknown
        Task { await refreshServerStatus() }
        if isAuthenticated {
            Task { await refreshAccount() }
        }
        return true
    }

    // MARK: - 账户

    /// 设备码登录成功后调用：存 Key、重建 API、拉账户信息。
    public func adopt(_ credentials: DeviceCredentials) {
        self.credentials.save(credentials)
        isAuthenticated = true
        rebuildAPI(baseURL: api.baseURL)
        deviceLogin.reset()
        Task { await refreshAccount() }
    }

    public func signOut() {
        credentials.clear()
        isAuthenticated = false
        account = nil
        devices = []
        library.reset()
        rebuildAPI(baseURL: api.baseURL)
    }

    public func revoke(_ device: DeviceInfo) async {
        do {
            try await api.revokeDevice(device.id)
            if device.current {
                signOut()
            } else {
                devices = try await api.devices()
            }
        } catch is CancellationError {
            return
        } catch let error as APIError where error == .cancelled {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - 歌单置顶

    /// 歌单是否被置顶（本机排序偏好，不同步服务端）。
    public func isPlaylistPinned(_ id: String) -> Bool {
        preferences.pinnedPlaylistIDs.contains(id)
    }

    /// 置顶 / 取消置顶；新置顶的排在最前。
    public func togglePinnedPlaylist(_ id: String) {
        if let index = preferences.pinnedPlaylistIDs.firstIndex(of: id) {
            preferences.pinnedPlaylistIDs.remove(at: index)
        } else {
            preferences.pinnedPlaylistIDs.insert(id, at: 0)
        }
        PreferencesStorage.save(preferences)
    }

    /// 让顶部全局错误横幅显示一条错误（页面里的写操作失败时用）。
    public func reportError(_ message: String) {
        lastError = message
    }

    // MARK: - 缓存

    public func setCacheEnabled(_ enabled: Bool) {
        preferences.audioCacheEnabled = enabled
        PreferencesStorage.save(preferences)
        player.cacheWritesEnabled = enabled
    }

    public func setCacheLimit(_ megabytes: Int) {
        preferences.audioCacheLimitMB = megabytes
        PreferencesStorage.save(preferences)
        Task {
            await cache.setLimit(bytes: Int64(megabytes) * 1024 * 1024)
            await refreshCacheStats()
        }
    }

    public func refreshCacheStats() async {
        cacheStats = await cache.stats()
    }

    public func clearCache() {
        Task {
            await cache.clear()
            await refreshCacheStats()
        }
    }

    public var cacheStatsText: String {
        let megabytes = cacheStats.megabytes
        let size = megabytes >= 100 ? String(format: "%.0f MB", megabytes) : String(format: "%.1f MB", megabytes)
        return "\(cacheStats.count) 首 · \(size)"
    }

    // MARK: - 动效

    /// 歌词动效是否忽略系统的「减弱动态效果」。
    ///
    /// 系统那个开关是给「全系统」用的，但本 App 的歌词波浪、卡拉OK 扫光、模糊层次
    /// 都属于核心体验；开着「减弱动态效果」时这些会整体消失。所以在 App 内默认覆盖，
    /// 想真正省电 / 防晃眼可以关掉。
    public func setIgnoreSystemReduceMotion(_ ignored: Bool) {
        preferences.ignoreSystemReduceMotion = ignored
        PreferencesStorage.save(preferences)
    }

    // MARK: - 歌词偏移微调

    /// 某首歌的手动歌词偏移（秒）。正数让歌词提前，负数让歌词延后。
    public func lyricOffset(for songID: String) -> TimeInterval {
        preferences.lyricOffsets[songID] ?? 0
    }

    /// 按步进微调某首歌的歌词偏移（限制在 ±15 秒内，对齐到 0.05 秒避免浮点尾数）。
    public func adjustLyricOffset(for songID: String, by delta: TimeInterval) {
        let raw = lyricOffset(for: songID) + delta
        let clamped = min(max(raw, -15), 15)
        let rounded = (clamped * 20).rounded() / 20
        setLyricOffset(rounded, for: songID)
    }

    public func setLyricOffset(_ offset: TimeInterval, for songID: String) {
        if abs(offset) < 0.001 {
            preferences.lyricOffsets.removeValue(forKey: songID)
        } else {
            preferences.lyricOffsets[songID] = offset
        }
        PreferencesStorage.save(preferences)
    }

    // MARK: - 播放模式

    public func setPlaybackMode(_ mode: PlaybackMode) {
        player.setMode(mode)
        preferences.playbackMode = mode
        PreferencesStorage.save(preferences)
    }

    public func cyclePlaybackMode() {
        player.cycleMode()
        preferences.playbackMode = player.mode
        PreferencesStorage.save(preferences)
    }

    public func dismissError() {
        lastError = nil
    }

    /// 浏览器里要打开的登录页。
    public var loginURL: URL {
        api.baseURL.appending(path: "login")
    }

    // MARK: - 内部

    private func rebuildAPI(baseURL: URL) {
        let api = TonicAPI(baseURL: baseURL, apiKey: credentials.load()?.apiKey)
        self.api = api
        // 换服务器时先把播放停掉，再换 API：否则旧 Task 会往新地址上报
        player.teardown()
        player.api = api
        player.activate()
        deviceLogin.api = api
        search.api = api
        library.api = api
        lyrics.api = api
        lyrics.reset()
    }
}
