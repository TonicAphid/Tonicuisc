import SwiftUI
import TonicDesign

/// 播放页封面视图：支持经典方块、网易云黑胶、以及随 App/封面主题色动态着色的唱机黑胶。
struct PlayerCoverView: View {
    let url: URL?
    let size: CGFloat
    let isPlaying: Bool
    let isActive: Bool
    let style: PlayerCoverStyle

    @State private var spinState = VinylSpinState()
    @State private var chassisTint: Color = Color(red: 0.20, green: 0.19, blue: 0.23)

    var body: some View {
        Group {
            switch style {
            case .square:
                squareCover
            case .vinylNetease:
                neteaseVinylCover
            case .vinylTurntable:
                turntableVinylCover
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            await loadChassisTint()
        }
    }

    // MARK: - 1. 经典方块

    private var squareCover: some View {
        AsyncCover(url: url, size: size)
            .scaleEffect(isActive ? 1 : 0.86)
            .shadow(
                color: .black.opacity(isActive ? 0.4 : 0.2),
                radius: isActive ? 30 : 14,
                y: isActive ? 18 : 8
            )
            .animation(.spring(response: 0.5, dampingFraction: 0.72), value: isActive)
    }

    // MARK: - 2. 网易云风格黑胶

    private var neteaseVinylCover: some View {
        let discSize = size * 0.90
        let artSize = discSize * 0.60

        return ZStack {
            // 外围柔和玻璃底圈
            Circle()
                .fill(Color.white.opacity(0.06))
                .frame(width: discSize + 10, height: discSize + 10)
                .overlay {
                    Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                }

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { context in
                let angle = spinState.angle(at: context.date.timeIntervalSinceReferenceDate, spinning: isPlaying)
                ZStack {
                    NeteaseVinylDiscCanvas(size: discSize)
                        .frame(width: discSize, height: discSize)

                    AsyncCover(url: url, size: artSize)
                        .clipShape(Circle())
                        .overlay {
                            Circle().strokeBorder(Color.black.opacity(0.75), lineWidth: 2.5)
                        }

                    // 黑胶中心轴孔
                    Circle()
                        .fill(Color(white: 0.08))
                        .frame(width: discSize * 0.075, height: discSize * 0.075)
                        .overlay {
                            Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 1)
                        }
                }
                .rotationEffect(.degrees(angle))
            }
            .shadow(color: .black.opacity(0.55), radius: 22, y: 12)

            // 右侧唱臂（播放落针、暂停抬离）
            NeteaseTonearm(length: discSize * 0.54, isPlaying: isPlaying)
                .offset(x: discSize * 0.43, y: -discSize * 0.22)
        }
        .scaleEffect(isActive ? 1.0 : 0.94)
        .animation(.spring(response: 0.48, dampingFraction: 0.76), value: isActive)
    }

    // MARK: - 3. 主题色唱机黑胶（参考 QQ 唱机质感，底座随封面/主题色自适应）

