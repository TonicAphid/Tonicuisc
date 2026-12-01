import Foundation

/// 网络层统一错误。
///
/// 后端所有错误都是 FastAPI 的 `{"detail": "..."}`，`detail` 本身就是给用户看的中文，
/// 所以这里尽量把它原样带到 `errorDescription`，不要再包一层「请求失败」。
public enum APIError: LocalizedError, Equatable, Sendable {
    /// 服务器地址填错了（`ServerAddress.normalize` 都过不了）。
    case invalidBaseURL
    /// 连不上 / 断网 / 超时。
    case transport(String)
    /// 401：API Key 失效或被吊销，需要重新配对。
    case unauthorized
    case notFound(String)
    case conflict(String)
    /// 429：带 `Retry-After`，UI 可以提示「x 秒后再试」。
    case rateLimited(retryAfter: TimeInterval)
    case server(status: Int, message: String)
    /// 返回的 JSON 和模型对不上。
    case decoding(String)
    /// 主动取消（切页面、重新搜索），不该弹错误提示。
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "服务器地址无效，请检查是否包含 http:// 或 https://"
        case .transport(let message):
            return "连不上服务器：\(message)"
        case .unauthorized:
            return "登录已失效，请重新配对设备"
        case .notFound(let message):
            return message.isEmpty ? "内容不存在或已过期" : message
        case .conflict(let message):
            return message
        case .rateLimited(let retryAfter):
            let seconds = Int(retryAfter.rounded(.up))
            return seconds > 0 ? "操作太频繁，请 \(seconds) 秒后再试" : "操作太频繁，请稍后再试"
        case .server(let status, let message):
            return message.isEmpty ? "服务端出错（HTTP \(status)）" : message
        case .decoding(let message):
            return "服务端返回的数据无法解析：\(message)"
        case .cancelled:
            return "已取消"
        }
    }

    /// 值不值得让用户点「重试」。401 不值得——得先重新登录。
    public var isRetryable: Bool {
        switch self {
        case .transport, .server, .rateLimited:
            return true
        case .invalidBaseURL, .unauthorized, .notFound, .conflict, .decoding, .cancelled:
            return false
        }
    }
}
