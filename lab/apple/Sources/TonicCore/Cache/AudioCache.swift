import Foundation

/// 音频磁盘缓存。
///
/// 播放方式没变：仍然是 AVPlayer 直接播网络流，拉一段听一段（边下边播）。
/// 缓存只在旁边捡一份——同一首歌拉完就落盘，下次直接从文件播，
/// 弱网、断网、来回拖进度都稳。
///
/// 为什么不用 `AVAssetResourceLoaderDelegate` 自己接管 Range：那要手算字节区间、
/// 还要跟 seek 抢顺序，写错一点拖动就废了。让系统照常流式播、缓存旁路写，
/// 两边互不干扰，出错也不会把播放带崩。
public actor AudioCache {
    public struct Stats: Sendable, Equatable {
        public var count: Int
        public var bytes: Int64

        public init(count: Int = 0, bytes: Int64 = 0) {
            self.count = count
            self.bytes = bytes
        }

        public var megabytes: Double {
            Double(bytes) / 1024 / 1024
        }
    }

    private let directory: URL
    private var limitBytes: Int64
    /// 正在下载的歌，避免同一首重复拉。
    private var running: Set<String> = []

    public init(directory: URL, limitBytes: Int64) {
        self.directory = directory
        self.limitBytes = max(limitBytes, 0)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// `Caches/AudioCache`：系统在存储紧张时会自己回收，正好符合缓存的定位。
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: "AudioCache", directoryHint: .isDirectory)
    }

    public func setLimit(bytes: Int64) {
        limitBytes = max(bytes, 0)
        evictIfNeeded()
    }

    /// 音源常见的扩展名。存的时候用哪一种是看当时拿到的地址，
    /// 下次播放时 `Song.ext` 未必一样（有时为空），所以查的时候要挨个试。
    public static let knownExtensions = ["mp3", "m4a", "flac", "aac", "wav", "ogg"]

    /// 命中就返回本地文件。顺手刷一下 mtime，淘汰时按最久没用过的先删。
    public func file(for songID: String, ext: String) -> URL? {
        var candidates: [String] = ext.isEmpty ? [] : [ext]
        candidates.append(contentsOf: Self.knownExtensions)
        candidates.append("")  // 没有扩展名的旧文件

        for candidate in candidates {
            if let url = validFile(songID: songID, ext: candidate) {
                return url
            }
        }
        return nil
    }

    /// 单个候选：够大才算命中，空文件 / 半截文件顺手删掉（不然会「命中」却放不出声）。
    private func validFile(songID: String, ext: String) -> URL? {
        let url = fileURL(songID: songID, ext: ext)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 64 * 1024 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    /// 后台把整首拉下来。已经有文件 / 正在下载就跳过。
    public func download(songID: String, ext: String, from url: URL, headers: [String: String]) async {
        // 已经存过（不管当时用的是哪种扩展名）就别再拉一份，否则一首歌会存两遍
        guard file(for: songID, ext: ext) == nil, !running.contains(songID) else { return }

        let guessed = Self.resolveExtension(ext, from: url)
        running.insert(songID)
        defer { running.remove(songID) }

        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        do {
            let (temp, response) = try await URLSessionProvider.download.download(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            // 音源偶尔会 200 返回一张错误页，别把它当音频存下来
            if let mime = http.mimeType, mime.hasPrefix("text/") { return }
            // 以响应里的 Content-Type 为准：服务端缓存地址（`/api/cache/{id}`）没有扩展名，
            // 只看 `Song.ext` 会把 flac 存成 .mp3，放是能放，但下次查 / 系统识别都别扭。
            let target = fileURL(songID: songID, ext: Self.extFromMime(http.mimeType) ?? guessed)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temp, to: target)
            evictIfNeeded()
        } catch {
            Log.network.info("缓存下载失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    public func stats() -> Stats {
        let files = contents()
        var total: Int64 = 0
        for url in files {
            total += size(of: url)
        }
        return Stats(count: files.count, bytes: total)
    }

    public func clear() {
        for url in contents() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - 内部

    private func contents() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    private func size(of url: URL) -> Int64 {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return Int64(bytes)
    }

    private func modifiedAt(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    private func evictIfNeeded() {
        guard limitBytes > 0 else { return }
        var files = contents()
        var total = files.reduce(Int64(0)) { $0 + size(of: $1) }
        guard total > limitBytes else { return }

        files.sort { modifiedAt($0) < modifiedAt($1) }
        for url in files where total > limitBytes {
            let bytes = size(of: url)
            if (try? FileManager.default.removeItem(at: url)) != nil {
                total -= bytes
            }
        }
    }

    /// Content-Type → 扩展名。认不出来就交回给调用方猜。
    private static func extFromMime(_ mime: String?) -> String? {
        guard let mime = mime?.lowercased() else { return nil }
        switch mime {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/aac": return "aac"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/ogg": return "ogg"
        default: return nil
        }
    }

    /// 存盘用哪种扩展名：优先接口给的，其次看地址本身的结尾，都不认识就按 mp3。
    private static func resolveExtension(_ ext: String, from url: URL) -> String {
        let given = ext.lowercased()
        if knownExtensions.contains(given) { return given }
        let fromPath = url.pathExtension.lowercased()
        if knownExtensions.contains(fromPath) { return fromPath }
        return "mp3"
    }

    private func fileURL(songID: String, ext: String) -> URL {
        // song id 形如 `kuwo:1234`，冒号在文件系统里不安全，统一换成下划线
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let safe = songID
            .components(separatedBy: allowed.inverted)
            .joined(separator: "_")
        let name = ext.isEmpty ? safe : "\(safe).\(ext)"
        return directory.appending(path: name)
    }
}
