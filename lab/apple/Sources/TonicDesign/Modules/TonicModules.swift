import SwiftUI

/// 杂志风章节标题栏：可选眉标 + 紧字距大标题 + 右侧操作槽。
public struct TonicSectionHeader<Trailing: View>: View {
    let eyebrow: String?
    let title: String
    let subtitle: String?
    let trailing: Trailing

    public init(
        eyebrow: String? = nil,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.eyebrow = eyebrow
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if let eyebrow, !eyebrow.isEmpty {
                    Text(eyebrow)
                        .tonicEyebrowStyle(color: TonicColor.accent)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .tonicSectionTitleStyle()
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(TonicFont.caption)
                            .foregroundStyle(TonicColor.inkTertiary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

/// 沉浸式大画幅杂志海报卡容器：
/// 以满幅视觉背景 + 细腻底部暗化渐变为基底，将封面艺术放到绝对主角位。
public struct TonicEditorialHero<Background: View, Actions: View>: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    let minHeight: CGFloat
    let background: Background
    let actions: Actions

    public init(
        eyebrow: String,
        title: String,
        subtitle: String,
        minHeight: CGFloat = 310,
        @ViewBuilder background: () -> Background,
        @ViewBuilder actions: () -> Actions
    ) {
        self.eyebrow = eyebrow
        self.title = title
        self.subtitle = subtitle
        self.minHeight = minHeight
        self.background = background()
        self.actions = actions()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: TonicMetrics.heroRadius, style: .continuous)

        ZStack(alignment: .bottomLeading) {
            background
                .frame(maxWidth: .infinity, minHeight: minHeight, maxHeight: minHeight)
                .clipped()

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.08), location: 0.0),
                    .init(color: Color.black.opacity(0.32), location: 0.42),
                    .init(color: Color.black.opacity(0.86), location: 0.82),
                    .init(color: Color.black.opacity(0.95), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(eyebrow)
                        .tonicEyebrowStyle(color: TonicColor.accent)

                    Text(title)
                        .font(TonicFont.heroTitle)
                        .tracking(-0.5)
                        .foregroundStyle(TonicColor.inkPrimary)
                        .lineLimit(2)

                    Text(subtitle)
                        .font(TonicFont.subtitle)
                        .foregroundStyle(Color.white.opacity(0.76))
                        .lineLimit(2)
                }

                actions
            }
            .padding(20)
        }
        .frame(minHeight: minHeight, maxHeight: minHeight)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(TonicColor.hairline, lineWidth: 0.5)
        }
    }
}

/// 标准化横向画廊：带磁吸停靠手感（`.viewAligned`），统一边距与间距。
public struct TonicHorizontalShelf<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    public init(spacing: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: spacing) {
                content
            }
            .scrollTargetLayout()
            .padding(.horizontal, TonicMetrics.pagePadding)
        }
        .scrollTargetBehavior(.viewAligned)
    }
}

/// 极简统计数值小卡：扁平深石墨面 + 等宽大数字 + 眉标，无多余发光与边框噪点。
public struct TonicMetricTile: View {
    let label: String
    let value: String
    let accentValue: Bool

    public init(label: String, value: String, accentValue: Bool = false) {
        self.label = label
        self.value = value
        self.accentValue = accentValue
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .tonicEyebrowStyle(color: TonicColor.inkTertiary)
            Text(value)
                .font(.system(size: 22, weight: .bold).monospacedDigit())
                .tracking(-0.3)
                .foregroundStyle(accentValue ? TonicColor.accent : TonicColor.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tonicCard(padding: 15, cornerRadius: TonicMetrics.cornerRadius)
    }
}

/// 自动换行流式布局（供搜索历史标签、筛选胶囊等复用）。
public struct TonicFlowLayout: Layout {
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat

    public init(horizontalSpacing: CGFloat = 8, verticalSpacing: CGFloat = 8) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
            }
            totalWidth = max(totalWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }

        return CGSize(
            width: maxWidth.isFinite ? maxWidth : totalWidth,
            height: y + rowHeight
        )
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + verticalSpacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}
