import Foundation

/// 设备码登录的状态机取值，对应后端 `auth/device_flow.py`。
public enum DeviceFlowStatus: String, Sendable {
    case pending
    case approved
    case denied
    case expired
    case claimed
    /// 服务端将来加了新状态：当作过期处理，不要崩。
    case unknown
}

/// App 发起登录时提交给 `/api/device/start` 的内容。
public struct DeviceHandshake: Sendable, Equatable {
    /// 显示给用户输入的码，形如 `A1B1-C1D1`。
    public let userCode: String
    /// 只有本机知道的轮询密钥，**永远不要显示在界面上**。
    public let pollSecret: String
    public let name: String
    /// 本机已有的设备 ID：重新配对时带上，服务端会就地复用记录，不再新开一条。
    public let deviceID: String?

    public init(userCode: String, pollSecret: String, name: String, deviceID: String? = nil) {
        self.userCode = userCode
        self.pollSecret = pollSecret
        self.name = name
        self.deviceID = deviceID
    }
}

/// `/api/device/start` 的返回：给用户看的码 + 有效期 + 批准页路径。
public struct DeviceChallenge: Sendable, Equatable {
    public let userCode: String
    public let pollSecret: String
    public let expiresIn: Int
    public let loginPath: String

    public init(userCode: String, pollSecret: String, expiresIn: Int, loginPath: String = "/login") {
        self.userCode = userCode
        self.pollSecret = pollSecret
        self.expiresIn = expiresIn
        self.loginPath = loginPath
    }

    /// 浏览器里要打开的地址。
    ///
    /// 直接把设备码当 `?code=` 带过去：服务端的 `/login` 收到后会跳过「输入设备码」
    /// 那一步，直接停在账号 / 密码表单上，少让用户在手机和电脑之间抄一遍码。
    public func loginURL(baseURL: URL) -> URL {
        let path = loginPath.hasPrefix("/") ? String(loginPath.dropFirst()) : loginPath
        let base = baseURL.appending(path: path)
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base
        }
        components.queryItems = [URLQueryItem(name: "code", value: userCode)]
        return components.url ?? base
    }

    /// `A1B1-C1D1` → `A1B1 C1D1`，读起来更顺。
    public var displayCode: String {
        userCode.replacingOccurrences(of: "-", with: " ")
    }
}

/// `/api/device/status` 的返回。
public struct DeviceAuthResult: Sendable, Equatable {
    public let status: DeviceFlowStatus
    /// 只有 `approved` 那一次会给，且**只给一次**。
    public let apiKey: String?
    public let deviceID: String?
    public let username: String?

    public init(status: DeviceFlowStatus, apiKey: String? = nil, deviceID: String? = nil, username: String? = nil) {
        self.status = status
        self.apiKey = apiKey
        self.deviceID = deviceID
        self.username = username
    }
}

extension DeviceAuthResult: Decodable {
    enum CodingKeys: String, CodingKey {
        case status
        case apiKey = "api_key"
        case deviceID = "device_id"
        case username
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = container.tonicString(.status)
        status = DeviceFlowStatus(rawValue: raw) ?? .unknown
        let key = container.tonicString(.apiKey)
        apiKey = key.isEmpty ? nil : key
        let device = container.tonicString(.deviceID)
        deviceID = device.isEmpty ? nil : device
        let name = container.tonicString(.username)
        username = name.isEmpty ? nil : name
    }
}

/// `/api/device/start` 的原始结构。
struct DeviceChallengePayload: Decodable {
    let userCode: String
    let expiresIn: Int
    let loginPath: String

    enum CodingKeys: String, CodingKey {
        case userCode = "user_code"
        case expiresIn = "expires_in"
        case loginPath = "login_path"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        userCode = container.tonicString(.userCode)
        expiresIn = container.tonicInt(.expiresIn)
        let path = container.tonicString(.loginPath)
        loginPath = path.isEmpty ? "/login" : path
    }
}

/// 落盘的凭证。iOS 放 Keychain，**不要**放 UserDefaults。
public struct DeviceCredentials: Codable, Sendable, Equatable {
    public let apiKey: String
    public let deviceID: String
    public let username: String?

    public init(apiKey: String, deviceID: String, username: String? = nil) {
        self.apiKey = apiKey
        self.deviceID = deviceID
        self.username = username
    }
}

/// 生成设备码 / 轮询密钥。
///
/// 字符集刻意去掉了容易看错的 `0O1I`——用户是要照着屏幕手动敲到浏览器里的。
public enum DeviceCodeGenerator {
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// 8 位，中间加连字符：`A1B1-C1D1`（后端限制 8~12 位）。
    public static func userCode() -> String {
        var characters: [Character] = []
        for _ in 0..<8 {
            characters.append(alphabet.randomElement() ?? "A")
        }
        let head = String(characters[0..<4])
        let tail = String(characters[4..<8])
        return "\(head)-\(tail)"
    }

    /// 32 字节随机数的十六进制，够长且不含需要转义的字符。
    public static func pollSecret() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}
