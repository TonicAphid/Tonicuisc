import CryptoKit
import SwiftUI
import TonicCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 封面图缓存：内存 + 磁盘两级。
///
/// 之前每个 cell 都用 `AsyncImage`：它只认 URLCache 里的 HTTP 缓存，而服务端封面
/// 经常没有 `Cache-Control`，于是就变成「每次滚动都重新请求一遍」。
///
/// 只有内存缓存也不够：App 重进、被系统回收后又是一片空白，于是每次都要重下。
/// 所以这里再落一层磁盘（`Caches/Covers`），解码后的图按「域名 + 路径」存，
/// 封面地址后面挂签名参数时也能命中。
@MainActor
enum CoverImages {
    private final class Entry {
        let image: Image
        init(_ image: Image) { self.image = image }
    }

    private static let cache: NSCache<NSURL, Entry> = {
        let cache = NSCache<NSURL, Entry>()
        cache.countLimit = 300
        return cache
    }()

    static func cached(_ url: URL?) -> Image? {
        guard let url else { return nil }
        return cache.object(forKey: url as NSURL)?.image
    }

    static func image(for url: URL) async -> Image? {
        if let hit = cached(url) { return hit }

        // 磁盘命中就不用联网了
        if let data = await Disk.shared.data(for: url), let image = decode(data) {
            cache.setObject(Entry(image), forKey: url as NSURL)
            return image
        }

        guard let (data, _) = try? await URLSessionProvider.shared.data(from: url) else { return nil }
        guard let image = decode(data) else { return nil }
        cache.setObject(Entry(image), forKey: url as NSURL)
        await Disk.shared.store(data, for: url)
        return image
    }

    /// 清空磁盘缓存（设置页「清除缓存」用得上）。
    static func clearDisk() async {
        await Disk.shared.clear()
    }

    // MARK: - 磁盘

    private actor Disk {
        static let shared = Disk()

        private let directory: URL
        /// 最多留多少个文件，超了按最久没用过的删。
        private let limit = 400

        init() {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            directory = base.appending(path: "Covers", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func data(for url: URL) -> Data? {
            let file = fileURL(for: url)
            guard let data = try? Data(contentsOf: file) else { return nil }
            // 命中就刷 mtime：淘汰按最久没看过的先删
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return data
        }

        func store(_ data: Data, for url: URL) {
            guard !data.isEmpty else { return }
            try? data.write(to: fileURL(for: url), options: .atomic)
            trimIfNeeded()
        }

        func clear() {
            for url in contents() {
                try? FileManager.default.removeItem(at: url)
            }
        }

        /// 键用「域名 + 路径」：封面地址常带 `?sign=...`，带上 query 就永远算新图，
        /// 磁盘缓存等于白存。
        private func fileURL(for url: URL) -> URL {
            var key = url.path
            if let host = url.host { key = host + key }
            let digest = SHA256.hash(data: Data(key.utf8))
            let name = digest.map { String(format: "%02x", $0) }.joined()
            return directory.appending(path: name)
        }

        private func contents() -> [URL] {
            (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
        }

        private func trimIfNeeded() {
            var files = contents()
            guard files.count > limit else { return }
            func modified(_ url: URL) -> Date {
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    ?? .distantPast
            }
            files.sort { modified($0) < modified($1) }
            for url in files.prefix(files.count - limit) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func decode(_ data: Data) -> Image? {
        #if os(macOS)
        guard let decoded = NSImage(data: data) else { return nil }
        return Image(nsImage: decoded)
        #else
        guard let decoded = UIImage(data: data) else { return nil }
        return Image(uiImage: decoded)
        #endif
    }
}
