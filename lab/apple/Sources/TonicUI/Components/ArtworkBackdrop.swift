import SwiftUI
import TonicCore

/// 播放页流体动态背景（Apple Music 风格）：
/// 从专辑封面提取 3×3 主色驱动 iOS 18 / macOS 15 原生 `MeshGradient` 缓慢流动，
/// 叠加静态缓存的模糊封面纹理与暗色遮罩，低 GPU 占用且暂停/后台/减弱动态效果时自动休眠。
struct ArtworkBackdrop: View {
    @Environment(AppSession.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let url: URL?

    @State private var image: Image?
    @State private var palette: [Color] = Self.defaultPalette
    @State private var loadedURL: URL?

    private static let defaultPalette: [Color] = [
        Color(red: 0.12, green: 0.13, blue: 0.20),
        Color(red: 0.18, green: 0.14, blue: 0.26),
        Color(red: 0.10, green: 0.16, blue: 0.24),
        Color(red: 0.16, green: 0.10, blue: 0.20),
        Color(red: 0.22, green: 0.12, blue: 0.22),
        Color(red: 0.10, green: 0.12, blue: 0.18),
        Color(red: 0.08, green: 0.09, blue: 0.14),
        Color(red: 0.14, green: 0.11, blue: 0.18),
        Color(red: 0.08, green: 0.10, blue: 0.14),
    ]

    var body: some View {
        let pauseMesh = !session.player.isPlaying || scenePhase != .active || reduceMotion

        ZStack {
            Color.black

            TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: pauseMesh)) { context in
                let t = context.date.timeIntervalSinceReferenceDate * 0.24
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: animatedPoints(at: t),
                    colors: palette
                )
            }
            .animation(.easeInOut(duration: 1.0), value: loadedURL)

            if let image, loadedURL == url {
                GeometryReader { proxy in
                    image
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(1.45)
                        .saturation(1.35)
                        .blur(radius: 56)
                        .opacity(0.32)
                        .clipped()
                }
                // 静态离屏光栅化缓存：切歌时只做一次 56px 模糊，不再每帧重算
                .drawingGroup()
                .id(url)
                .transition(.opacity)
            }

            LinearGradient(
                colors: [Color.black.opacity(0.22), Color.black.opacity(0.52)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: loadedURL)
        .task(id: url) { await load() }
    }

    private func animatedPoints(at t: Double) -> [SIMD2<Float>] {
        let s1 = Float(sin(t))
        let c1 = Float(cos(t * 0.85))
        let s2 = Float(sin(t * 0.7 + 1.8))
        let c2 = Float(cos(t * 0.95 + 0.9))
        return [
            SIMD2(0.0, 0.0),
            SIMD2(0.5 + 0.12 * s1, 0.0),
            SIMD2(1.0, 0.0),

            SIMD2(0.0, 0.5 + 0.12 * c1),
            SIMD2(0.5 + 0.16 * c2, 0.5 + 0.16 * s2),
            SIMD2(1.0, 0.5 - 0.12 * s1),

            SIMD2(0.0, 1.0),
            SIMD2(0.5 - 0.12 * c2, 1.0),
            SIMD2(1.0, 1.0),
        ]
    }

    private func load() async {
        guard let url else {
            image = nil
            palette = Self.defaultPalette
            loadedURL = nil
            return
        }
        async let imgTask: Image? = CoverImages.image(for: url)
        async let palTask: [Color]? = CoverImages.palette(for: url)
        let (loadedImg, loadedPal) = await (imgTask, palTask)
        guard !Task.isCancelled else { return }
        image = loadedImg
        if let loadedPal, loadedPal.count == 9 {
            palette = loadedPal
        }
        loadedURL = loadedImg != nil ? url : nil
    }
}
