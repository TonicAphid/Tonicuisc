import SwiftUI

/// 材质派别：
/// - `liquidGlass`：iOS 26+ / macOS 26+ 派别，完全使用系统原生液态玻璃（`.glassEffect` + `GlassEffectContainer`）。
/// - `acrylic`：iOS 26 以下 / macOS 26 以下派别，使用多层通透亚克力磨砂（雾面材质 + 内透光层 + 切边高光 + 悬浮投影）。
public enum TonicSurfaceTier: Sendable, Equatable {
    case liquidGlass
    case acrylic

    public static var current: TonicSurfaceTier {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            return .liquidGlass
        }
        #endif
        return .acrylic
    }
}

/// 深色质感卡片容器：纯黑底上的深炭黑表面 + 顶部/底部边缘高光 + 卡片下方柔和溢光。
public struct TonicCard: ViewModifier {
    let glowColor: Color

    public init(glowColor: Color = .white) {
        self.glowColor = glowColor
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius + 2, style: .continuous)
        content
            .padding(TonicMetrics.cardPadding)
            .background {
                ZStack(alignment: .bottom) {
                    // 卡片下方柔和高光：纯黑背景上黑投影看不见，靠微弱底光托出悬浮层次
                    Capsule()
                        .fill(glowColor.opacity(0.13))
                        .frame(height: 18)
                        .padding(.horizontal, 26)
                        .blur(radius: 16)
                        .offset(y: 10)
                        .allowsHitTesting(false)

                    shape
                        .fill(TonicColor.surface)
                        .overlay {
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.14),
                                        Color.white.opacity(0.03),
                                        Color.white.opacity(0.16)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                        }
                }
            }
    }
}

public extension View {
    func tonicCard(glowColor: Color = .white) -> some View {
        modifier(TonicCard(glowColor: glowColor))
    }

    /// 限制内容最大宽度并居中：macOS / iPad 上全屏拉满会很难看。
    func tonicReadableWidth() -> some View {
        frame(maxWidth: TonicMetrics.maxContentWidth)
            .frame(maxWidth: .infinity)
    }

    /// 双派别悬浮材质入口：
    /// - iOS 26+ / macOS 26+：系统自带液态玻璃（`.glassEffect`）
    /// - iOS 26 以下 / macOS 26 以下：亚克力磨砂（`TonicAcrylic`）
    func tonicGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(TonicGlass(shape: shape, interactive: interactive))
    }

    /// 显式亚克力磨砂材质（供 iOS 26 以下派别使用）。
    func tonicAcrylic<S: InsettableShape>(in shape: S) -> some View {
        modifier(TonicAcrylic(shape: shape))
    }

    /// 双派别主操作按钮：
    /// - iOS 26+ / macOS 26+：原生 `.buttonStyle(.glassProminent)` + 品牌主色；
    /// - iOS 26 以下：着色亚克力胶囊按钮（内透高光 + 切边微光 + 按压缩放）。
    func tonicPrimaryButton() -> some View {
        modifier(TonicAdaptiveButtonModifier(prominent: true))
    }

    /// 双派别次操作按钮：
    /// - iOS 26+ / macOS 26+：原生 `.buttonStyle(.glass)`；
    /// - iOS 26 以下：通透磨砂亚克力胶囊按钮。
    func tonicSecondaryButton() -> some View {
        modifier(TonicAdaptiveButtonModifier(prominent: false))
    }
}

/// 相邻玻璃控件的协同容器：
/// - iOS 26+ / macOS 26+ 派别：启用系统原生 `GlassEffectContainer`，让相邻控件在展开/收起时自动液态融合；
/// - iOS 26 以下派别：透明直出，保持亚克力独立层次。
public struct TonicGlassGroup<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// 双派别悬浮材质路由：
/// - iOS 26+ / macOS 26+：直接调用系统自带 `.glassEffect`，不叠手搓伪玻璃；
/// - iOS 26 以下 / macOS 26 以下：独立切换至亚克力派别（`TonicAcrylic`）。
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
            content.modifier(TonicAcrylic(shape: shape))
        }
        #else
        content.modifier(TonicAcrylic(shape: shape))
        #endif
    }
}

/// 亚克力派别（iOS 26 以下 / macOS 26 以下专用）：
/// 1. `.thinMaterial` 饱满半透明磨砂，比 `ultraThinMaterial` 更有亚克力板材厚度，在纯黑底上文字清晰不发脏；
/// 2. 竖向内透光度层，模拟亚克力内部受光散射；
/// 3. 上亮下反光的切边细描边 + 柔和悬浮投影。
public struct TonicAcrylic<S: InsettableShape>: ViewModifier {
    let shape: S

