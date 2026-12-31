import Foundation

#if os(iOS)
import ImageIO
import MediaPlayer
import UIKit

/// 锁屏 / 控制中心的「正在播放」。
///
/// iOS 独占：macOS 的 `MPNowPlayingInfoCenter` 只对「媒体 App + 系统播放器」那套
/// 生效，普通窗口 App 不显示控制中心小组件，硬接反而要额外维护，等做完菜单栏
/// 「Now Playing」再一起处理。
enum NowPlayingCenter {
    /// 封面内存缓存（受数量与字节预算双重约束，自动淘汰且在 `clear()` 时释放）。
    private static let artworkCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 8
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
    /// 正在下载的封面 URL，避免每 0.25 秒的进度更新都起一个请求。
    private static var loadingArtwork: URL?
    /// 最后一次写进去的信息，封面下回来之后要补进同一份。
    private static var lastInfo: [String: Any] = [:]
    private static var lastArtworkURL: URL?

    /// 把锁屏上的播放控制接到我们自己的播放器上。
    static func configure(
        play: @escaping @MainActor () -> Void,
        pause: @escaping @MainActor () -> Void,
        next: @escaping @MainActor () -> Void,
        previous: @escaping @MainActor () -> Void,
        seek: @escaping @MainActor (TimeInterval) -> Void
    ) {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.removeTarget(nil)
        center.playCommand.addTarget { _ in
            Task { @MainActor in play() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.removeTarget(nil)
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in pause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.removeTarget(nil)
        center.nextTrackCommand.addTarget { _ in
            Task { @MainActor in next() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.removeTarget(nil)
        center.previousTrackCommand.addTarget { _ in
            Task { @MainActor in previous() }
            return .success
        }

        // 控制中心 / 锁屏上拖进度
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.removeTarget(nil)
        center.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor in seek(position) }
            return .success
        }
    }

    static func update(
        title: String?,
        artist: String?,
        album: String?,
        elapsed: TimeInterval,
        duration: TimeInterval,
        isPlaying: Bool,
        artworkURL: URL? = nil
    ) {
        let center = MPNowPlayingInfoCenter.default()
        guard let title, !title.isEmpty else {
            clear()
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            // 默认速率要写，否则系统拿上一次的 rate 去插值，进度条会乱走
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        if let artist, !artist.isEmpty { info[MPMediaItemPropertyArtist] = artist }
        if let album, !album.isEmpty { info[MPMediaItemPropertyAlbumTitle] = album }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        // 封面可能是刚下载完的；没缓存到就先空着，下回来以后再补一次
        if let artworkURL, let artwork = artwork(for: artworkURL) {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        lastInfo = info
        lastArtworkURL = artworkURL
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    static func clear() {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        lastInfo = [:]
        lastArtworkURL = nil
        artworkCache.removeAllObjects()
    }

    /// 同步取缓存里的封面；没有就排一个下载并下采样到 600px，回来后补进 `lastInfo`。
    private static func artwork(for url: URL) -> MPMediaItemArtwork? {
        if let image = artworkCache.object(forKey: url as NSURL) {
            return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        guard loadingArtwork != url else { return nil }
        loadingArtwork = url
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = downsampleArtwork(from: data, maxPixelSize: 600) else {
                await MainActor.run { if loadingArtwork == url { loadingArtwork = nil } }
                return
            }
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? data.count
            await MainActor.run {
                loadingArtwork = nil
                artworkCache.setObject(image, forKey: url as NSURL, cost: cost)
                // 已经换歌了就别把旧封面按回控制中心
                guard lastArtworkURL == url else { return }
                lastInfo[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = lastInfo
            }
        }
        return nil
    }

    private static func downsampleArtwork(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cgImage)
    }
}

#else

/// macOS / 其它平台上的空实现。
///
/// 保留同样签名，`AudioPlayer` 里就不用到处写 `#if os(iOS)`。
enum NowPlayingCenter {
    static func configure(
        play: @escaping @MainActor () -> Void,
        pause: @escaping @MainActor () -> Void,
        next: @escaping @MainActor () -> Void,
        previous: @escaping @MainActor () -> Void,
        seek: @escaping @MainActor (TimeInterval) -> Void
    ) {}

    static func update(
        title: String?,
        artist: String?,
        album: String?,
        elapsed: TimeInterval,
        duration: TimeInterval,
        isPlaying: Bool,
        artworkURL: URL? = nil
    ) {}

    static func clear() {}
}

#endif
