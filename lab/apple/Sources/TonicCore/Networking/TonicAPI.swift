import Foundation

/// 一个可以直接播的地址。
///
/// 直链来自音源 CDN，很多都需要带 `Referer` / `Cookie`——`headers` 就是给播放器用的。
public struct PlaybackSource: Sendable, Equatable, Decodable {
    public let url: URL
    public let headers: [String: String]
    public let ext: String

    public init(url: URL, headers: [String: String] = [:], ext: String = "") {
        self.url = url
        self.headers = headers
        self.ext = ext
    }

    enum CodingKeys: String, CodingKey {
        case url
        case headers
        case ext
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = container.tonicString(.url)
        // 只认 http(s)：这个地址来自服务端 / 音源，`file://` 之类的 scheme 不该被播放器去打开
        guard let parsed = URL(string: raw),
              let scheme = parsed.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw APIError.decoding("播放地址无效：\(raw)")
        }
        url = parsed
        headers = (try? container.decodeIfPresent([String: String].self, forKey: .headers)) ?? [:]
        ext = container.tonicString(.ext)
    }
}

/// 新建歌单的请求体。
private struct PlaylistCreateBody: Encodable {
    let name: String
    let description: String
    let isPublic: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case isPublic = "public"
    }
}

/// 后端 API 的类型化门面。
///
/// 所有 `APIClient` 的裸路径只出现在这个文件里：以后接口改名、加版本前缀，
/// 改一处就够，UI 完全不用动。
public struct TonicAPI: Sendable {
    public let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public init(baseURL: URL, apiKey: String? = nil) {
        self.client = APIClient(baseURL: baseURL, apiKey: apiKey)
    }

    public var baseURL: URL { client.baseURL }
    public var apiKey: String? { client.apiKey }

    // MARK: - 搜索

    public func search(keyword: String, offset: Int = 0, limit: Int? = nil, refresh: Bool = false) async throws -> SearchPage {
        var query = [
            URLQueryItem(name: "keyword", value: keyword),
            URLQueryItem(name: "offset", value: String(offset))
        ]
        if let limit {
            query.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        if refresh {
            query.append(URLQueryItem(name: "refresh", value: "true"))
        }
        return try await client.get("/api/search", query: query)
    }

    /// 补齐 QQ 封面：搜索返回的是音源原图，服务端在后台查完 QQ 后，
    /// 客户端用这个接口把封面换掉（不重新搜索）。
    ///
    /// 返回 `id -> 封面地址`，只包含已经有结论的歌：查完 QQ 没有更好封面的
    /// 会原样返回音源原图（可能为空串），**没出现的 id 表示还在查**，稍后再问。
    public func covers(ids: [String]) async throws -> [String: String] {
        let payload: CoversPayload = try await client.post("/api/covers", body: CoversRequest(ids: ids))
        return payload.covers
    }

    // MARK: - 播放

    /// 音源直链：客户端直连 CDN，最快出声。
    public func playbackSource(for songID: String) async throws -> PlaybackSource {
        try await client.get("/api/url/\(songID)")
    }

    /// 服务端中转地址：直链不可用时的兜底，同源、支持 Range 拖动。
    ///
    /// **必须带 `relay=1`**：不带的话 `/api/stream` 会先 302 回音源 CDN——
    /// 而这条路径的触发前提正是「那个 CDN 地址刚刚播不了」，跳过去只会再失败一次。
    /// （Flutter 端当初就踩过这个坑，见 `.workbuddy/memory` 里的审计记录。）
    public func streamURL(for songID: String) -> URL? {
        let base = client.baseURL.appending(path: "api/stream/\(songID)")
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base
        }
        components.queryItems = [URLQueryItem(name: "relay", value: "1")]
        return components.url ?? base
    }

    /// 服务端本地是否已经有整首（HEAD，不拉数据）。
    ///
    /// 命中就可以直接播 `cachedStreamURL`：不用解析直链、也不怕 CDN 链接过期。
    public func isServerCached(songID: String) async -> Bool {
        await client.headStatus("/api/cache/\(songID)") == 200
    }

    /// 服务端缓存地址（命中时是个支持 Range 的普通文件响应）。
    public func cachedStreamURL(for songID: String) -> URL {
        client.baseURL.appending(path: "api/cache/\(songID)")
    }

    /// 让服务端顺手存一份。202 排队 / 200 已有 / 409 正在中转 / 404 不认识，
    /// 都是正常答案，不该影响播放。
    public func warmServerCache(songID: String) async {
        try? await client.post("/api/cache/\(songID)")
    }

    /// 增强歌词（逐字 + 翻译 + 罗马音）。`ready == false` 表示服务端还在抓，过两秒再问。
    public func lyrics(for songID: String) async throws -> EnhancedLyrics {
        try await client.get("/api/lyric/\(songID)", query: [URLQueryItem(name: "format", value: "enhanced")])
    }

