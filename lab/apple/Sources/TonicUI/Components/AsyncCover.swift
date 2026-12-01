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
        // 带上 loadedURL 判断：列表复用 cell 时不会先闪一下上一首歌的封面
        if let image, loadedURL == url {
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
