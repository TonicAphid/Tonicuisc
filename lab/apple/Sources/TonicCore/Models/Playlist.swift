import Foundation

/// 用户歌单。
///
/// `/api/playlists`（列表）和 `/api/playlists/{id}?with_items=true`（详情）共用这个结构：
/// 列表接口不带 `items`，详情接口才带，所以这里默认空数组。
public struct Playlist: Identifiable, Hashable, Sendable, Equatable, Decodable {
    public let id: String
    public let name: String
    public let description: String
    /// 封面：服务端直接给「第一首歌的封面」，空歌单 / 旧服务端是空串。
    public let cover: String
    public let owner: String
    /// 公开歌单会出现在别人的搜索结果里；私密歌单只有自己能看到。
    public let isPublic: Bool
    /// 当前账户是不是歌单的创建者。
    public let isMine: Bool
    public let count: Int
    public let createdAt: Date?
    public let updatedAt: Date?
    /// 歌单里的歌（只在详情接口返回，列表接口为空）。
    public let items: [Song]

    public init(
        id: String,
        name: String,
        description: String = "",
        cover: String = "",
        owner: String = "",
        isPublic: Bool = false,
        isMine: Bool = false,
        count: Int = 0,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        items: [Song] = []
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.cover = cover
        self.owner = owner
        self.isPublic = isPublic
        self.isMine = isMine
        self.count = count
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case cover
        case owner
        case isPublic = "public"
        case isMine = "mine"
        case count
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case items
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.tonicString(.id)
        name = container.tonicString(.name)
        description = container.tonicString(.description)
        cover = container.tonicString(.cover)
        owner = container.tonicString(.owner)
        isPublic = container.tonicBool(.isPublic)
        isMine = container.tonicBool(.isMine)
        count = container.tonicInt(.count)
        createdAt = container.tonicDate(.createdAt)
        updatedAt = container.tonicDate(.updatedAt)
        items = (try? container.decodeIfPresent([Song].self, forKey: .items)) ?? []
    }

    /// 封面地址；空串 / 非法地址返回 nil，列表里就退回渐变占位图。
    public var coverURL: URL? {
        guard !cover.isEmpty,
              let url = URL(string: cover),
              url.scheme != nil else { return nil }
        return url
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名歌单" : trimmed
    }
}

/// `/api/playlists` 的外层结构，只在 `TonicAPI` 内部用。
struct PlaylistListPayload: Decodable {
    let total: Int
    let items: [Playlist]

    enum CodingKeys: String, CodingKey {
        case total
        case items
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = container.tonicInt(.total)
        items = (try? container.decodeIfPresent([Playlist].self, forKey: .items)) ?? []
    }
}
