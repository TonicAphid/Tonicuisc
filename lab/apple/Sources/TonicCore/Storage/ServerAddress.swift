import Foundation

/// 服务器地址的规范化。
///
/// 用户会输入 `192.168.1.10:8000`、`http://nas:8000/`、甚至带路径的
/// `https://example.com/tonic`，这里统一成 `URL`，非法就返回 nil 让 UI 报错。
public enum ServerAddress {
    public static let defaultAddress = "http://127.0.0.1:8000"

    public static var fallbackURL: URL {
        URL(string: defaultAddress) ?? URL(fileURLWithPath: "/")
    }

    public static func normalize(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard !text.contains(" ") else { return nil }

        let lowered = text.lowercased()
        if !lowered.hasPrefix("http://") && !lowered.hasPrefix("https://") {
            // 没写协议：局域网 / 本机地址默认 http（自建服务常见），公网域名默认 https，
            // 避免 API Key 在公网上明文传输。想用 http 的公网地址请显式写 `http://`。
            text = (isLocalHost(hostPart(of: text)) ? "http://" : "https://") + text
        }

        guard var components = URLComponents(string: text) else { return nil }
        if components.scheme == nil { components.scheme = "https" }
        guard let host = components.host, !host.isEmpty else { return nil }
        if components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// 取出 `host[:port]/path` 里的主机名（不含端口）。
    private static func hostPart(of text: String) -> String {
        var host = text
        if let slash = host.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            host = String(host[..<slash])
        }
        if host.hasPrefix("[") {  // IPv6 字面量
            if let close = host.firstIndex(of: "]") {
                return String(host[host.index(after: host.startIndex)..<close])
            }
            return host
        }
        if let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        return host.lowercased()
    }

    /// 本机 / 局域网主机：localhost、`.local`、无点的主机名、私有 IPv4、IPv6 回环 / ULA / 链路本地。
    static func isLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") { return true }
        if host.contains(":") {
            return host == "::1" || host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80")
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, let a = Int(parts[0]), let b = Int(parts[1]),
           parts.allSatisfy({ Int($0) != nil }) {
            return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b))
                || (a == 169 && b == 254)
        }
        return !host.contains(".")
    }

    /// 给用户看的形式：去掉协议头，省得占地方。
    public static func display(_ url: URL) -> String {
        var text = url.absoluteString
        for prefix in ["http://", "https://"] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
            break
        }
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}