    private var turntableVinylCover: some View {
        let platterSize = size * 0.76
        let artSize = platterSize * 0.55
        let corner = size * 0.14

        return ZStack {
            // 唱机底座：使用封面提取主题色混合金属光泽，绝不死板纯白
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            chassisTint.opacity(0.95),
                            chassisTint.opacity(0.72),
                            Color.black.opacity(0.42),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(.ultraThinMaterial.opacity(0.28))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.34), Color.white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .shadow(color: .black.opacity(0.48), radius: 24, y: 14)

            // 凹陷转盘槽
            Circle()
                .fill(Color.black.opacity(0.22))
                .frame(width: platterSize + 10, height: platterSize + 10)
                .overlay {
                    Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                }

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { context in
                let angle = spinState.angle(at: context.date.timeIntervalSinceReferenceDate, spinning: isPlaying)
                ZStack {
                    TurntablePlatterCanvas(size: platterSize, tint: chassisTint)
                        .frame(width: platterSize, height: platterSize)

                    AsyncCover(url: url, size: artSize)
                        .clipShape(Circle())
                        .overlay {
                            Circle().strokeBorder(Color.black.opacity(0.55), lineWidth: 4)
                        }
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                }
                .rotationEffect(.degrees(angle))
            }

            // 右上角细长金属唱臂
            TurntableTonearm(length: size * 0.62, isPlaying: isPlaying)
                .offset(x: size * 0.34, y: -size * 0.34)

            // 右下角状态指示灯
            Circle()
                .fill(Color.black.opacity(0.24))
                .frame(width: 24, height: 24)
                .overlay {
                    Circle()
                        .fill(isPlaying ? TonicColor.accent : Color.white.opacity(0.35))
                        .frame(width: 8, height: 8)
                        .shadow(color: isPlaying ? TonicColor.accent.opacity(0.8) : .clear, radius: 5)
                }
                .offset(x: size * 0.36, y: size * 0.36)
        }
        .scaleEffect(isActive ? 1.0 : 0.93)
        .animation(.spring(response: 0.48, dampingFraction: 0.76), value: isActive)
    }

    private func loadChassisTint() async {
        guard let url else {
            chassisTint = Color(red: 0.22, green: 0.20, blue: 0.25)
            return
        }
        if let palette = await CoverImages.palette(for: url), palette.count >= 5 {
            withAnimation(.easeInOut(duration: 0.6)) {
                chassisTint = palette[4]
            }
        }
    }
}

/// 连续旋转角度积分器：暂停时精准停在当前角度，恢复时无缝续转不跳帧。
private final class VinylSpinState {
    private var accumulated: Double = 0
    private var lastTime: TimeInterval = 0
    private let degreesPerSecond: Double = 18.0 // 约 20 秒转一圈，优雅舒缓

    func angle(at now: TimeInterval, spinning: Bool) -> Double {
        if spinning {
            if lastTime > 0 {
                let dt = min(max(now - lastTime, 0), 0.08)
                accumulated = (accumulated + dt * degreesPerSecond).truncatingRemainder(dividingBy: 360)
            }
            lastTime = now
        } else {
            lastTime = 0
        }
        return accumulated
    }
}

/// 网易云风格深黑胶唱片纹理 + 金属双弧高光。
private struct NeteaseVinylDiscCanvas: View {
    let size: CGFloat

    var body: some View {
        Canvas { ctx, sz in
            let rect = CGRect(origin: .zero, size: sz)
            let center = CGPoint(x: sz.width * 0.5, y: sz.height * 0.5)
            let radius = min(sz.width, sz.height) * 0.5

            // 黑色唱片基底
            ctx.fill(
                Path(ellipseIn: rect),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(white: 0.14),
                        Color(white: 0.06),
                        Color(white: 0.03),
                        Color(white: 0.10),
                    ]),
                    center: center,
                    startRadius: radius * 0.55,
                    endRadius: radius
                )
            )

            // 锥形反光扇面（模拟黑胶表面光晕）
            ctx.fill(
                Path(ellipseIn: rect),
                with: .conicGradient(
                    Gradient(colors: [
                        .white.opacity(0.00),
                        .white.opacity(0.11),
                        .white.opacity(0.02),
                        .white.opacity(0.00),
                        .white.opacity(0.12),
                        .white.opacity(0.02),
                        .white.opacity(0.00),
                    ]),
                    center: center,
                    angle: .degrees(-35)
                )
            )

            // 同心细密音槽纹路
            let grooveStart = radius * 0.63
            let grooveEnd = radius * 0.96
            let steps = 16
            for i in 0..<steps {
                let r = grooveStart + (grooveEnd - grooveStart) * CGFloat(i) / CGFloat(steps)
                let grooveRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                ctx.stroke(
                    Path(ellipseIn: grooveRect),
                    with: .color(Color.white.opacity(i.isMultiple(of: 3) ? 0.075 : 0.032)),
                    lineWidth: 0.6
                )
            }
        }
    }
}

/// 唱机风格金属拉丝转盘（随封面主题色柔和着色）。
private struct TurntablePlatterCanvas: View {
    let size: CGFloat
    let tint: Color

