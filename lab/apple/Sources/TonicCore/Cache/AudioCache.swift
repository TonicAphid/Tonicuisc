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
    /// 若传了歌曲时长（>= 45s），还会自动剔除 < 300KB 的异常短文件（如酷我 6 秒「登录状态已过期」提示音）。
    public func file(for songID: String, ext: String, expectedDuration: Int = 0) -> URL? {
        var candidates: [String] = ext.isEmpty ? [] : [ext]
        candidates.append(contentsOf: Self.knownExtensions)
        candidates.append("")  // 没有扩展名的旧文件

        for candidate in candidates {
            if let url = validFile(songID: songID, ext: candidate, expectedDuration: expectedDuration) {
                return url
            }
        }
        return nil
    }

    /// 单个候选：够大才算命中，空文件 / 半截文件 / 6 秒短提示音顺手删掉（不然会「命中」却放不出正歌）。
    private func validFile(songID: String, ext: String, expectedDuration: Int = 0) -> URL? {
        let url = fileURL(songID: songID, ext: ext)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let minBytes = expectedDuration >= 45 ? max(300 * 1024, min(expectedDuration * 4000, 600 * 1024)) : 64 * 1024
        guard size >= minBytes else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    /// 删掉这首歌所有扩展名下的文件。
    ///
    /// 本机文件放不出来（半截 / 损坏）时由播放器调用：不删的话下次还会先命中它，
    /// 永远卡在「准备中」，只能用户手动清缓存。
    public func remove(songID: String) {
        for ext in Self.knownExtensions + [""] {
            try? FileManager.default.removeItem(at: fileURL(songID: songID, ext: ext))
        }
        var index = loadMetadataIndex()
        if index.removeValue(forKey: songID) != nil {
            saveMetadataIndex(index)
        }
    }

    /// 记录歌曲元信息到本地索引，供「已缓存」离线歌单展示与断网直播。
    public func recordMetadata(_ song: Song) {
        var index = loadMetadataIndex()
        if index[song.id] == song { return }
        index[song.id] = song
        saveMetadataIndex(index)
    }

    /// 列出本机磁盘上真实存在有效音频文件的已缓存歌曲（按最近使用倒序）。
    public func cachedSongs() -> [Song] {
        let index = loadMetadataIndex()
        var entries: [(date: Date, song: Song)] = []
        entries.reserveCapacity(index.count)
        for song in index.values {
            if let url = existingFileURL(for: song.id, ext: song.ext, expectedDuration: song.durationSeconds) {
                entries.append((modifiedAt(url), song))
            }
        }
        entries.sort { $0.date > $1.date }
        return entries.map(\.song)
    }

    private func existingFileURL(for songID: String, ext: String, expectedDuration: Int) -> URL? {
        var candidates: [String] = ext.isEmpty ? [] : [ext]
        candidates.append(contentsOf: Self.knownExtensions)
        candidates.append("")
        let minBytes = expectedDuration >= 45 ? max(300 * 1024, min(expectedDuration * 4000, 600 * 1024)) : 64 * 1024
        for candidate in candidates {
            let url = fileURL(songID: songID, ext: candidate)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if fileSize >= minBytes {
                return url
            }
        }
        return nil
    }

    private var metadataIndexURL: URL {
        directory.appending(path: ".metadata_index.json")
    }

    private func loadMetadataIndex() -> [String: Song] {
        guard let data = try? Data(contentsOf: metadataIndexURL),
              let decoded = try? JSONDecoder().decode([String: Song].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveMetadataIndex(_ index: [String: Song]) {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: metadataIndexURL, options: .atomic)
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
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                try? FileManager.default.removeItem(at: temp)
                return
            }
            // 响应带了压缩编码时 Content-Length 对不上解压后的大小，这种情况不比
            let expected: Int64? = http.value(forHTTPHeaderField: "Content-Encoding") == nil
                ? http.expectedContentLength
                : nil
            _ = commit(temp: temp, songID: songID, fallbackExt: guessed, mime: http.mimeType, expectedLength: expected)
        } catch {
            Log.network.info("缓存下载失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 把下载好的临时文件校验后收进缓存。返回是否真的存下了。
    ///
    /// 两条路径共用：`download`（整首单独下）和 `StreamingCacheLoader`（边播边存，播放器和缓存共用一条下载）。
    /// 校验不过的临时文件一律删掉，不留垃圾。
    @discardableResult
    public func commit(temp: URL, songID: String, fallbackExt: String, mime: String?, expectedLength: Int64?) -> Bool {
        func discard() -> Bool {
            try? FileManager.default.removeItem(at: temp)
            return false
        }

        // 已经存过（不管当时用的是哪种扩展名）就别再存第二份
        if file(for: songID, ext: fallbackExt) != nil { return discard() }

        // 音源偶尔会 200 返回一张错误页（html / json），别把它当音频存下来
        if let mime, Self.isNonAudio(mime) { return discard() }
        if Self.looksLikeTextPayload(temp) { return discard() }

        // 完整性：连接中途被掐断但没报错时，会得到一份比声明短的文件。
        // 存下来的话，之后每次都从这份半截文件播，表现是「歌放到一半就跳下一首」。
        let received = size(of: temp)
        if let expectedLength, expectedLength > 0, received != expectedLength {
            Log.network.info("缓存不完整：\(received) / \(expectedLength) 字节，丢弃")
            return discard()
        }
        guard received > 64 * 1024 else { return discard() }

        // 以响应里的 Content-Type 为准：服务端缓存地址（`/api/cache/{id}`）没有扩展名，
        // 只看 `Song.ext` 会把 flac 存成 .mp3，放是能放，但下次查 / 系统识别都别扭。
        let ext = Self.extFromMime(mime)
            ?? (Self.knownExtensions.contains(fallbackExt.lowercased()) ? fallbackExt.lowercased() : "mp3")
        let target = fileURL(songID: songID, ext: ext)

        do {
            // 系统在存储紧张时会清 Caches，目录可能已经没了；只在 init 里建一次的话，
            // 之后每次 move 都失败，缓存悄悄就废了，直到下次启动。
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: target)
            }
        } catch {
            Log.network.info("缓存落盘失败：\(error.localizedDescription, privacy: .public)")
            return discard()
        }
        evictIfNeeded()
        return true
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
        try? FileManager.default.removeItem(at: metadataIndexURL)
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
        var evictedIDs: Set<String> = []
        for url in files where total > limitBytes {
            let bytes = size(of: url)
            if (try? FileManager.default.removeItem(at: url)) != nil {
                total -= bytes
                evictedIDs.insert(url.deletingPathExtension().lastPathComponent)
            }
        }
        if !evictedIDs.isEmpty {
            var index = loadMetadataIndex()
            let before = index.count
            for id in evictedIDs {
                index.removeValue(forKey: id)
            }
            if index.count != before {
                saveMetadataIndex(index)
            }
        }
    }

    /// 明显不是音频的 Content-Type。
    static func isNonAudio(_ mime: String) -> Bool {
        let lower = mime.lowercased()
        return lower.hasPrefix("text/")
            || lower.hasPrefix("image/")
            || lower == "application/json"
            || lower == "application/xml"
            || lower == "application/xhtml+xml"
    }

    /// 文件开头是 `<`（html / xml）或 `{`（json）：音频文件不会以这两个字节开头，
    /// 对付「Content-Type 写成 octet-stream、内容却是错误页」的音源。
    static func looksLikeTextPayload(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let first = (try? handle.read(upToCount: 1))?.first else { return false }
        return first == 0x3C || first == 0x7B
    }

    /// Content-Type → 扩展名。认不出来就交回给调用方猜。
    static func extFromMime(_ mime: String?) -> String? {
        guard let mime = mime?.lowercased() else { return nil }
        switch mime {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/aac", "audio/x-aac", "audio/aacp": return "aac"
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
        // song id 形如 `kuwo:1234`，冒号在文件系统里不安全，统一换成下划线。
        // id 来自服务端 / 音源，不能信任：
        // - 其它非常规字符（`/`、空格…）也换成下划线，但这会让不同 id 撞名，所以这种情况追加 id 的稳定哈希；
        // - `.` 开头（`.`、`..`、隐藏文件）一律加 `_` 前缀，杜绝指向上级目录。
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let colonFixed = songID.replacingOccurrences(of: ":", with: "_")
        var safe = colonFixed
            .components(separatedBy: allowed.inverted)
            .joined(separator: "_")
        if safe != colonFixed {
            safe += "-" + Self.stableHash(songID)
        }
        if safe.isEmpty || safe.hasPrefix(".") {
            safe = "_" + safe
        }
        let name = ext.isEmpty ? safe : "\(safe).\(ext)"
        return directory.appending(path: name)
    }

    /// FNV-1a 64 位，十六进制。`String.hashValue` 每次启动都变，不能拿来做文件名。
    private static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
