import Foundation

/// 三个个人列表。**顺序即界面上分段的顺序**。
public enum LibraryKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case like
    case favorite
    case history

    public var id: String { rawValue }
}

/// `/api/library/summary` 里的 `counts`。
///
/// 后端直接给一个 `{"like": 12, "favorite": 3, "history": 88}` 的字典，
/// 这里解码成三个具名属性，UI 里就不用到处写字符串 key。
public struct LibraryCounts: Sendable, Equatable, Decodable {
    public var like: Int
    public var favorite: Int
    public var history: Int

    public init(like: Int = 0, favorite: Int = 0, history: Int = 0) {
        self.like = like
        self.favorite = favorite
        self.history = history
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode([String: Int].self)) ?? [:]
        like = raw[LibraryKind.like.rawValue] ?? 0
        favorite = raw[LibraryKind.favorite.rawValue] ?? 0
        history = raw[LibraryKind.history.rawValue] ?? 0
    }

    public func count(for kind: LibraryKind) -> Int {
        switch kind {
        case .like: return like
        case .favorite: return favorite
        case .history: return history
        }
    }
}

/// 「我的列表」的概览：三个数量 + 喜欢 / 收藏的 id 集合。
///
/// id 集合是给搜索页画红心用的：一次请求拿齐，不用为每首歌再查一遍。
public struct LibrarySummary: Sendable, Equatable {
    public var counts: LibraryCounts
    public var likeIDs: Set<String>
    public var favoriteIDs: Set<String>

    public init(counts: LibraryCounts = LibraryCounts(), likeIDs: Set<String> = [], favoriteIDs: Set<String> = []) {
        self.counts = counts
        self.likeIDs = likeIDs
        self.favoriteIDs = favoriteIDs
    }

    public static let empty = LibrarySummary()

    public func contains(_ kind: LibraryKind, songID: String) -> Bool {
        switch kind {
        case .like: return likeIDs.contains(songID)
        case .favorite: return favoriteIDs.contains(songID)
        case .history: return false
        }
    }

    public func count(for kind: LibraryKind) -> Int {
        counts.count(for: kind)
    }
}

/// 单个列表的内容。
public struct LibraryPage: Sendable, Equatable, Decodable {
    public let kind: LibraryKind
    public let total: Int
    public let items: [Song]

    public init(kind: LibraryKind, total: Int, items: [Song]) {
        self.kind = kind
        self.total = total
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case total
        case items
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKind = container.tonicString(.kind)
        kind = LibraryKind(rawValue: rawKind) ?? .like
        total = container.tonicInt(.total)
        items = (try? container.decodeIfPresent([Song].self, forKey: .items)) ?? []
    }
}

/// `/api/library/summary` 的原始结构，只在 `TonicAPI` 内部用。
struct LibrarySummaryPayload: Decodable {
    let counts: LibraryCounts
    let likeIDs: [String]
    let favoriteIDs: [String]

    enum CodingKeys: String, CodingKey {
        case counts
        case likeIDs = "like_ids"
        case favoriteIDs = "favorite_ids"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        counts = (try? container.decodeIfPresent(LibraryCounts.self, forKey: .counts)) ?? LibraryCounts()
        likeIDs = (try? container.decodeIfPresent([String].self, forKey: .likeIDs)) ?? []
        favoriteIDs = (try? container.decodeIfPresent([String].self, forKey: .favoriteIDs)) ?? []
    }
}
