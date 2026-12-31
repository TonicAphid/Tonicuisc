import Foundation

/// `/api/recommend`：一批推荐歌曲。
///
/// `source` 是服务端给的来源标记（`hot` = 按全局热度打散，`recent` = 冷启动时用最近入库），
/// UI 目前不展示，留着排查问题时看日志用。
public struct RecommendPage: Sendable, Equatable, Decodable {
    public let items: [Song]
    public let source: String
    public let pool: Int

    public init(items: [Song] = [], source: String = "", pool: Int = 0) {
        self.items = items
        self.source = source
        self.pool = pool
    }

    enum CodingKeys: String, CodingKey {
        case items
        case source
        case pool
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? container.decodeIfPresent([Song].self, forKey: .items)) ?? []
        source = container.tonicString(.source)
        pool = container.tonicInt(.pool)
    }
}

/// `/api/discover/personal`：私人「最近常听 + 每日漫游」。
public struct PersonalDiscover: Sendable, Equatable, Decodable {
    public let date: String
    public let frequent: [Song]
    public let daily: [Song]

    public init(date: String = "", frequent: [Song] = [], daily: [Song] = []) {
        self.date = date
        self.frequent = frequent
        self.daily = daily
    }

    enum CodingKeys: String, CodingKey {
        case date
        case frequent
        case daily
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = container.tonicString(.date)
        frequent = (try? container.decodeIfPresent([Song].self, forKey: .frequent)) ?? []
        daily = (try? container.decodeIfPresent([Song].self, forKey: .daily)) ?? []
    }
}

/// `/api/stats/heatmap`：GitHub 那种贡献热力图。
///
/// `items` 里的 `date` 是服务端本地时区的 `yyyyMMdd`（如 `"20261130"`），
/// 不是时间戳——直接按字符串建格子，跨时区也不会错位。
public struct ListenHeatmap: Sendable, Equatable, Decodable {
    public let days: Int
    public let totalSeconds: Int
    public let peakSeconds: Int
    public let streakDays: Int
    public let items: [ListenHeatmapDay]

    public init(
        days: Int = 0,
        totalSeconds: Int = 0,
        peakSeconds: Int = 0,
        streakDays: Int = 0,
        items: [ListenHeatmapDay] = []
    ) {
        self.days = days
        self.totalSeconds = totalSeconds
        self.peakSeconds = peakSeconds
        self.streakDays = streakDays
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case days
        case totalSeconds = "total_seconds"
        case peakSeconds = "peak_seconds"
        case streakDays = "streak_days"
        case items
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        days = container.tonicInt(.days)
        totalSeconds = container.tonicInt(.totalSeconds)
        peakSeconds = container.tonicInt(.peakSeconds)
        streakDays = container.tonicInt(.streakDays)
        items = (try? container.decodeIfPresent([ListenHeatmapDay].self, forKey: .items)) ?? []
    }
}

/// 热力图里的一天。
public struct ListenHeatmapDay: Identifiable, Sendable, Equatable, Decodable {
    /// `yyyyMMdd`，同时充当列表 id。
    public let date: String
    public let seconds: Int

    public var id: String { date }

    public init(date: String, seconds: Int = 0) {
        self.date = date
        self.seconds = seconds
    }

    enum CodingKeys: String, CodingKey {
        case date
        case seconds
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = container.tonicString(.date)
        seconds = container.tonicInt(.seconds)
    }
}
