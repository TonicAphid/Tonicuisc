import SwiftUI
import TonicCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 封面图缓存。
///
/// 之前每个 cell 都用 `AsyncImage`：它只认 URLCache 里的 HTTP 缓存，而服务端封面
/// 经常没有 `Cache-Control`，于是就变成「每次滚动都重新请求一遍」。
/// 这里按 URL 缓存解码后的图，退出播放页再进来也不会再发请求。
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
        guard let (data, _) = try? await URLSessionProvider.shared.data(from: url) else { return nil }
        guard let image = decode(data) else { return nil }
        cache.setObject(Entry(image), forKey: url as NSURL)
        return image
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
