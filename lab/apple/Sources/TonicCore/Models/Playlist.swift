import Foundation

/// 用户歌单。
///
/// `/api/playlists`（列表）和 `/api/playlists/{id}?with_items=true`（详情）共用这个结构：
/// 列表接口不带 `items`，详情接口才带，所以这里默认空数组。
public struct Playlist: Identifiable, Sendable, Equatable, Decodable {
    public let id: String
    public let name: String
    public let description: String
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
        owner = container.tonicString(.owner)
        isPublic = container.tonicBool(.isPublic)
        isMine = container.tonicBool(.isMine)
        count = container.tonicInt(.count)
        createdAt = container.tonicDate(.createdAt)
        updatedAt = container.tonicDate(.updatedAt)
        items = (try? container.decodeIfPresent([Song].self, forKey: .items)) ?? []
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
