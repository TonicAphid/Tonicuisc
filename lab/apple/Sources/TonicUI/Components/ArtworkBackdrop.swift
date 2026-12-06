import SwiftUI

/// 播放页背景：把封面放大、饱和、重度模糊，再压一层暗色。
///
/// Apple Music 的「正在播放」就是这个思路——背景的颜色跟着封面走，换歌时整片颜色渐变过去。
/// 压暗是为了保证上面的白字在浅色封面下也看得清。
///
/// 封面走 `CoverImages` 的缓存，和 `AsyncCover` 共用同一份，不会重复请求。
struct ArtworkBackdrop: View {
    let url: URL?

    @State private var image: Image?
    @State private var loadedURL: URL?

    var body: some View {
        ZStack {
            Color.black

            if let image, loadedURL == url {
                GeometryReader { proxy in
                    image
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        // 放大一圈：模糊会让边缘变透明，不放大四周会露出黑边
                        .scaleEffect(1.5)
                        .saturation(1.4)
                        .blur(radius: 60)
                        .opacity(0.85)
                        .clipped()
                }
                // 换歌时旧图淡出、新图淡入，而不是硬切
                .id(url)
                .transition(.opacity)
            }

            LinearGradient(
                colors: [Color.black.opacity(0.28), Color.black.opacity(0.58)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: loadedURL)
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else {
            image = nil
            loadedURL = nil
            return
        }
        if let hit = CoverImages.cached(url) {
            image = hit
            loadedURL = url
            return
        }
        let loaded = await CoverImages.image(for: url)
        guard !Task.isCancelled else { return }
        if let loaded {
            image = loaded
            loadedURL = url
        } else {
            image = nil
            loadedURL = nil
        }
    }
}
