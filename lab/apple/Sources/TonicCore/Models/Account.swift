import Foundation

/// `/api/me`：当前账户 + 本设备信息。
///
/// 未登录时后端也会返回（字段全空），所以全部字段都可选。
public struct AccountProfile: Sendable, Equatable {
    public let deviceID: String?
    public let deviceName: String?
    public let username: String?
    public let userID: String?
    public let createdAt: Date?
    public let lastSeen: Date?

    public init(
        deviceID: String? = nil,
        deviceName: String? = nil,
        username: String? = nil,
        userID: String? = nil,
        createdAt: Date? = nil,
        lastSeen: Date? = nil
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.username = username
        self.userID = userID
        self.createdAt = createdAt
        self.lastSeen = lastSeen
    }

    public var displayName: String {
        let name = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "未登录" : name
    }
}

extension AccountProfile: Decodable {
    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case username
        case userID = "user_id"
        case createdAt = "created_at"
        case lastSeen = "last_seen"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = Self.value(container.tonicString(.deviceID))
        deviceName = Self.value(container.tonicString(.deviceName))
        username = Self.value(container.tonicString(.username))
        userID = Self.value(container.tonicString(.userID))
        createdAt = container.tonicDate(.createdAt)
        lastSeen = container.tonicDate(.lastSeen)
    }

    private static func value(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// `/api/devices` 里的一个设备。
public struct DeviceInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let username: String?
    public let createdAt: Date?
    public let lastSeen: Date?
    /// 已被吊销（服务端其实会直接删记录，这个字段是给旧数据兜底的）。
    public let revoked: Bool
    /// 是不是当前这台设备。
    public let current: Bool
    /// 没有账户的「孤儿设备」，只能清掉不能使用。
    public let blocked: Bool

    public init(
        id: String,
        name: String = "",
        username: String? = nil,
        createdAt: Date? = nil,
        lastSeen: Date? = nil,
        revoked: Bool = false,
        current: Bool = false,
        blocked: Bool = false
    ) {
        self.id = id
        self.name = name
        self.username = username
        self.createdAt = createdAt
        self.lastSeen = lastSeen
        self.revoked = revoked
        self.current = current
        self.blocked = blocked
    }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名设备" : trimmed
    }
}

extension DeviceInfo: Decodable {
    enum CodingKeys: String, CodingKey {
        case id
        case name
        case username
        case createdAt = "created_at"
        case lastSeen = "last_seen"
        case revoked
        case current
        case blocked
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.tonicString(.id)
        name = container.tonicString(.name)
        let rawUsername = container.tonicString(.username)
        username = rawUsername.isEmpty ? nil : rawUsername
        createdAt = container.tonicDate(.createdAt)
        lastSeen = container.tonicDate(.lastSeen)
        revoked = container.tonicBool(.revoked)
        current = container.tonicBool(.current)
        blocked = container.tonicBool(.blocked)
    }
}

/// `/api/devices` 的外层结构。
struct DeviceListPayload: Decodable {
    let total: Int
    let items: [DeviceInfo]

    enum CodingKeys: String, CodingKey {
        case total
        case items
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = container.tonicInt(.total)
        items = (try? container.decodeIfPresent([DeviceInfo].self, forKey: .items)) ?? []
    }
}
