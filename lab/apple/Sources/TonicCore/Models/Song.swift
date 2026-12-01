import Foundation

/// 搜索结果里的一首歌。
///
/// 字段与后端 `services/song_item.py` 的 item **一一对应**：少解析一个字段，
/// 某个页面就会出现空白（推荐位、歌单、历史都复用同一套结构）。
public struct Song: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let source: String
    public let sourceLabel: String
    public let rootSource: String
    public let name: String
    public let singers: String
    public let album: String
    public let ext: String
    /// 后端已经排好版的时长文本，如 `"03:45"`。
    public let duration: String
    public let durationSeconds: Int
    public let fileSize: String
    public let coverURL: URL?
    public let hasLyric: Bool

    public init(
        id: String,
        source: String = "",
        sourceLabel: String = "",
        rootSource: String = "",
        name: String,
        singers: String = "",
        album: String = "",
        ext: String = "",
        duration: String = "",
        durationSeconds: Int = 0,
        fileSize: String = "",
        coverURL: URL? = nil,
        hasLyric: Bool = false
    ) {
        self.id = id
        self.source = source
        self.sourceLabel = sourceLabel
        self.rootSource = rootSource
        self.name = name
        self.singers = singers
        self.album = album
        self.ext = ext
        self.duration = duration
        self.durationSeconds = durationSeconds
        self.fileSize = fileSize
        self.coverURL = coverURL
        self.hasLyric = hasLyric
    }

    /// 换一张封面（服务端后台把 QQ 封面查好之后，客户端用它原地替换）。
    ///
    /// 值类型不可变，只能整只拷贝一份；`coverURL` 没变时直接返回自己，
    /// 免得列表因为一次无意义的赋值整页重绘。
    public func replacingCover(_ url: URL?) -> Song {
        guard let url, url != coverURL else { return self }
        return Song(
            id: id,
            source: source,
            sourceLabel: sourceLabel,
            rootSource: rootSource,
            name: name,
            singers: singers,
            album: album,
            ext: ext,
            duration: duration,
            durationSeconds: durationSeconds,
            fileSize: fileSize,
            coverURL: url,
            hasLyric: hasLyric
        )
    }

    /// 副标题：`歌手 · 专辑 · 时长`，空字段自动跳过。
    public var subtitle: String {
        [singers, album, duration].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    public var artistLine: String {
        [singers, album].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 下载 / 导出时用的文件名（去掉文件系统非法字符）。
    public var safeFileName: String {
        let base = "\(name) - \(singers)"
        let illegal = CharacterSet(charactersIn: "\\/:*?\"<>|\u{0}")
        let cleaned = base
            .components(separatedBy: illegal)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? id.replacingOccurrences(of: ":", with: "_") : cleaned
    }

    enum CodingKeys: String, CodingKey {
        case id
        case source
        case sourceLabel = "source_label"
        case rootSource = "root_source"
        case name
        case singers
        case album
        case ext
        case duration
        case durationSeconds = "duration_s"
        case fileSize = "file_size"
        case coverURL = "cover_url"
        case hasLyric = "has_lyric"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.tonicString(.id)
        source = container.tonicString(.source)
        sourceLabel = container.tonicString(.sourceLabel)
        rootSource = container.tonicString(.rootSource)
        let rawName = container.tonicString(.name)
        name = rawName.isEmpty ? "未知歌曲" : rawName
        let rawSingers = container.tonicString(.singers)
        singers = rawSingers.isEmpty ? "未知歌手" : rawSingers
        album = container.tonicString(.album)
        ext = container.tonicString(.ext)
        duration = container.tonicString(.duration)
        durationSeconds = container.tonicInt(.durationSeconds)
        fileSize = container.tonicString(.fileSize)
        coverURL = container.tonicURL(.coverURL)
        hasLyric = container.tonicBool(.hasLyric)
    }
}
