import Foundation

public enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
}

/// 进程内共享的 `URLSession`。
///
/// 每 `new` 一个 `URLSession` 都会带走一份独立的连接池和磁盘缓存，
/// 而 `APIClient` 会因为服务器地址 / API Key 变化被反复重建，所以会话必须共享。
public enum URLSessionProvider {
    public static let shared: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        // 搜索要走多个音源并行请求，服务端自己就会花十几秒，客户端得给足时间。
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.httpMaximumConnectionsPerHost = 6
        #if os(iOS)
        // Wi-Fi 与蜂窝 IPv6 切换时平滑交接，避免弱网切换瞬间请求全部挂死
        configuration.multipathServiceType = .handover
        #endif
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["User-Agent": AppInfo.userAgent]
        return URLSession(configuration: configuration)
    }()

    /// 整首缓存下载专用会话。
    ///
    /// 不能复用 `shared`：那个 `timeoutIntervalForResource = 120` 是给接口留的，
    /// 慢网下一首 30MB 的歌根本下不完 120 秒，缓存就会「明明听了却没存上」。
    public static let download: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30 * 60
        // 缓存是顺手的事，不该排队等网：断网时挂着的话，恢复后会把之前切走的歌一口气全下一遍，
        // 和正在放的那首抢带宽。没网就直接放弃，下次再听这首时会重新存。
        configuration.waitsForConnectivity = false
        // 尊重系统的「低数据模式」：这条通道是和播放并行的第二份流量，省流量时不该开。
        configuration.allowsConstrainedNetworkAccess = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["User-Agent": AppInfo.userAgent]
        return URLSession(configuration: configuration)
    }()
}

/// 一层薄薄的 URLSession 封装：拼 URL、带 `X-API-Key`、把错误统一成 `APIError`。
///
/// 为什么不用第三方网络库：后端就是 FastAPI + 纯 JSON，`URLSession` 的 async/await
/// 已经够用，少一个依赖就少一处升级风险。
public struct APIClient: Sendable {
    public let baseURL: URL
    /// 设备专属 key，随每个请求发 `X-API-Key`。未配对时为 nil。
    public let apiKey: String?

    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(baseURL: URL, apiKey: String? = nil, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session ?? URLSessionProvider.shared
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    // MARK: - 公开请求

    public func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let data = try await send(.get, path: path, query: query, body: nil)
        return try decode(data)
    }

    public func getData(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        try await send(.get, path: path, query: query, body: nil)
    }

    public func post<T: Decodable>(_ path: String, body: some Encodable) async throws -> T {
        let data = try await send(.post, path: path, query: [], body: try encode(body))
        return try decode(data)
    }

    public func postIgnoringResponse(_ path: String, body: some Encodable) async throws {
        _ = try await send(.post, path: path, query: [], body: try encode(body))
    }

    public func put<T: Decodable>(_ path: String, body: some Encodable) async throws -> T {
        let data = try await send(.put, path: path, query: [], body: try encode(body))
        return try decode(data)
    }

    public func putIgnoringResponse(_ path: String, body: some Encodable) async throws {
        _ = try await send(.put, path: path, query: [], body: try encode(body))
    }

    /// 无请求体的 POST（比如 `/api/cache/{id}` 这种「触发一下」的接口）。
    public func post(_ path: String) async throws {
        _ = try await send(.post, path: path, query: [], body: nil)
    }

    /// HEAD，只拿状态码。404 / 409 在这里都是**正常答案**，所以不抛错，出错返回 nil。
    public func headStatus(_ path: String) async -> Int? {
        guard let url = try? makeURL(path: path, query: []) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        if url.scheme?.lowercased() == "https" {
            request.assumesHTTP3Capable = true
        }
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        }
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return http.statusCode
    }

    public func delete<T: Decodable>(_ path: String) async throws -> T {
        let data = try await send(.delete, path: path, query: [], body: nil)
        return try decode(data)
    }

    public func deleteIgnoringResponse(_ path: String) async throws {
        _ = try await send(.delete, path: path, query: [], body: nil)
    }

    // MARK: - 内部实现

    private func send(_ method: HTTPMethod, path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        let url = try makeURL(path: path, query: query)
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        // 直接尝试 HTTP/3 (QUIC) 建连：在 IPv6 弱网下省去一次 HTTP/2 Alt-Svc 往返，首包延迟大幅下降
        if url.scheme?.lowercased() == "https" {
            request.assumesHTTP3Capable = true
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw APIError.cancelled
        } catch is CancellationError {
            throw APIError.cancelled
        } catch {
            // 只记路径：query 里可能有搜索词等隐私内容，不能 public 写进系统日志
            Log.network.error("请求失败 \(request.url?.path ?? "", privacy: .public)：\(error.localizedDescription, privacy: .public)")
            throw APIError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.transport("服务端没有返回 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let error = mapError(status: http.statusCode, data: data, response: http)
            Log.network.error("HTTP \(http.statusCode) \(request.url?.path ?? "", privacy: .public)：\(error.localizedDescription, privacy: .public)")
            throw error
        }
        return data
    }

    /// 拼 URL。
    ///
    /// 注意用 `components.path` 而不是 `appendingPathComponent`：
    /// 歌曲 id 形如 `kuwo:1234`，甚至可能带 `/`（后端路由是 `{item_id:path}`），
    /// 交给 `URLComponents` 去决定哪些字符需要转义，比自己手拼安全。
    private func makeURL(path: String, query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw APIError.invalidBaseURL
        }
        var fullPath = components.path
        if fullPath.hasSuffix("/") {
            fullPath.removeLast()
        }
        if path.hasPrefix("/") {
            fullPath += path
        } else {
            fullPath += "/" + path
        }
        components.path = fullPath
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else { throw APIError.invalidBaseURL }
        return url
    }

    private func mapError(status: Int, data: Data, response: HTTPURLResponse) -> APIError {
        let message = Self.serverMessage(from: data)
        switch status {
        case 401:
            return .unauthorized
        case 404:
            return .notFound(message ?? "")
        case 409:
            return .conflict(message ?? "请求冲突，请重试")
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) } ?? 0
            return .rateLimited(retryAfter: retryAfter)
        default:
            return .server(status: status, message: message ?? "")
        }
    }

    /// FastAPI 的错误体是 `{"detail": "..."}`；校验失败时 `detail` 是数组，那就当没有。
    private static func serverMessage(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        guard let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data) else { return nil }
        let text = envelope.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        guard !data.isEmpty else { throw APIError.decoding("响应为空") }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    private func encode(_ value: some Encodable) throws -> Data {
        do {
            return try encoder.encode(value)
        } catch {
            throw APIError.decoding("请求体编码失败：\(error.localizedDescription)")
        }
    }
}

private struct ErrorEnvelope: Decodable {
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case detail
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        detail = try? container.decodeIfPresent(String.self, forKey: .detail)
    }
}
