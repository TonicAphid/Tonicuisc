import Foundation

/// 容错解码。
///
/// 后端是 Python，同一个字段在不同接口里可能是 `"03:45"` 也可能缺省，
/// `duration_s` 有时是 int 有时是字符串。与其让整页因为一个字段类型不符而空白，
/// 不如「取不到就给默认值」——这也是 Flutter 端 `Song.fromJson` 的做法，两端行为一致。
extension KeyedDecodingContainer {
    func tonicString(_ key: Key) -> String {
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return String(value) }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return Self.trim(value) }
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value ? "true" : "false" }
        return ""
    }

    func tonicInt(_ key: Key) -> Int {
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return Int(value) }
        if let value = try? decodeIfPresent(String.self, forKey: key) { return Int(value) ?? 0 }
        return 0
    }

    func tonicDouble(_ key: Key) -> Double {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return Double(value) }
        if let value = try? decodeIfPresent(String.self, forKey: key) { return Double(value) ?? 0 }
        return 0
    }

    func tonicBool(_ key: Key) -> Bool {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return ["1", "true", "True", "yes", "on"].contains(value)
        }
        return false
    }

    /// 空字符串一律当「没有」：后端会用 `clean()` 把缺失字段变成 `""`。
    func tonicURL(_ key: Key) -> URL? {
        let raw = tonicString(key).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        guard let url = URL(string: raw), url.scheme != nil else { return nil }
        return url
    }

    /// Redis 里存的是 `time.time()` 的浮点秒，老数据里也可能是字符串。
    func tonicDate(_ key: Key) -> Date? {
        if let seconds = try? decodeIfPresent(Double.self, forKey: key) {
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            if let seconds = Double(text) { return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil }
            return ISO8601DateFormatter().date(from: text)
        }
        return nil
    }

    private static func trim(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if value == value.rounded() { return String(Int(value)) }
        return String(value)
    }
}
