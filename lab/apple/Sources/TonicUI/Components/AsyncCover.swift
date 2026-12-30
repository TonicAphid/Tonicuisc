import SwiftUI
import TonicDesign

/// 封面。
///
/// 走 `CoverImages` 的内存缓存：命中就直接显示，不再重复请求，也不会闪一下占位图。
struct AsyncCover: View {
    let url: URL?
    var size: CGFloat = TonicMetrics.coverSize

    @State private var image: Image?
    @State private var loadedURL: URL?

    private var cornerRadius: CGFloat { size * 0.18 }

    var body: some View {
        content
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: url) {
                if let hit = CoverImages.cached(url) {
                    image = hit
                    loadedURL = url
                    return
                }
                image = nil
                loadedURL = nil
                guard let url else { return }
                let loaded = await CoverImages.image(for: url)
                image = loaded
                loadedURL = url
            }
    }

    @ViewBuilder
    private var content: some View {
        // 优先同步直读内存缓存：列表快速滚动复用 cell 时 0 帧闪烁，不再先闪灰色占位音符
        if let hit = CoverImages.cached(url) {
            hit.resizable().scaledToFill()
        } else if let image, loadedURL == url {
            image.resizable().scaledToFill()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            TonicColor.subtleSurface
            Image(systemName: "music.note")
                .font(.system(size: max(size * 0.32, 11)))
                .foregroundStyle(.secondary)
        }
    }
}

/// 卡片 / 封面下方的彩色溢光高光层。
///
/// 纯黑底色上传统黑色阴影完全看不见；把封面本身提饱和、重度模糊并向下偏移，
/// 就能在卡片下方投出跟着专辑色走的彩色柔光，让卡片自然浮在黑底之上。
struct ArtworkAmbientGlow: View {
    let url: URL?
    var blurRadius: CGFloat = 26
    var opacity: Double = 0.55
    var yOffset: CGFloat = 14

    @State private var image: Image?
    @State private var loadedURL: URL?

    var body: some View {
        Group {
            if let image, loadedURL == url {
                image
                    .resizable()
                    .scaledToFill()
                    .saturation(1.6)
                    .blur(radius: blurRadius)
                    .opacity(opacity)
            } else {
                TonicColor.accent
                    .blur(radius: blurRadius)
                    .opacity(opacity * 0.35)
            }
        }
        .offset(y: yOffset)
        .allowsHitTesting(false)
        .task(id: url) {
            if let hit = CoverImages.cached(url) {
                image = hit
                loadedURL = url
                return
            }
            image = nil
            loadedURL = nil
            guard let url else { return }
            let loaded = await CoverImages.image(for: url)
            guard !Task.isCancelled else { return }
            image = loaded
            loadedURL = url
        }
    }
}
