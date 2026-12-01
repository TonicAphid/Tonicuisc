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
            text = "http://" + text
        }

        guard var components = URLComponents(string: text) else { return nil }
        if components.scheme == nil { components.scheme = "http" }
        guard let host = components.host, !host.isEmpty else { return nil }
        if components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        components.query = nil
        components.fragment = nil
        return components.url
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
