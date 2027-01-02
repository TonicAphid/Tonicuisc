import SwiftUI
import TonicDesign

/// 专辑封面（标准正方形装帧）。
///
/// 走 `CoverImages` 内存缓存：列表快速滚动复用时 0 帧闪烁；
/// 采用平滑的 18% 连续曲率圆角 + 0.5pt 发丝内边，防止暗色封面融入纯黑画布。
struct AsyncCover: View {
    let url: URL?
    var size: CGFloat = TonicMetrics.coverSize
    var showsHairline: Bool = true

    @State private var image: Image?
    @State private var loadedURL: URL?

    private var cornerRadius: CGFloat { TonicMetrics.coverRadius(for: size) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay {
                if showsHairline {
                    shape.strokeBorder(TonicColor.hairline, lineWidth: 0.5)
                }
            }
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

    @ViewBuilder
    private var content: some View {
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
                .font(.system(size: max(size * 0.28, 11), weight: .light))
                .foregroundStyle(TonicColor.inkTertiary)
        }
    }
}

/// 满幅杂志头图封面：用于 Hero 海报与沉浸式头部背景，自动裁切填满容器。
struct AsyncFullBleedCover: View {
    let url: URL?

    @State private var image: Image?
    @State private var loadedURL: URL?

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let hit = CoverImages.cached(url) {
                    hit.resizable().scaledToFill()
                } else if let image, loadedURL == url {
                    image.resizable().scaledToFill()
                } else {
                    LinearGradient(
                        colors: [TonicColor.elevatedSurface, TonicColor.surface],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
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
