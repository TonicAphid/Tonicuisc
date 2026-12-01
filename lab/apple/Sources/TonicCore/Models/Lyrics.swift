import Foundation

/// 逐字歌词里的一个字（也可能是标点 / 空格）。
public struct LyricWord: Sendable, Hashable, Decodable {
    /// 毫秒，与后端 `lyrics/models.py` 一致。
    public let start: Int
    public let end: Int
    public let text: String
    public let roman: String

    public init(start: Int, end: Int, text: String, roman: String = "") {
        self.start = start
        self.end = end
        self.text = text
        self.roman = roman
    }

    enum CodingKeys: String, CodingKey {
        case start = "s"
        case end = "e"
        case text = "t"
        case roman = "r"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = container.tonicInt(.start)
        end = container.tonicInt(.end)
        text = container.tonicString(.text)
        roman = container.tonicString(.roman)
    }

    public var startTime: TimeInterval { Double(start) / 1000 }
    public var endTime: TimeInterval { Double(end) / 1000 }
}

/// 一行歌词：整行时间轴 + 逐字时间轴 + 翻译 / 罗马音。
public struct LyricLine: Sendable, Hashable, Identifiable, Decodable {
    public let start: Int
    public let end: Int
    public let text: String
    public let words: [LyricWord]
    public let translation: String
    public let roman: String

    public init(start: Int, end: Int, text: String, words: [LyricWord] = [], translation: String = "", roman: String = "") {
        self.start = start
        self.end = end
        self.text = text
        self.words = words
        self.translation = translation
        self.roman = roman
    }

    public var id: Int { start }
    public var startTime: TimeInterval { Double(start) / 1000 }
    public var endTime: TimeInterval { Double(end) / 1000 }

    enum CodingKeys: String, CodingKey {
        case start
        case end
        case text
        case words
        case translation
        case roman
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = container.tonicInt(.start)
        end = container.tonicInt(.end)
        text = container.tonicString(.text)
        words = (try? container.decodeIfPresent([LyricWord].self, forKey: .words)) ?? []
        translation = container.tonicString(.translation)
        roman = container.tonicString(.roman)
    }
}

/// `/api/lyric?format=enhanced` 的返回。
///
/// 服务端是「有结论才返回」的：还没抓完时 `ready == false`，
/// 客户端过两秒再问（和封面补齐同一套语义）。
public struct EnhancedLyrics: Sendable, Equatable, Decodable {
    public let format: String
    public let ready: Bool
    public let provider: String
    public let offsetMS: Int
    public let lines: [LyricLine]

    public init(format: String = "enhanced", ready: Bool = false, provider: String = "", offsetMS: Int = 0, lines: [LyricLine] = []) {
        self.format = format
        self.ready = ready
        self.provider = provider
        self.offsetMS = offsetMS
        self.lines = lines
    }

    public static let notReady = EnhancedLyrics()

    /// 整首歌的歌词偏移（秒），用来对齐人声。
    public var offset: TimeInterval { Double(offsetMS) / 1000 }

    enum CodingKeys: String, CodingKey {
        case format
        case ready
        case provider
        case lines
        case offsetMS = "offset_ms"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = container.tonicString(.format)
        ready = container.tonicBool(.ready)
        provider = container.tonicString(.provider)
        offsetMS = container.tonicInt(.offsetMS)
        lines = (try? container.decodeIfPresent([LyricLine].self, forKey: .lines)) ?? []
    }
}
