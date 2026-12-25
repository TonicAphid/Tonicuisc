import Foundation

/// 歌词内存 + 磁盘缓存。
///
/// 与 `AudioCache` 配套：音频落盘后，歌词也一起留在 `Caches/LyricsCache/`，
/// 切歌回来或重启 App 时直接秒开，不再重复请求 `/api/lyric/{id}`，离线听本地缓存歌曲也能看词。
public actor LyricsCache {
    public static let shared = LyricsCache(directory: defaultDirectory())

    private let directory: URL
    private let maxMemoryEntries: Int
    private let maxDiskEntries: Int
    private var memory: [String: EnhancedLyrics] = [:]
    private var memoryOrder: [String] = []

    public init(directory: URL, maxMemoryEntries: Int = 64, maxDiskEntries: Int = 1000) {
        self.directory = directory
        self.maxMemoryEntries = max(maxMemoryEntries, 1)
        self.maxDiskEntries = max(maxDiskEntries, 1)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// `Caches/LyricsCache`：系统在存储紧张时可自动回收。
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: "LyricsCache", directoryHint: .isDirectory)
    }

    /// 先查内存再查磁盘；命中磁盘时顺手刷 mtime 并回填内存。
    public func load(for songID: String) -> EnhancedLyrics? {
        if let hit = memory[songID] {
            touchMemory(songID)
            return hit
        }
        let url = fileURL(songID: songID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(EnhancedLyrics.self, from: data)
            guard decoded.ready, !decoded.lines.isEmpty else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            // 刷新 mtime，按 LRU 淘汰时保留常听的歌
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            rememberInMemory(decoded, for: songID)
            return decoded
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// 只缓存有实际内容且已就绪的歌词，不把 `ready == false` 或空歌词落盘。
    public func save(_ lyrics: EnhancedLyrics, for songID: String) {
        guard lyrics.ready, !lyrics.lines.isEmpty else { return }
        rememberInMemory(lyrics, for: songID)
        let url = fileURL(songID: songID)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(lyrics)
            try data.write(to: url, options: .atomic)
            evictDiskIfNeeded()
        } catch {
            // 磁盘写入失败不影响当次展示
        }
    }

    public func clear() {
        memory.removeAll()
        memoryOrder.removeAll()
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // MARK: - 内部实现

    private func rememberInMemory(_ lyrics: EnhancedLyrics, for songID: String) {
        memory[songID] = lyrics
        touchMemory(songID)
        while memoryOrder.count > maxMemoryEntries {
            let oldest = memoryOrder.removeFirst()
            memory.removeValue(forKey: oldest)
        }
    }

    private func touchMemory(_ songID: String) {
        if let idx = memoryOrder.firstIndex(of: songID) {
            memoryOrder.remove(at: idx)
        }
        memoryOrder.append(songID)
    }

    private func evictDiskIfNeeded() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ), urls.count > maxDiskEntries else {
            return
        }
        let sorted = urls.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        for victim in sorted.prefix(urls.count - maxDiskEntries) {
            try? FileManager.default.removeItem(at: victim)
        }
    }

    private func fileURL(songID: String) -> URL {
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
        return directory.appending(path: "\(safe).json")
    }

    private static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