    var body: some View {
        Canvas { ctx, sz in
            let rect = CGRect(origin: .zero, size: sz)
            let center = CGPoint(x: sz.width * 0.5, y: sz.height * 0.5)
            let radius = min(sz.width, sz.height) * 0.5

            // 拉丝金属光泽基底
            ctx.fill(
                Path(ellipseIn: rect),
                with: .conicGradient(
                    Gradient(colors: [
                        Color(white: 0.78),
                        Color(white: 0.94),
                        Color(white: 0.56),
                        Color(white: 0.88),
                        Color(white: 0.62),
                        Color(white: 0.92),
                        Color(white: 0.78),
                    ]),
                    center: center,
                    angle: .degrees(-20)
                )
            )

            // 叠加柔和主题色光泽层，让金属盘也与封面/App 色彩呼应
            ctx.fill(
                Path(ellipseIn: rect),
                with: .color(tint.opacity(0.24))
            )

            // 细密拉丝同心纹
            let inner = radius * 0.58
            let outer = radius * 0.98
            for i in 0..<18 {
                let r = inner + (outer - inner) * CGFloat(i) / 18
                let ring = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                ctx.stroke(
                    Path(ellipseIn: ring),
                    with: .color(Color.black.opacity(i.isMultiple(of: 2) ? 0.08 : 0.03)),
                    lineWidth: 0.6
                )
            }
        }
        .clipShape(Circle())
    }
}

/// 网易云黑胶右侧弧形唱臂。
private struct NeteaseTonearm: View {
    let length: CGFloat
    let isPlaying: Bool

    var body: some View {
        ZStack(alignment: .top) {
            // 支点金属圆盘
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.38), Color(white: 0.14)],
                        center: .center,
                        startRadius: 2,
                        endRadius: 20
                    )
                )
                .frame(width: 34, height: 34)
                .overlay {
                    Circle().fill(Color.white.opacity(0.85)).frame(width: 12, height: 12)
                }
                .overlay {
                    Circle().fill(Color.black.opacity(0.7)).frame(width: 4, height: 4)
                }

            // 尾部配重块
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.48), Color(white: 0.22)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 14, height: 18)
                .offset(y: -22)

            // 银色细杆 + 白色唱头
            VStack(spacing: -2) {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.90), Color(white: 0.52)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 4.5, height: length * 0.72)

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(0.92))
                    .frame(width: 11, height: 26)
                    .rotationEffect(.degrees(16))
                    .offset(x: -5)
            }
            .offset(y: 16)
        }
        .shadow(color: .black.opacity(0.45), radius: 6, y: 4)
        .rotationEffect(.degrees(isPlaying ? 14 : -14), anchor: .top)
        .animation(.spring(response: 0.55, dampingFraction: 0.78), value: isPlaying)
    }
}

/// 唱机式右上角直杆金属唱臂。
private struct TurntableTonearm: View {
    let length: CGFloat
    let isPlaying: Bool

    var body: some View {
        ZStack(alignment: .top) {
            // 顶部滚花配重
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.80), Color(white: 0.35), Color(white: 0.72)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 16, height: 14)
                .offset(y: -18)

            // 轴承座
            Circle()
                .fill(Color.white.opacity(0.92))
                .frame(width: 24, height: 24)
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)

            // 细长金属臂 + 斜角唱头
            VStack(spacing: -3) {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.96), Color(white: 0.58)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 3.5, height: length * 0.76)

                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(0.95))
                    .frame(width: 13, height: 22)
                    .overlay {
                        Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 1).frame(width: 5, height: 5)
                    }
                    .rotationEffect(.degrees(26))
                    .offset(x: -7)
            }
            .offset(y: 12)
        }
        .shadow(color: .black.opacity(0.32), radius: 5, y: 3)
        .rotationEffect(.degrees(isPlaying ? 18 : -4), anchor: .top)
        .animation(.spring(response: 0.55, dampingFraction: 0.78), value: isPlaying)
    }
}