    /// 上报这次听了多少秒（服务端按设备限速，失败就算了，别打扰用户）。
    public func reportListen(songID: String, seconds: Int) async throws {
        guard seconds > 0 else { return }
        let payload = ListenReport(songID: songID, seconds: min(seconds, 6 * 3600))
        try await client.postIgnoringResponse("/api/listen", body: payload)
    }

    // MARK: - 个人列表

    public func librarySummary() async throws -> LibrarySummary {
        let payload: LibrarySummaryPayload = try await client.get("/api/library/summary")
        return LibrarySummary(
            counts: payload.counts,
            likeIDs: Set(payload.likeIDs),
            favoriteIDs: Set(payload.favoriteIDs)
        )
    }

    public func libraryItems(_ kind: LibraryKind, limit: Int = 200) async throws -> LibraryPage {
        try await client.get(
            "/api/library/\(kind.rawValue)",
            query: [URLQueryItem(name: "limit", value: String(limit))]
        )
    }

    public func addToLibrary(_ kind: LibraryKind, songID: String) async throws {
        try await client.postIgnoringResponse(
            "/api/library/\(kind.rawValue)",
            body: LibraryMutation(songID: songID)
        )
    }

    public func removeFromLibrary(_ kind: LibraryKind, songID: String) async throws {
        try await client.deleteIgnoringResponse("/api/library/\(kind.rawValue)/\(songID)")
    }

    public func reorderLibrary(_ kind: LibraryKind, songIDs: [String]) async throws {
        try await client.putIgnoringResponse(
            "/api/library/\(kind.rawValue)/reorder",
            body: PlaylistReorderBody(songIDs: songIDs)
        )
    }

    public func clearLibrary(_ kind: LibraryKind) async throws {
        try await client.deleteIgnoringResponse("/api/library/\(kind.rawValue)")
    }

    // MARK: - 歌单

    /// 我创建的歌单（按最近更新排序）。
    public func myPlaylists() async throws -> [Playlist] {
        let payload: PlaylistListPayload = try await client.get("/api/playlists")
        return payload.items
    }

    /// 单个歌单。`withItems` 为 true 时一起把歌带回来（详情页用）。
    public func playlist(id: String, withItems: Bool = true) async throws -> Playlist {
        try await client.get(
            "/api/playlists/\(id)",
            query: [URLQueryItem(name: "with_items", value: withItems ? "true" : "false")]
        )
    }

    /// 新建歌单。默认私密——公不公开之后可以在网页端改。
    public func createPlaylist(
        name: String,
        description: String = "",
        isPublic: Bool = false
    ) async throws -> Playlist {
        try await client.post(
            "/api/playlists",
            body: PlaylistCreateBody(name: name, description: description, isPublic: isPublic)
        )
    }

    /// 删除自己的歌单（连同歌单里的曲目，服务端不可恢复）。
    public func deletePlaylist(id: String) async throws {
        try await client.deleteIgnoringResponse("/api/playlists/\(id)")
    }

    /// 往歌单添加一首歌。
    public func addToPlaylist(playlistID: String, songID: String) async throws -> Playlist {
        try await client.post("/api/playlists/\(playlistID)/items", body: LibraryMutation(songID: songID))
    }

    /// 拖拽重排歌单内曲目顺序。
    public func reorderPlaylist(playlistID: String, songIDs: [String]) async throws -> Playlist {
        try await client.put("/api/playlists/\(playlistID)/reorder", body: PlaylistReorderBody(songIDs: songIDs))
    }

    /// 从歌单里移除一首歌。只删歌单条目，歌曲本身和别的歌单不受影响。
    public func removeFromPlaylist(playlistID: String, songID: String) async throws {
        try await client.deleteIgnoringResponse("/api/playlists/\(playlistID)/items/\(songID)")
    }

    // MARK: - 导入歌单

    /// 从 QQ 音乐公开歌单导入：立即返回任务，用 `importJob(id:)` 轮询进度。
    ///
    /// `url` 只接受 `y.qq.com` 的歌单分享链接或纯数字歌单 id（服务端会校验，
    /// 私密歌单 / 不存在的歌单会变成任务失败，而不是这里抛错）。
    public func importPlaylist(url: String, isPublic: Bool = false) async throws -> ImportJob {
        let payload: ImportJobPayload = try await client.post(
            "/api/import/qq",
            body: ImportRequest(url: url, isPublic: isPublic)
        )
        return payload.job
    }

    /// 导入进度。`job.state` 进入终态（done / failed / cancelled）就不用再问了。
    public func importJob(id: String) async throws -> ImportJob {
        let payload: ImportJobPayload = try await client.get("/api/import/\(id)")
        return payload.job
    }

