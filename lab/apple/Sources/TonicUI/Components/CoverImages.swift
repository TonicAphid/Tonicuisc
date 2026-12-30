import CryptoKit
import ImageIO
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

    private final class PaletteEntry {
        let colors: [Color]
        init(_ colors: [Color]) { self.colors = colors }
    }

    private static let paletteCache: NSCache<NSURL, PaletteEntry> = {
        let cache = NSCache<NSURL, PaletteEntry>()
        cache.countLimit = 200
        return cache
    }()

    /// 同 URL 并发去重：AsyncCover / ArtworkAmbientGlow / ArtworkBackdrop 同时请求同一张封面只下一次、解一次。
    private static var inFlight: [URL: Task<Image?, Never>] = [:]

    static func cached(_ url: URL?) -> Image? {
        guard let url else { return nil }
        return cache.object(forKey: url as NSURL)?.image
    }

    static func image(for url: URL) async -> Image? {
        if let hit = cached(url) { return hit }
        if let existing = inFlight[url] {
            return await existing.value
        }

        let task = Task<Image?, Never> {
            // 磁盘命中就不用联网了；解码放到后台线程避免主线程掉帧
            if let data = await Disk.shared.data(for: url) {
                if let decoded = await decodeOffMain(data) {
                    return decoded
                }
            }
            guard let (data, _) = try? await URLSessionProvider.shared.data(from: url) else { return nil }
            guard let decoded = await decodeOffMain(data) else { return nil }
            await Disk.shared.store(data, for: url)
            return decoded
        }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        if let result {
            cache.setObject(Entry(result), forKey: url as NSURL)
        }
        return result
    }

    /// 清空磁盘缓存（设置页「清除缓存」用得上）。
    static func clearDisk() async {
        paletteCache.removeAllObjects()
        await Disk.shared.clear()
    }

    /// 从封面提取 3×3（9 点）流体配色，供播放页 `MeshGradient` 动态背景使用。
    static func palette(for url: URL) async -> [Color]? {
        if let hit = paletteCache.object(forKey: url as NSURL) {
            return hit.colors
        }
        let data: Data?
        if let cached = await Disk.shared.data(for: url) {
            data = cached
        } else if let (fetched, _) = try? await URLSessionProvider.shared.data(from: url) {
            await Disk.shared.store(fetched, for: url)
            data = fetched
        } else {
            data = nil
        }
        guard let data else { return nil }
        let colors = await Task.detached(priority: .userInitiated) {
            Self.extractMeshPalette(from: data)
        }.value
        guard let colors, colors.count == 9 else {
            return nil
        }
        paletteCache.setObject(PaletteEntry(colors), forKey: url as NSURL)
        return colors
    }

    private nonisolated static func extractMeshPalette(from data: Data) -> [Color]? {
        #if os(macOS)
        guard let nsImage = NSImage(data: data),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        #else
        guard let uiImage = UIImage(data: data),
              let cgImage = uiImage.cgImage else {
            return nil
        }
        #endif

        let width = 3
        let height = 3
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var out: [Color] = []
        out.reserveCapacity(9)
        for i in 0..<9 {
            let r = Double(pixels[i * 4]) / 255.0
            let g = Double(pixels[i * 4 + 1]) / 255.0
            let b = Double(pixels[i * 4 + 2]) / 255.0
            // 适度提饱和、压暗上限，避免过白封面盖住白色歌词
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let luma = 0.299 * r + 0.587 * g + 0.114 * b
            let boost = (maxC - minC) > 0.05 ? 1.28 : 1.0
            let clampScale = luma > 0.62 ? (0.62 / luma) : 1.0
            let sr = min(max((luma + (r - luma) * boost) * clampScale, 0.05), 0.78)
            let sg = min(max((luma + (g - luma) * boost) * clampScale, 0.05), 0.78)
            let sb = min(max((luma + (b - luma) * boost) * clampScale, 0.05), 0.78)
            out.append(Color(red: sr, green: sg, blue: sb))
        }
        return out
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

    private static func decodeOffMain(_ data: Data) async -> Image? {
        let cgImage: CGImage? = await Task.detached(priority: .userInitiated) {
            Self.decodeCGImage(data)
        }.value
        guard let cgImage else { return nil }
        return Image(decorative: cgImage, scale: 1.0)
    }

    private nonisolated static func decodeCGImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }
}