    public init(shape: S) {
        self.shape = shape
    }

    public func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.thinMaterial)

                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.11),
                                Color.white.opacity(0.03),
                                Color.black.opacity(0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.32),
                                Color.white.opacity(0.08),
                                Color.white.opacity(0.18)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                }
                .shadow(color: Color.black.opacity(0.28), radius: 16, y: 8)
            }
    }
}

/// 双派别按钮路由：iOS 26+ 走系统原生 `.glassProminent` / `.glass`，以下走亚克力按钮。
public struct TonicAdaptiveButtonModifier: ViewModifier {
    let prominent: Bool

    public init(prominent: Bool) {
        self.prominent = prominent
    }

    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            if prominent {
                content
                    .foregroundStyle(.white)
                    .buttonStyle(.glassProminent)
                    .tint(TonicColor.accent)
            } else {
                content
                    .buttonStyle(.glass)
            }
        } else {
            content.buttonStyle(TonicAcrylicButtonStyle(prominent: prominent))
        }
        #else
        content.buttonStyle(TonicAcrylicButtonStyle(prominent: prominent))
        #endif
    }
}

/// iOS 26 以下派别专用亚克力按钮样式：自动适配 `.controlSize`，带按压缩放与切边高光。
public struct TonicAcrylicButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    public init(prominent: Bool) {
        self.prominent = prominent
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini, .small: return 12
        case .large, .extraLarge: return 20
        default: return 16
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini, .small: return 6
        case .large, .extraLarge: return 12
        default: return 10
        }
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(controlSize == .small ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                if prominent {
                    ZStack {
                        Capsule().fill(
                            LinearGradient(
                                colors: [TonicColor.accent, TonicColor.accent.opacity(0.84)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        Capsule().fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.24), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                    .overlay {
                        Capsule().strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.38), Color.white.opacity(0.10)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                    }
                    .shadow(color: TonicColor.accent.opacity(0.30), radius: 12, y: 5)
                } else {
                    ZStack {
                        Capsule().fill(.thinMaterial)
                        Capsule().fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.11), Color.white.opacity(0.03), Color.black.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                    .overlay {
                        Capsule().strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.30), Color.white.opacity(0.08), Color.white.opacity(0.18)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                    }
                    .shadow(color: Color.black.opacity(0.24), radius: 12, y: 5)
                }
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1) : 0.45)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 通用按压弹性按钮样式：按下微缩 + 轻微降透明度，可选 Apple Music 风格圆形高光底盘。
public struct TonicPressableButtonStyle: ButtonStyle {
    public let pressedScale: CGFloat
    public let highlightCircle: Bool

    public init(pressedScale: CGFloat = 0.84, highlightCircle: Bool = false) {
        self.pressedScale = pressedScale
        self.highlightCircle = highlightCircle
    }

    @ViewBuilder
    public func makeBody(configuration: Configuration) -> some View {
        #if compiler(>=6.2)
        if highlightCircle, #available(iOS 26.0, macOS 26.0, *) {
            // iOS 26+ / macOS 26+：静默时完全通透无底圈，按下瞬间浮现原生透明液态玻璃透镜，贴近 Apple Music 质感
            configuration.label
                .glassEffect(configuration.isPressed ? .clear.interactive() : .identity, in: Circle())
                .scaleEffect(configuration.isPressed ? pressedScale : 1)
                .animation(.spring(response: 0.14, dampingFraction: 0.86), value: configuration.isPressed)
        } else {
            acrylicBody(configuration: configuration)
        }
        #else
        acrylicBody(configuration: configuration)
        #endif
    }

    private func acrylicBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if highlightCircle {
                    Circle()
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : 0))
                        .scaleEffect(configuration.isPressed ? 1.0 : 0.72)
                }
            }
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .opacity(configuration.isPressed ? 0.80 : 1)
            .animation(.spring(response: 0.14, dampingFraction: 0.86), value: configuration.isPressed)
    }
}

/// 播放 / 暂停动态图标：使用系统原生 SF Symbol 替换过渡 + 弹性动画，切换流畅不生硬。
public struct TonicPlayPauseGlyph: View {
    public let isPlaying: Bool
    public let size: CGFloat
    public let weight: Font.Weight

    public init(isPlaying: Bool, size: CGFloat = 40, weight: Font.Weight = .regular) {
        self.isPlaying = isPlaying
        self.size = size
        self.weight = weight
    }

    public var body: some View {
        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: size, weight: weight))
            .contentTransition(.symbolEffect(.replace))
            .animation(.spring(response: 0.16, dampingFraction: 0.86), value: isPlaying)
    }
}
