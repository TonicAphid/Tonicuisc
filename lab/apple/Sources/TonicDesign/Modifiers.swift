import SwiftUI

/// 卡片容器：底色 + 圆角 + 细边框。
///
/// 用 `background` 叠两层而不是 `Material`：Material 在深色下会透出下层内容，
/// 列表滚动时看起来会「脏」，音乐 App 的列表尤其明显。
public struct TonicCard: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content
            .padding(TonicMetrics.cardPadding)
            .background(TonicColor.surface, in: RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(TonicColor.separator.opacity(0.5), lineWidth: 0.5)
            )
    }
}

public extension View {
    func tonicCard() -> some View {
        modifier(TonicCard())
    }

    /// 限制内容最大宽度并居中：macOS / iPad 上全屏拉满会很难看。
    func tonicReadableWidth() -> some View {
        frame(maxWidth: TonicMetrics.maxContentWidth)
            .frame(maxWidth: .infinity)
    }

    /// iOS 26 / macOS 26 的液态玻璃：用来做「浮在内容上方」的胶囊与条状控件。
    /// - Parameter interactive: 为 `true` 时在 26+ 系统启用 `.interactive()`，按压和悬停会带液态玻璃微光与弹性反馈。
    func tonicGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(TonicGlass(shape: shape, interactive: interactive))
    }
}

/// 液态玻璃。
///
/// iOS 26 / macOS 26 上直接用系统的 `.glassEffect`：和原生标签栏是同一种材质，挨在一起才不违和。
/// 老系统（部署基线是 iOS 18 / macOS 15）没有这个 API，用 `Material` 手搓近似：
/// 1. `ultraThinMaterial` —— 底下的内容糊出来，还看得出在动（玻璃的本体）；
/// 2. 一圈「上亮下暗」的渐变描边 —— 玻璃边缘反光，少了它就是一块半透明塑料；
/// 3. 一圈淡投影 —— 让它看起来是浮在内容上的，而不是贴上去的一条。
public struct TonicGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool

    public init(shape: S, interactive: Bool = false) {
        self.shape = shape
        self.interactive = interactive
    }

    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            material(content)
        }
        #else
        material(content)
        #endif
    }

    private func material(_ content: Content) -> some View {
        content
            .background {
                shape
                    .fill(.ultraThinMaterial)
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.5), Color.white.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                    }
                    .shadow(color: Color.black.opacity(0.16), radius: 18, y: 8)
            }
    }
}
