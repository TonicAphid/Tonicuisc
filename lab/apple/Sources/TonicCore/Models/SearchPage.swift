import Foundation

/// `/api/search` 的整页结果。
public struct SearchPage: Sendable, Equatable {
    public let keyword: String
    public let total: Int
    public let offset: Int
    public let hasMore: Bool
    /// 服务端这次搜索花了多少秒——搜索页要显示「用时 x.x 秒」。
    public let elapsed: Double
    public let items: [Song]

    public init(keyword: String, total: Int, offset: Int, hasMore: Bool, elapsed: Double, items: [Song]) {
        self.keyword = keyword
        self.total = total
        self.offset = offset
        self.hasMore = hasMore
        self.elapsed = elapsed
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case keyword
        case total
        case offset
        case elapsed
        case items
        case hasMore = "has_more"
    }
}

extension SearchPage: Decodable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        keyword = container.tonicString(.keyword)
        total = container.tonicInt(.total)
        offset = container.tonicInt(.offset)
        hasMore = container.tonicBool(.hasMore)
        elapsed = container.tonicDouble(.elapsed)
        items = (try? container.decodeIfPresent([Song].self, forKey: .items)) ?? []
    }
}
