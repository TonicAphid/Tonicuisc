import SwiftUI
#if os(iOS)
import UIKit
#endif

public extension View {
    /// 品牌主按钮：琥珀金实心高对比（iOS 26+ 适配原生 `.glassProminent`）。
    func tonicPrimaryButton() -> some View {
        modifier(TonicAdaptiveButtonModifier(prominent: true))
    }

    /// 品牌次按钮：深石墨半透明（iOS 26+ 适配原生 `.glass`）。
    func tonicSecondaryButton() -> some View {
        modifier(TonicAdaptiveButtonModifier(prominent: false))
    }
}

/// 双派别按钮路由。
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
                    .foregroundStyle(TonicColor.accentForeground)
                    .buttonStyle(.glassProminent)
                    .tint(TonicColor.accent)
            } else {
                content
                    .foregroundStyle(TonicColor.inkPrimary)
                    .buttonStyle(.glass)
            }
        } else {
            content.buttonStyle(TonicEditorialButtonStyle(prominent: prominent))
        }
        #else
        content.buttonStyle(TonicEditorialButtonStyle(prominent: prominent))
        #endif
    }
}

/// 极简编辑风按钮样式：干净利落的实心琥珀金 / 深石墨面，无多余光晕。
public struct TonicEditorialButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    public init(prominent: Bool) {
        self.prominent = prominent
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini, .small: return 14
        case .large, .extraLarge: return 22
        default: return 18
        }
    }

    private var minHeight: CGFloat {
        switch controlSize {
        case .mini, .small: return 32
        case .large, .extraLarge: return 48
        default: return 42
        }
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(controlSize == .small ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
            .foregroundStyle(prominent ? TonicColor.accentForeground : TonicColor.inkPrimary)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: minHeight)
            .background {
                if prominent {
                    Capsule().fill(TonicColor.accent)
                } else {
                    Capsule()
                        .fill(TonicColor.elevatedSurface)
                        .overlay {
                            Capsule().strokeBorder(TonicColor.hairline, lineWidth: 0.5)
                        }
                }
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1) : 0.42)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 通用按压弹性按钮样式：落指即时微缩，可选圆形轻触高亮。
public struct TonicPressableButtonStyle: ButtonStyle {
    public let pressedScale: CGFloat
    public let highlightCircle: Bool

    public init(pressedScale: CGFloat = 0.86, highlightCircle: Bool = false) {
        self.pressedScale = pressedScale
        self.highlightCircle = highlightCircle
    }

    @ViewBuilder
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if highlightCircle {
                    Circle()
                        .fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0))
                        .scaleEffect(configuration.isPressed ? 1.0 : 0.78)
                }
            }
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(TonicMotion.press, value: configuration.isPressed)
    }
}

/// 极简胶囊标签（用于搜索历史、状态标记、元信息徽章）。
public struct TonicPillBadge: View {
    let text: String
    let highlighted: Bool

    public init(_ text: String, highlighted: Bool = false) {
        self.text = text
        self.highlighted = highlighted
    }

    public var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(highlighted ? TonicColor.accent : TonicColor.inkSecondary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background {
                Capsule()
                    .fill(highlighted ? TonicColor.accentSoft : TonicColor.surface)
                    .overlay {
                        Capsule().strokeBorder(
                            highlighted ? TonicColor.accent.opacity(0.28) : TonicColor.hairline,
                            lineWidth: 0.5
                        )
                    }
            }
    }
}

/// 轻量触觉反馈（仅 iOS 生效）。
@MainActor
public enum TonicHaptics {
    public static func tap() {
        #if os(iOS)
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        #endif
    }
}

/// 播放 / 暂停双层零闪烁形变图标。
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
        ZStack {
            Image(systemName: "play.fill")
                .font(.system(size: size, weight: weight))
                .opacity(isPlaying ? 0 : 1)
                .scaleEffect(isPlaying ? 0.55 : 1)
            Image(systemName: "pause.fill")
                .font(.system(size: size, weight: weight))
                .opacity(isPlaying ? 1 : 0)
                .scaleEffect(isPlaying ? 1 : 0.55)
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.68), value: isPlaying)
    }
}

/// 上一首 / 下一首关键帧弹性轻推图标。
public struct TonicSkipGlyph: View {
    public enum Direction: Sendable {
        case backward
        case forward
    }

    private struct AnimationValues {
        var offsetX: CGFloat = 0
        var scale: CGFloat = 1
    }

    public let direction: Direction
    public let size: CGFloat
    public let weight: Font.Weight
    public let trigger: Int

    public init(
        direction: Direction,
        size: CGFloat,
        weight: Font.Weight = .regular,
        trigger: Int
    ) {
        self.direction = direction
        self.size = size
        self.weight = weight
        self.trigger = trigger
    }

    public var body: some View {
        let sign: CGFloat = direction == .forward ? 1 : -1
        Image(systemName: direction == .forward ? "forward.fill" : "backward.fill")
            .font(.system(size: size, weight: weight))
            .keyframeAnimator(initialValue: AnimationValues(), trigger: trigger) { content, value in
                content
                    .scaleEffect(value.scale)
                    .offset(x: value.offsetX)
            } keyframes: { _ in
                KeyframeTrack(\.offsetX) {
                    SpringKeyframe(sign * 5.0, duration: 0.11, spring: .snappy)
                    SpringKeyframe(-sign * 1.4, duration: 0.12, spring: .bouncy)
                    SpringKeyframe(0, duration: 0.22, spring: Spring(response: 0.28, dampingRatio: 0.58))
                }
                KeyframeTrack(\.scale) {
                    CubicKeyframe(0.90, duration: 0.08)
                    SpringKeyframe(1.06, duration: 0.14, spring: .bouncy)
                    SpringKeyframe(1.0, duration: 0.20, spring: .smooth)
                }
            }
    }
}
