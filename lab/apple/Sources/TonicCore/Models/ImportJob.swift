import Foundation

/// 从其他音乐 App 导入歌单的任务。
///
/// 服务端把导入拆成两步：`POST /api/import/qq` 立即返回任务，客户端再用
/// `GET /api/import/{job_id}` 轮询进度。逐首搜索匹配要一两分钟，不能一次请求干等。
public struct ImportJob: Identifiable, Sendable, Equatable, Decodable {
    /// 任务 id，轮询进度用。
    public let id: String
    /// `queued` / `running` / `done` / `failed` / `cancelled`。
    ///
    /// 故意存字符串而不是 enum：后端以后加状态（比如 `paused`）时，老客户端
    /// 至少还能把原始状态显示出来，而不是整条任务解码失败。
    public let state: String
    public let url: String
    /// QQ 歌单的数字 id。
    public let disstid: String
    /// 源歌单名（拉到歌单之前是空串）。
    public let sourceName: String
    /// 源歌单封面（没有就是空串）。
    public let sourceCover: String
    /// 导入成功后落库的歌单 id；一首都没匹配上时服务端会把空歌单删掉，这里是空串。
    public let playlistID: String
    /// 源歌单的曲目总数（还没拉到歌单时为 0）。
    public let total: Int
    /// 已经匹配并写进歌单的曲目数。
    public let matched: Int
    /// 没匹配上的曲目：`title` / `artists` / `album` / `reason`。
    public let unmatched: [ImportUnmatched]
    /// 逐首导入时的错误（搜索失败 / 写入失败），服务端最多给 50 条。
    public let errors: [String]
    /// 任务级说明：失败原因，或者「没有匹配到任何歌曲」。
    public let message: String
    public let createdAt: Date?
    public let updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case state
        case url
        case disstid
        case sourceName = "source_name"
        case sourceCover = "source_cover"
        case playlistID = "playlist_id"
        case total
        case matched
        case unmatched
        case errors
        case message
        case createdAt = "created"
        case updatedAt = "updated"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.tonicString(.id)
        state = container.tonicString(.state)
        url = container.tonicString(.url)
        disstid = container.tonicString(.disstid)
        sourceName = container.tonicString(.sourceName)
        sourceCover = container.tonicString(.sourceCover)
        playlistID = container.tonicString(.playlistID)
        total = container.tonicInt(.total)
        matched = container.tonicInt(.matched)
        unmatched = (try? container.decodeIfPresent([ImportUnmatched].self, forKey: .unmatched)) ?? []
        errors = (try? container.decodeIfPresent([String].self, forKey: .errors)) ?? []
        message = container.tonicString(.message)
        createdAt = container.tonicDate(.createdAt)
        updatedAt = container.tonicDate(.updatedAt)
    }

    /// 任务是否已经结束（成功、失败、取消都算）。
    public var isTerminal: Bool {
        state == "done" || state == "failed" || state == "cancelled"
    }

    /// 还在排队或导入中——客户端应该继续轮询。
    public var isActive: Bool { !isTerminal }

    /// 已经处理完的曲目数：匹配上的 + 没匹配上的。
    ///
    /// 不直接信服务端的 `done` 字段：这两个数组/计数我们本来就要用，
    /// 本地算一遍不会出现「进度和列表对不上」。
    public var completed: Int { min(matched + unmatched.count, total) }

    /// 0...1，`total` 为 0（还没拉到歌单）时返回 0，别除零。
    public var progress: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(completed) / Double(total), 0), 1)
    }

    /// 状态的中文说明；未知状态原样显示。
    public var stateTitle: String {
        switch state {
        case "queued":
            return "排队中"
        case "running":
            return "导入中"
        case "done":
            return "已完成"
        case "failed":
            return "失败"
        case "cancelled":
            return "已取消"
        default:
            return state
        }
    }
}

/// 一首没匹配上的源曲目。
public struct ImportUnmatched: Sendable, Equatable, Decodable {
    public let title: String
    public let artists: String
    public let album: String
    /// 「没有匹配到」/「搜索失败」/「写入歌单失败」。
    public let reason: String

    enum CodingKeys: String, CodingKey {
        case title
        case artists
        case album
        case reason
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = container.tonicString(.title)
        artists = container.tonicString(.artists)
        album = container.tonicString(.album)
        reason = container.tonicString(.reason)
    }
}

/// `{"job": {...}}`。
struct ImportJobPayload: Decodable {
    let job: ImportJob
}

/// `/api/import` 的外层结构。
struct ImportListPayload: Decodable {
    let total: Int
    let items: [ImportJob]

    enum CodingKeys: String, CodingKey {
        case total
        case items
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = container.tonicInt(.total)
        items = (try? container.decodeIfPresent([ImportJob].self, forKey: .items)) ?? []
    }
}
