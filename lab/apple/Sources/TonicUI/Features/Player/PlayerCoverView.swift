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

            // 右侧弧形唱臂（支点位于黑胶外缘 2:30 方向，唱针精准落在黑色音槽区，绝不压封面）
            NeteaseTonearm(discSize: discSize, isPlaying: isPlaying)
                .offset(x: discSize * 0.44, y: -discSize * 0.14)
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

            // 右上角细长金属唱臂（唱针精准落在拉丝金属转盘区，不压中心封面）
            TurntableTonearm(platterSize: platterSize, isPlaying: isPlaying)
                .offset(x: size * 0.36, y: -size * 0.33)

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

/// 网易云黑胶右侧弧形唱臂（参考真实唱臂几何：支点位于唱片右缘，弧形顺着黑色音槽外圈自然落针）。
private struct NeteaseTonearm: View {
    let discSize: CGFloat
    let isPlaying: Bool

    var body: some View {
        let armLen = discSize * 0.44

        ZStack(alignment: .top) {
            // 尾部配重块（位于支点正上方）
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.48), Color(white: 0.20)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 14, height: 18)
                .offset(y: -26)

            // 细颈连接配重与支点
            Rectangle()
                .fill(Color(white: 0.55))
                .frame(width: 3, height: 10)
                .offset(y: -10)

            // 弯曲银色唱臂杆 + 白色锥形唱头（贴着黑色音槽外圈向内微弯）
            Canvas { ctx, sz in
                let start = CGPoint(x: sz.width * 0.5, y: 0)
                let ctrl = CGPoint(x: sz.width * 0.5 + 8, y: sz.height * 0.56)
                let end = CGPoint(x: sz.width * 0.5 - 10, y: sz.height - 20)

                var rod = Path()
                rod.move(to: start)
                rod.addQuadCurve(to: end, control: ctrl)
                ctx.stroke(
                    rod,
                    with: .linearGradient(
                        Gradient(colors: [Color(white: 0.90), Color(white: 0.58)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: sz.width, y: sz.height)
                    ),
                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round)
                )

                // 白色锥形唱头壳 + 小挑杆
                var head = Path()
                head.move(to: CGPoint(x: end.x - 4, y: end.y - 2))
                head.addLine(to: CGPoint(x: end.x + 5, y: end.y + 1))
                head.addLine(to: CGPoint(x: end.x - 4, y: end.y + 20))
                head.addLine(to: CGPoint(x: end.x - 10, y: end.y + 16))
                head.closeSubpath()
                ctx.fill(head, with: .color(Color.white.opacity(0.94)))

                var finger = Path()
                finger.move(to: CGPoint(x: end.x + 2, y: end.y + 10))
                finger.addQuadCurve(
                    to: CGPoint(x: end.x + 6, y: end.y + 21),
                    control: CGPoint(x: end.x + 8, y: end.y + 14)
                )
                ctx.stroke(finger, with: .color(Color.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
            .frame(width: 44, height: armLen)
            .offset(y: 12)

            // 支点金属圆盘（盖在杆顶端）
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.34), Color(white: 0.12)],
                        center: .center,
                        startRadius: 2,
                        endRadius: 18
                    )
                )
                .frame(width: 34, height: 34)
                .overlay {
                    Circle().fill(Color.white.opacity(0.86)).frame(width: 12, height: 12)
                }
                .overlay {
                    Circle().fill(Color.black.opacity(0.75)).frame(width: 4, height: 4)
                }
                .offset(y: -4)
        }
        .shadow(color: .black.opacity(0.45), radius: 6, y: 4)
        // 播放时 0°（唱针稳稳压在黑色音槽区），暂停时 -24° 优雅抬离盘面
        .rotationEffect(.degrees(isPlaying ? 0 : -24), anchor: UnitPoint(x: 0.5, y: 0.08))
        .animation(.spring(response: 0.55, dampingFraction: 0.78), value: isPlaying)
    }
}

/// 唱机式右上角金属唱臂（精准落在拉丝转盘环带，绝不越界压封面）。
private struct TurntableTonearm: View {
    let platterSize: CGFloat
    let isPlaying: Bool

    var body: some View {
        let armLen = platterSize * 0.72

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

            // 细长金属臂 + 弯折唱头
            Canvas { ctx, sz in
                let start = CGPoint(x: sz.width * 0.5, y: 0)
                let bend = CGPoint(x: sz.width * 0.5 + 2, y: sz.height * 0.78)
                let tip = CGPoint(x: sz.width * 0.5 - 14, y: sz.height - 14)

                var rod = Path()
                rod.move(to: start)
                rod.addQuadCurve(to: tip, control: bend)
                ctx.stroke(
                    rod,
                    with: .linearGradient(
                        Gradient(colors: [Color(white: 0.96), Color(white: 0.56)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: sz.width, y: sz.height)
                    ),
                    style: StrokeStyle(lineWidth: 3.4, lineCap: .round)
                )

                let headRect = CGRect(x: tip.x - 6, y: tip.y - 2, width: 12, height: 18)
                ctx.fill(Path(roundedRect: headRect, cornerRadius: 4), with: .color(Color.white.opacity(0.95)))
            }
            .frame(width: 48, height: armLen)
            .offset(y: 10)

            // 轴承座
            Circle()
                .fill(Color.white.opacity(0.92))
                .frame(width: 24, height: 24)
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        }
        .shadow(color: .black.opacity(0.32), radius: 5, y: 3)
        // 播放时微摆到转盘金属环，暂停时回正贴右边缘停放
        .rotationEffect(.degrees(isPlaying ? 10 : -8), anchor: UnitPoint(x: 0.5, y: 0.06))
        .animation(.spring(response: 0.55, dampingFraction: 0.78), value: isPlaying)
    }
}