    /// 最近的导入任务，最新的在前。
    public func recentImports(limit: Int = 20) async throws -> [ImportJob] {
        let payload: ImportListPayload = try await client.get(
            "/api/import",
            query: [URLQueryItem(name: "limit", value: String(limit))]
        )
        return payload.items
    }

    /// 取消导入；已经写进歌单的歌曲会留着（服务端刻意不删数据）。
    public func cancelImport(id: String) async throws -> ImportJob {
        let payload: ImportJobPayload = try await client.delete("/api/import/\(id)")
        return payload.job
    }

    // MARK: - 推荐与统计

    /// 推荐：服务端按全局收听热度随机打散，每次调用结果都不一样。
    ///
    /// **不需要登录**：没配对的设备也能刷到内容，点红心时才提示去登录。
    public func recommendations(limit: Int = 30, seed: Int? = nil) async throws -> RecommendPage {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let seed {
            query.append(URLQueryItem(name: "seed", value: String(seed)))
        }
        return try await client.get("/api/recommend", query: query)
    }

    /// 私人「最近常听 + 每日漫游」（**需要登录**）。
    public func personalDiscover(frequentLimit: Int = 12, dailyLimit: Int = 24) async throws -> PersonalDiscover {
        try await client.get(
            "/api/discover/personal",
            query: [
                URLQueryItem(name: "frequent_limit", value: String(frequentLimit)),
                URLQueryItem(name: "daily_limit", value: String(dailyLimit)),
            ]
        )
    }

    /// 听歌热力图（**需要登录**）：每天一格，值 = 当天累计听歌秒数。
    public func listenHeatmap(days: Int = 200) async throws -> ListenHeatmap {
        try await client.get(
            "/api/stats/heatmap",
            query: [URLQueryItem(name: "days", value: String(days))]
        )
    }

    // MARK: - 账户与设备

    public func profile() async throws -> AccountProfile {
        try await client.get("/api/me")
    }

    public func devices() async throws -> [DeviceInfo] {
        let payload: DeviceListPayload = try await client.get("/api/devices")
        return payload.items
    }

    public func revokeDevice(_ deviceID: String) async throws {
        try await client.deleteIgnoringResponse("/api/devices/\(deviceID)")
    }

    // MARK: - 设备码登录

    public func startDeviceHandshake(_ handshake: DeviceHandshake) async throws -> DeviceChallenge {
        let payload: DeviceChallengePayload = try await client.post(
            "/api/device/start",
            body: DeviceStartRequest(handshake)
        )
        return DeviceChallenge(
            userCode: payload.userCode,
            pollSecret: handshake.pollSecret,
            expiresIn: payload.expiresIn,
            loginPath: payload.loginPath
        )
    }

    public func pollDevice(_ challenge: DeviceChallenge) async throws -> DeviceAuthResult {
        try await client.post(
            "/api/device/status",
            body: DevicePollRequest(userCode: challenge.userCode, pollSecret: challenge.pollSecret)
        )
    }

    // MARK: - 健康检查

    /// 地址填得对不对，一次 GET 就知道。
    public func ping() async -> Bool {
        do {
            _ = try await client.getData("/api/health")
            return true
        } catch {
            return false
        }
    }
}

// MARK: - 请求体

private struct CoversRequest: Encodable {
    let ids: [String]
}

/// 导入任务请求体：`sources` 留空就是走服务端默认音源。
private struct ImportRequest: Encodable {
    let url: String
    let isPublic: Bool

    enum CodingKeys: String, CodingKey {
        case url
        case isPublic = "public"
    }
}

private struct CoversPayload: Decodable {
    let covers: [String: String]
}

private struct LibraryMutation: Encodable {
    let songID: String

    enum CodingKeys: String, CodingKey {
        case songID = "song_id"
    }
}

private struct PlaylistReorderBody: Encodable {
    let songIDs: [String]

    enum CodingKeys: String, CodingKey {
        case songIDs = "song_ids"
    }
}

private struct ListenReport: Encodable {
    let songID: String
    let seconds: Int

    enum CodingKeys: String, CodingKey {
        case songID = "song_id"
        case seconds
    }
}

private struct DeviceStartRequest: Encodable {
    let userCode: String
    let pollSecret: String
    let name: String
    let deviceID: String

    init(_ handshake: DeviceHandshake) {
        userCode = handshake.userCode
        pollSecret = handshake.pollSecret
        name = handshake.name
        deviceID = handshake.deviceID ?? ""
    }

    enum CodingKeys: String, CodingKey {
        case userCode = "user_code"
        case pollSecret = "poll_secret"
        case name
        case deviceID = "device_id"
    }
}

private struct DevicePollRequest: Encodable {
    let userCode: String
    let pollSecret: String

    enum CodingKeys: String, CodingKey {
        case userCode = "user_code"
        case pollSecret = "poll_secret"
    }
}
