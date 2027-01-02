import SwiftUI

/// 材质派别：
/// - `liquidGlass`：iOS 26+ / macOS 26+ 原生液态玻璃；
/// - `acrylic`：iOS 18–25 / macOS 15–25 极简深色亚克力磨砂。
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

/// 极简编辑卡片容器：纯色深石墨面 + 0.5pt 发丝细边，彻底去掉夸张的发光底斑与高光塑料框。
public struct TonicCard: ViewModifier {
    let padding: CGFloat
    let cornerRadius: CGFloat
    let fill: Color

    public init(
        padding: CGFloat = TonicMetrics.cardPadding,
        cornerRadius: CGFloat = TonicMetrics.cornerRadius,
        fill: Color = TonicColor.surface
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.fill = fill
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background {
                shape
                    .fill(fill)
                    .overlay {
                        shape.strokeBorder(TonicColor.hairline, lineWidth: 0.5)
                    }
            }
    }
}

/// 专辑封面标准装帧：干练圆角 + 0.5pt 极细内边（避免深色封面融入纯黑画布）。
public struct TonicCoverFrame: ViewModifier {
    let size: CGFloat

    public init(size: CGFloat) {
        self.size = size
    }

    public func body(content: Content) -> some View {
        let radius = TonicMetrics.coverRadius(for: size)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(TonicColor.hairline, lineWidth: 0.5)
            }
    }
}

/// 双派别悬浮材质路由：iOS 26+ 走系统原生 `.glassEffect`，旧系统走克制深色亚克力。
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

/// 克制深色亚克力（iOS 18–25 / macOS 15–25 专用）：低饱和通透雾面 + 极轻 0.5pt 边缘线。
public struct TonicAcrylic<S: InsettableShape>: ViewModifier {
    let shape: S

    public init(shape: S) {
        self.shape = shape
    }

    public func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(Color(red: 0.06, green: 0.06, blue: 0.08).opacity(0.55))
                }
                .overlay {
                    shape.strokeBorder(Color.white.opacity(0.11), lineWidth: 0.5)
                }
                .shadow(color: Color.black.opacity(0.32), radius: 12, y: 6)
            }
    }
}

/// 相邻玻璃控件协同容器（iOS 26+ 自动液态融合）。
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

/// 极细编辑分割线。
public struct TonicHairline: View {
    let leadingInset: CGFloat

    public init(leadingInset: CGFloat = 0) {
        self.leadingInset = leadingInset
    }

    public var body: some View {
        Rectangle()
            .fill(TonicColor.separator)
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
    }
}

public extension View {
    func tonicCard(
        padding: CGFloat = TonicMetrics.cardPadding,
        cornerRadius: CGFloat = TonicMetrics.cornerRadius,
        fill: Color = TonicColor.surface
    ) -> some View {
        modifier(TonicCard(padding: padding, cornerRadius: cornerRadius, fill: fill))
    }

    func tonicCoverFrame(size: CGFloat) -> some View {
        modifier(TonicCoverFrame(size: size))
    }

    func tonicReadableWidth() -> some View {
        frame(maxWidth: TonicMetrics.maxContentWidth)
            .frame(maxWidth: .infinity)
    }

    func tonicGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(TonicGlass(shape: shape, interactive: interactive))
    }

    func tonicAcrylic<S: InsettableShape>(in shape: S) -> some View {
        modifier(TonicAcrylic(shape: shape))
    }
}
