import CoreText
import SwiftUI
import TonicCore
import TonicDesign

/// 独立舞台式动态歌词引擎（驱动除「普通」原版滚动之外的 11 套全新动态歌词渲染风格）。
///
/// 与原版 `LyricsScroller` 彻底分离，每套风格拥有独立的渲染机制与视觉语义：
/// 1. 动感 STAGE   — 疏朗大字舞台（字号 30 / 行距 16）+ 切换缩放位移
/// 2. 立体 DEPTH   — 22pt × 1.2× 多层挤出浮雕纵深厚度
/// 3. 打字机 TYPE  — 逐字弹性弹出 + 竖向高光扫描 + 底部进度光条
/// 4. 星尘 STARDUST— 压暗文字基底 + 持续向上飘散旋转的星尘光点（约 1s 淡出）
/// 5. 流沙 SAND    — 竖条切片 + 大量小方块沙粒剥落坠落
/// 6. 故障 GLITCH  — 随机脉冲触发：横向切条错位 + 红/青 RGB 分离 + 扫描线噪点
/// 7. 光绘 TRACE   — CoreText 真实字形矢量轮廓逐段描边发光动画
/// 8. 翻牌 FLAP    — 翻牌板：落定前快速轮换随机占位字，逐格翻至目标字符
/// 9. 实时PV PV    — 卡拉OK/MV 风格：逐字弹跳高亮 + 光晕粒子 + 底部进度光条
/// 10. 转轮 REEL   — 老虎机卷轴：逐字纵向滚轮快速轮转后精准停在目标字符
/// 11. 全息 HOLO   — 镭射彩虹渐变 + 横向扫描线 + 随机全息抖动 + 透视流光
struct StageLyricsView: View {
    let timeline: LyricsTimeline
    let player: AudioPlayer
    let isActivePage: Bool
    let userOffset: TimeInterval
    let showTranslation: Bool
    let showRoman: Bool
    let translationLanguage: LyricTranslationLanguage
    let romanMode: LyricRomanMode
    let style: LyricVisualStyle

    private var effectiveOffset: TimeInterval {
        timeline.offset + userOffset
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !(isActivePage && player.isPlaying))) { _ in
            let _ = player.elapsed
            let time = player.playbackTime() + effectiveOffset
            let activeSet = timeline.activeIndices(atLyricTime: time)
            let currentIdx = activeSet.min() ?? timeline.index(atLyricTime: time) ?? 0
            let rows = timeline.rows

            ZStack {
                if style == .glitch {
                    GlitchBackdropOverlay(time: time)
                        .allowsHitTesting(false)
                } else if style == .hologram {
                    HologramScanlinesOverlay(time: time)
                        .allowsHitTesting(false)
                }

                if rows.isEmpty {
                    EmptyView()
                } else {
                    focusedStage(rows: rows, currentIdx: currentIdx, time: time)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 24)
            .padding(.bottom, 76)
        }
    }

    @ViewBuilder
    private func focusedStage(rows: [LyricRow], currentIdx: Int, time: TimeInterval) -> some View {
        let currentRow = rows[min(max(currentIdx, 0), rows.count - 1)]
        let prevRow = currentIdx > 0 ? rows[currentIdx - 1] : nil
        let nextRow = currentIdx + 1 < rows.count ? rows[currentIdx + 1] : nil
        let spacing: CGFloat = style == .dynamic ? 26 : 18

        VStack(spacing: spacing) {
            Spacer(minLength: 10)

            // 上一句弱化参考（动感/打字机/翻牌/转轮保留上下层次，其余强视觉特效聚焦当前句+预告句）
            if showsPrevLine, let prevRow, !prevRow.isInterlude {
                Button {
                    TonicHaptics.tap()
                    player.seek(to: timeline.playbackTime(forLyricTime: prevRow.start))
                } label: {
                    Text(prevRow.plainText)
                        .font(.system(size: style == .dynamic ? 20 : 16, weight: .medium))
                        .foregroundStyle(Color.white.opacity(style == .dynamic ? 0.34 : 0.24))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }

            // 当前焦点主句
            Group {
                if currentRow.isInterlude {
                    StageInterludePulse(row: currentRow, time: time)
                } else {
                    VStack(spacing: 12) {
                        activeHeroLine(row: currentRow, time: time)
                            .id("\(style.rawValue)-\(currentRow.id)")

                        if let sub = subtitleText(for: currentRow) {
                            Text(sub)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.70))
                                .multilineTextAlignment(.center)
                                .transition(.opacity)
                        }
                    }
                }
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.80), value: currentRow.id)

            // 下一句预告
            if let nextRow, !nextRow.isInterlude {
                Button {
                    TonicHaptics.tap()
                    player.seek(to: timeline.playbackTime(forLyricTime: nextRow.start))
                } label: {
                    Text(nextRow.plainText)
                        .font(.system(size: style == .dynamic ? 21 : 17, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(style == .dynamic ? 0.48 : 0.40))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }

            Spacer(minLength: 10)
        }
    }

    private var showsPrevLine: Bool {
        switch style {
        case .dynamic, .depth3D, .typewriter, .flipboard, .wheel:
            return true
        default:
            return false
        }
    }

    // MARK: - 11 套风格分发

    @ViewBuilder
    private func activeHeroLine(row: LyricRow, time: TimeInterval) -> some View {
        let tokens = row.tokens
        let lineDuration = max(row.end - row.start, 0.25)
        let lineProgress = min(max((time - row.start) / lineDuration, 0), 1)

        switch style {
        case .dynamic, .classic:
            StageHeroLine(tokens: tokens, time: time, lineProgress: lineProgress, showRuby: showInlineRuby(row))
        case .depth3D:
            StageDepthLine(text: row.plainText, tokens: tokens, time: time, lineProgress: lineProgress)
        case .typewriter:
            StageTypewriterLine(tokens: tokens, time: time, lineProgress: lineProgress)
        case .stardust:
            StageStardustLine(tokens: tokens, time: time, rowID: row.id)
        case .quicksand:
            StageSandLine(tokens: tokens, time: time, rowID: row.id)
        case .glitch:
            StageGlitchLine(text: row.plainText, tokens: tokens, time: time, rowID: row.id)
        case .lightpaint:
            StageTraceLine(tokens: tokens, time: time)
        case .flipboard:
            StageFlapLine(tokens: tokens, time: time, rowID: row.id)
        case .realtimePV:
            StagePVLine(tokens: tokens, time: time, rowID: row.id, lineProgress: lineProgress)
        case .wheel:
            StageReelLine(tokens: tokens, time: time, rowID: row.id)
        case .hologram:
            StageHoloLine(tokens: tokens, time: time, lineProgress: lineProgress)
        }
    }

    private func showInlineRuby(_ row: LyricRow) -> Bool {
        showRoman && romanMode == .pinyin && row.tokens.contains { !$0.roman.isEmpty }
    }

    private func subtitleText(for row: LyricRow) -> String? {
        var parts: [String] = []
        if showRoman && romanMode == .traditional && !row.isCredit && !row.plainText.isEmpty {
            let trad = TonicScriptConverter.toTraditional(row.plainText)
            if trad != row.plainText { parts.append(trad) }
        } else if showRoman && romanMode == .pinyin && !showInlineRuby(row) && !row.roman.isEmpty {
            parts.append(row.roman)
        }
        if showTranslation && !row.translation.isEmpty {
            parts.append(
                translationLanguage == .traditional
                    ? TonicScriptConverter.toTraditional(row.translation)
                    : row.translation
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

// MARK: - 1. 动感 STAGE（字号 30 / 行距 16 疏朗突出 + 切换微缩放位移动感）

private struct StageHeroLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let lineProgress: Double
    let showRuby: Bool

    var body: some View {
        let enter = min(max(lineProgress / 0.16, 0), 1)
        let eased = 1.0 - pow(1.0 - enter, 3)

        LyricFlowLayout(spaceWidth: 9, lineSpacing: 16, alignment: .center, layoutSignature: showRuby ? 101 : 100) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                let p = token.progress(at: time)
                let pulse = sin(p * .pi)
                VStack(spacing: 3) {
                    if showRuby && !token.roman.isEmpty {
                        Text(token.roman)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.45 + 0.50 * p))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(token.text)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.38 + 0.62 * p))
                        .shadow(color: .white.opacity(0.35 * pulse), radius: 8)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .scaleEffect(CGFloat(1.0 + 0.06 * pulse))
                .offset(y: CGFloat(-2.5 * pulse))
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                )
            }
        }
        .scaleEffect(CGFloat(0.94 + 0.06 * eased))
        .offset(y: CGFloat((1 - eased) * 10))
    }
}

// MARK: - 2. 立体 DEPTH（字号 22 × 1.2×，多层偏移挤出浮雕纵深厚度）

private struct StageDepthLine: View {
    let text: String
    let tokens: [LyricToken]
    let time: TimeInterval
    let lineProgress: Double

    var body: some View {
        let enter = min(max(lineProgress / 0.18, 0), 1)
        let eased = enter * enter * (3 - 2 * enter)

        LyricFlowLayout(spaceWidth: 7, lineSpacing: 12, alignment: .center, layoutSignature: 200) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                let p = token.progress(at: time)
                ZStack {
                    // 6 层阶梯偏移挤出真实立体浮雕厚度
                    ForEach((1...6).reversed(), id: \.self) { depth in
                        let step = CGFloat(depth)
                        let shade = 0.34 - Double(depth) * 0.045
                        Text(token.text)
                            .font(.system(size: 22, weight: .black))
                            .foregroundStyle(Color(white: max(shade, 0.05)).opacity(0.85))
                            .offset(x: step * 0.9, y: step * 1.1)
                    }
                    // 顶层高光立体字面
                    Text(token.text)
                        .font(.system(size: 22, weight: .black))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.white, Color(white: 0.84)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .opacity(0.45 + 0.55 * p)
                        .shadow(color: .white.opacity(0.28 * sin(p * .pi)), radius: 4)
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                )
            }
        }
        .scaleEffect(1.2)
        .rotation3DEffect(.degrees((1 - eased) * 16.0 - 4.0), axis: (x: 1, y: -0.35, z: 0), perspective: 0.5)
    }
}

// MARK: - 3. 打字机 TYPE（逐字弹性放大淡入 + 高光竖条扫过 + 底部进度光条）

private struct StageTypewriterLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let lineProgress: Double

    var body: some View {
        VStack(spacing: 14) {
            LyricFlowLayout(spaceWidth: 7, lineSpacing: 12, alignment: .center, layoutSignature: 300) {
                ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                    let p = token.progress(at: time)
                    let popT = min(max(p * 2.4, 0), 1)
                    // 弹性放大过冲曲线（0.65 → 1.14 → 1.0）
                    let bounceScale: CGFloat = popT <= 0.001
                        ? 0.65
                        : CGFloat(1.0 + 0.16 * sin(popT * .pi) - 0.35 * (1.0 - popT))
                    let alpha = popT <= 0.001 ? 0.0 : min(1.0, popT * 1.4)

                    Text(token.text)
                        .font(.system(size: 27, weight: .bold))
                        .foregroundStyle(Color.white.opacity(alpha))
                        .scaleEffect(bounceScale)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutValue(
                            key: LyricFlowItem.self,
                            value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                        )
                }
            }
            // 高光竖条随进度扫过当前行
            .overlay {
                GeometryReader { geo in
                    let beamX = geo.size.width * CGFloat(lineProgress)
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [.clear, Color.white.opacity(0.75), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 24)
                        .blur(radius: 4)
                        .offset(x: beamX - 12)
                        .opacity(lineProgress > 0.01 && lineProgress < 0.99 ? 1 : 0)
                }
                .allowsHitTesting(false)
            }

            // 底部进度光条
            StageGlowProgressBar(progress: lineProgress, accent: .white)
        }
    }
}

// MARK: - 4. 星尘 STARDUST（压暗文字做底 + 持续向上飘散旋转的星尘光点，约 1s 淡出）

private struct StageStardustLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let rowID: Int

    var body: some View {
        LyricFlowLayout(spaceWidth: 9, lineSpacing: 14, alignment: .center, layoutSignature: 400) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                let p = token.progress(at: time)
                let emitting = p > 0.02

                Text(token.text)
                    .font(.system(size: 30, weight: .heavy))
                    // 文字压暗做底，唱过略微提亮以衬托升腾的星尘光点
                    .foregroundStyle(Color.white.opacity(0.28 + 0.34 * p))
                    .fixedSize(horizontal: true, vertical: false)
                    .overlay {
                        if emitting {
                            RisingStardustCanvas(seed: rowID &* 1009 &+ idx &* 43, time: time, intensity: 0.55 + 0.45 * p)
                                .frame(height: 68)
                                .offset(y: -18)
                                .allowsHitTesting(false)
                        }
                    }
                    .layoutValue(
                        key: LyricFlowItem.self,
                        value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                    )
            }
        }
    }
}

/// 持续从字形区域向上冒出、随机水平漂移并旋转、约 1 秒生命周期淡出的星尘画布。
private struct RisingStardustCanvas: View {
    let seed: Int
    let time: TimeInterval
    let intensity: Double

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
            let count = 12
            let lifetime = 1.05
            for i in 0..<count {
                let h1 = StageHash.unit(seed ^ (i &* 73856093))
                let h2 = StageHash.unit(seed ^ (i &* 19349663))
                let h3 = StageHash.unit(seed ^ (i &* 83492791))

                let age = (time + h1 * lifetime).truncatingRemainder(dividingBy: lifetime) / lifetime
                let alpha = sin(age * .pi) * (1.0 - age * 0.35) * intensity
                guard alpha > 0.02 else { continue }

                let startX = size.width * CGFloat(0.10 + 0.80 * h2)
                let driftX = CGFloat(sin(age * .pi * 2.0 + h3 * 6.28) * (4.0 + 7.0 * h3))
                let y = size.height * 0.72 - CGFloat(age * Double(size.height * 0.68))

                let dotSize = CGFloat(1.8 + 2.4 * h3) * CGFloat(1.0 - 0.35 * age)
                let angle = Angle(radians: age * 4.5 + h1 * 6.28)

                var copy = ctx
                copy.translateBy(x: startX + driftX, y: y)
                copy.rotate(by: angle)
                // 旋转四芒微光菱形星尘
                var diamond = Path()
                let r = dotSize * 0.65
                diamond.move(to: CGPoint(x: 0, y: -r))
                diamond.addLine(to: CGPoint(x: r * 0.75, y: 0))
                diamond.addLine(to: CGPoint(x: 0, y: r))
                diamond.addLine(to: CGPoint(x: -r * 0.75, y: 0))
                diamond.closeSubpath()
                copy.fill(diamond, with: .color(Color.white.opacity(alpha)))
            }
        }
    }
}

// MARK: - 5. 流沙 SAND（竖条切片 + 大量随机小方块沙粒飘散坠落剥落）

private struct StageSandLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let rowID: Int

    var body: some View {
        LyricFlowLayout(spaceWidth: 8, lineSpacing: 14, alignment: .center, layoutSignature: 500) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                let p = token.progress(at: time)
                let erode = max(0, min((p - 0.15) / 0.85, 1))

                ZStack {
                    // 把字切成 4 道竖条，随流沙剥落微微下沉错开
                    ForEach(0..<4, id: \.self) { slice in
                        let sliceOffset = CGFloat(slice) / 4.0
                        let sliceFall = CGFloat(erode * (2.5 + Double(slice) * 1.4))
                        Text(token.text)
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(Color.white.opacity(max(0.22, 1.0 - erode * 0.55)))
                            .offset(y: sliceFall)
                            .mask {
                                GeometryReader { geo in
                                    Rectangle()
                                        .frame(width: geo.size.width / 4.0 + 0.5)
                                        .offset(x: geo.size.width * sliceOffset)
                                }
                            }
                    }

                    // 叠加大量随机小方块沙粒向下飘散坠落
                    if p > 0.02 {
                        FallingSandCanvas(seed: rowID &* 673 &+ idx &* 29, time: time, erode: max(erode, 0.25))
                            .frame(height: 64)
                            .offset(y: 12)
                            .allowsHitTesting(false)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                )
            }
        }
    }
}

private struct FallingSandCanvas: View {
    let seed: Int
    let time: TimeInterval
    let erode: Double

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
            let count = 22
            let cycle = 0.95
            for i in 0..<count {
                let h1 = StageHash.unit(seed ^ (i &* 49979687))
                let h2 = StageHash.unit(seed ^ (i &* 15485863))
                let h3 = StageHash.unit(seed ^ (i &* 32452843))

                let t = (time * (0.85 + 0.4 * h3) + h1 * cycle).truncatingRemainder(dividingBy: cycle) / cycle
                let alpha = (1.0 - t) * erode * 0.92
                guard alpha > 0.03 else { continue }

                let x = size.width * CGFloat(h2) + CGFloat(t * (4.0 + 10.0 * (h3 - 0.35)))
                // 加速坠落（t^2 重力感）
                let y = size.height * 0.24 + CGFloat(t * t * Double(size.height * 0.72))
                let side = CGFloat(1.6 + 2.0 * h1)
                let rect = CGRect(x: x, y: y, width: side, height: side)
                let sandColor = Color(red: 1.0, green: 0.93, blue: 0.78).opacity(alpha)
                ctx.fill(Path(rect), with: .color(sandColor))
            }
        }
    }
}

// MARK: - 6. 故障 GLITCH（随机脉冲触发：横向切条错位 + 红/青 RGB 分离 + 扫描线噪点）

private struct StageGlitchLine: View {
    let text: String
    let tokens: [LyricToken]
    let time: TimeInterval
    let rowID: Int

    var body: some View {
        // 每 ~0.12s 采样一次随机脉冲，约 28% 时刻触发强烈故障切片
        let tick = Int(floor(time * 8.5))
        let burstRand = StageHash.unit(tick &* 2654435761 ^ rowID)
        let isBurst = burstRand > 0.72
        let topShift: CGFloat = isBurst ? CGFloat((StageHash.unit(tick &* 17) - 0.5) * 18.0) : 0
        let midShift: CGFloat = isBurst ? CGFloat((StageHash.unit(tick &* 31) - 0.5) * 22.0) : 0
        let botShift: CGFloat = isBurst ? CGFloat((StageHash.unit(tick &* 53) - 0.5) * 16.0) : 0
        let rgbSplit: CGFloat = isBurst ? 4.2 : 0.8

        let baseText = LyricFlowLayout(spaceWidth: 8, lineSpacing: 12, alignment: .center, layoutSignature: 600) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                let p = token.progress(at: time)
                Text(token.text)
                    .font(.system(size: 30, weight: .black))
                    .foregroundStyle(Color.white.opacity(0.32 + 0.68 * p))
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutValue(
                        key: LyricFlowItem.self,
                        value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                    )
            }
        }

        ZStack {
            // 青色通道重影
            baseText
                .colorMultiply(.cyan)
                .opacity(isBurst ? 0.82 : 0.30)
                .offset(x: -rgbSplit + topShift * 0.35, y: isBurst ? -1.2 : 0)

            // 红色通道重影
            baseText
                .colorMultiply(Color(red: 1.0, green: 0.12, blue: 0.36))
                .opacity(isBurst ? 0.82 : 0.30)
                .offset(x: rgbSplit + botShift * 0.35, y: isBurst ? 1.2 : 0)

            // 横向三段切条错位本体
            if isBurst {
                ForEach(0..<3, id: \.self) { band in
                    let shift = band == 0 ? topShift : (band == 1 ? midShift : botShift)
                    baseText
                        .offset(x: shift)
                        .mask {
                            GeometryReader { geo in
                                Rectangle()
                                    .frame(height: geo.size.height / 3.0 + 0.5)
                                    .offset(y: geo.size.height * CGFloat(band) / 3.0)
                            }
                        }
                }
            } else {
                baseText
            }
        }
    }
}

private struct GlitchBackdropOverlay: View {
    let time: TimeInterval

    var body: some View {
        let tick = Int(floor(time * 12.0))
        Canvas { ctx, size in
            // 扫描线
            let step: CGFloat = 5
            var y: CGFloat = 0
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.white.opacity(0.035)))
                y += step
            }
            // 随机噪点闪动横条
            if StageHash.unit(tick &* 97) > 0.65 {
                for i in 0..<4 {
                    let ny = size.height * CGFloat(StageHash.unit(tick &* 31 ^ i))
                    let nw = size.width * CGFloat(0.2 + 0.5 * StageHash.unit(tick &* 13 ^ i))
                    let nx = size.width * CGFloat(StageHash.unit(tick &* 7 ^ i)) * 0.5
                    let nh = CGFloat(1.5 + 2.5 * StageHash.unit(tick ^ (i &* 19)))
                    let col: Color = i.isMultiple(of: 2) ? .cyan.opacity(0.18) : .white.opacity(0.16)
                    ctx.fill(Path(CGRect(x: nx, y: ny, width: nw, height: nh)), with: .color(col))
                }
            }
        }
    }
}

// MARK: - 7. 光绘 TRACE（CoreText 提取真实字形轮廓路径，光笔逐段描边发光）

private struct StageTraceLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval

    var body: some View {
        LyricFlowLayout(spaceWidth: 8, lineSpacing: 14, alignment: .center, layoutSignature: 700) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                let p = token.progress(at: time)
                GlyphTraceView(text: token.text, fontSize: 32, progress: p)
                    .layoutValue(
                        key: LyricFlowItem.self,
                        value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                    )
            }
        }
    }
}

/// 利用 CoreText 提取单字/单词的真实矢量轮廓 `Path`，通过 `.trim(from: 0, to: progress)` 实现光笔描边。
private struct GlyphTraceView: View {
    let text: String
    let fontSize: CGFloat
    let progress: Double

    var body: some View {
        let p = min(max(progress, 0), 1)
        let outline = GlyphPathCache.path(for: text, fontSize: fontSize)

        Text(text)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(Color.white.opacity(p > 0.72 ? min(0.95, (p - 0.72) / 0.28) : 0.08))
            .fixedSize(horizontal: true, vertical: false)
            .overlay {
                if let outline {
                    ZStack {
                        // 柔和底稿轮廓
                        outline
                            .stroke(Color.white.opacity(0.16), lineWidth: 1.0)
                        // 主题色外发光描边
                        outline
                            .trim(from: 0, to: CGFloat(p))
                            .stroke(
                                TonicColor.accent.opacity(0.9),
                                style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round)
                            )
                            .blur(radius: 3.5)
                        // 亮白光笔核心描边
                        outline
                            .trim(from: 0, to: CGFloat(p))
                            .stroke(
                                Color.white,
                                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                            )
                    }
                    .allowsHitTesting(false)
                }
            }
    }
}

@MainActor
private enum GlyphPathCache {
    private final class Box: NSObject {
        let path: Path
        init(_ path: Path) { self.path = path }
    }

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 400
        return c
    }()

    static func path(for text: String, fontSize: CGFloat) -> Path? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = "\(Int(fontSize)):\(trimmed)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit.path
        }

        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        let attr = NSAttributedString(
            string: trimmed,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
        )
        let line = CTLineCreateWithAttributedString(attr)
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []

        let combined = CGMutablePath()
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRangeMake(0, count), &glyphs)
            CTRunGetPositions(run, CFRangeMake(0, count), &positions)

            let runAttrs = CTRunGetAttributes(run) as NSDictionary
            let runFont: CTFont
            if let raw = runAttrs[kCTFontAttributeName as String] {
                runFont = raw as! CTFont
            } else {
                runFont = font
            }

            for i in 0..<count {
                guard let glyphPath = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) else { continue }
                let transform = CGAffineTransform(translationX: positions[i].x, y: positions[i].y)
                combined.addPath(glyphPath, transform: transform)
            }
        }

        guard !combined.isEmpty else { return nil }
        let bounds = combined.boundingBoxOfPath
        // CoreText Y 轴向上，翻转到 SwiftUI 坐标系并归一到视图原点
        var flip = CGAffineTransform(translationX: -bounds.minX, y: bounds.maxY)
            .scaledBy(x: 1, y: -1)
        guard let normalized = combined.copy(using: &flip) else { return nil }
        let swiftPath = Path(normalized)
        cache.setObject(Box(swiftPath), forKey: key)
        return swiftPath
    }
}

// MARK: - 8. 翻牌 FLAP（翻牌板：落定前快速轮换随机占位字，逐格翻至目标字符）

private struct StageFlapLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let rowID: Int

    private static let cjkPool: [String] = [
        "风", "月", "星", "海", "夜", "光", "梦", "云", "影", "声",
        "心", "雪", "花", "雨", "雾", "城", "歌", "澜", "尘", "霜",
    ]
    private static let asciiPool: [String] = Array("ABCDEFGHJKLMNPQRSTUVWXYZ0123456789").map(String.init)

    var body: some View {
        let flipClock = Int(floor(time * 18.0))

        LyricFlowLayout(spaceWidth: 6, lineSpacing: 10, alignment: .center, layoutSignature: 800) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                let p = token.progress(at: time)
                let settled = p >= 0.82
                let flipping = p > 0.02 && !settled

                let displayText: String = {
                    guard flipping else { return token.text }
                    let isASCII = token.text.unicodeScalars.allSatisfy { $0.isASCII }
                    if isASCII {
                        let count = min(max(token.text.count, 1), 4)
                        return (0..<count).map { c in
                            let pick = abs(flipClock &* 7 &+ idx &* 13 &+ c &* 29 &+ rowID) % Self.asciiPool.count
                            return Self.asciiPool[pick]
                        }.joined()
                    }
                    let pick = abs(flipClock &* 11 &+ idx &* 17 &+ rowID) % Self.cjkPool.count
                    return Self.cjkPool[pick]
                }()

                let phaseFrac = (time * 18.0).truncatingRemainder(dividingBy: 1.0)
                let flapAngle: Double = flipping ? (phaseFrac - 0.5) * -76.0 : 0

                Text(displayText)
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(settled ? 1.0 : (flipping ? 0.86 : 0.35)))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(settled ? 0.14 : 0.09))
                            .overlay {
                                Rectangle().fill(Color.black.opacity(0.50)).frame(height: 1)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
                            }
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .rotation3DEffect(.degrees(flapAngle), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                    .layoutValue(
                        key: LyricFlowItem.self,
                        value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                    )
            }
        }
    }
}

// MARK: - 9. 实时PV PV（卡拉OK/MV 风格：逐字高亮放大弹跳 + 光晕粒子 + 底部进度光条）

private struct StagePVLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let rowID: Int
    let lineProgress: Double

    var body: some View {
        VStack(spacing: 16) {
            LyricFlowLayout(spaceWidth: 9, lineSpacing: 14, alignment: .center, layoutSignature: 900) {
                ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                    let p = token.progress(at: time)
                    let singing = p > 0.01 && p < 0.99
                    let bounce = sin(p * .pi)
                    let scale = CGFloat(1.0 + (singing ? 0.18 * bounce : 0.0))

                    Text(token.text)
                        .font(.system(size: 32, weight: .black))
                        .foregroundStyle(singing ? TonicColor.accent : Color.white.opacity(p >= 0.99 ? 1.0 : 0.34))
                        .shadow(color: (singing ? TonicColor.accent : .white).opacity(0.65 * bounce), radius: 12)
                        .scaleEffect(scale)
                        .offset(y: CGFloat(-5.0 * bounce))
                        .fixedSize(horizontal: true, vertical: false)
                        .overlay {
                            if singing {
                                RisingStardustCanvas(seed: rowID &* 401 &+ idx &* 19, time: time * 1.4, intensity: 0.9)
                                    .frame(height: 54)
                                    .allowsHitTesting(false)
                            }
                        }
                        .layoutValue(
                            key: LyricFlowItem.self,
                            value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                        )
                }
            }

            // 整句 MV 底部进度光条
            StageGlowProgressBar(progress: lineProgress, accent: TonicColor.accent)
        }
    }
}

// MARK: - 10. 转轮 REEL（老虎机/卷轴：逐字纵向滚轮快速轮转后精准停在目标字符）

private struct StageReelLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let rowID: Int

    private static let reelSymbols: [String] = [
        "音", "律", "节", "拍", "光", "影", "风", "月", "星", "辰",
        "海", "浪", "云", "端", "梦", "境", "回", "声", "流", "年",
    ]

    var body: some View {
        LyricFlowLayout(spaceWidth: 6, lineSpacing: 10, alignment: .center, layoutSignature: 1000) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                let p = token.progress(at: time)
                let spinProgress = min(max(p * 1.45, 0), 1)
                let settled = spinProgress >= 0.96
                // 减速曲线（easeOutCubic）：起初飞速滚转，末尾平顺刹停在目标字上
                let decel = 1.0 - pow(1.0 - spinProgress, 3)
                let totalTurns = 5.0
                let pos = decel * totalTurns
                let frac = pos.truncatingRemainder(dividingBy: 1.0)
                let stepIdx = Int(floor(pos))

                let currentGlyph: String = settled
                    ? token.text
                    : Self.reelSymbols[abs(stepIdx &* 3 &+ idx &* 7 &+ rowID) % Self.reelSymbols.count]
                let nextGlyph: String = (stepIdx + 1 >= Int(totalTurns))
                    ? token.text
                    : Self.reelSymbols[abs((stepIdx + 1) &* 3 &+ idx &* 7 &+ rowID) % Self.reelSymbols.count]

                let cellH: CGFloat = 38
                ZStack {
                    if settled {
                        Text(token.text)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(Color.white)
                    } else if p <= 0.01 {
                        Text(token.text)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.28))
                    } else {
                        Text(currentGlyph)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.88))
                            .offset(y: -CGFloat(frac) * cellH)
                        Text(nextGlyph)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.88))
                            .offset(y: (1.0 - CGFloat(frac)) * cellH)
                    }
                }
                .frame(minWidth: 26, height: cellH)
                .padding(.horizontal, 4)
                .clipped()
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.white.opacity(settled ? 0.24 : 0.12), lineWidth: 0.8)
                        }
                )
                .fixedSize(horizontal: true, vertical: false)
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                )
            }
        }
    }
}

// MARK: - 11. 全息 HOLO（彩虹镭射渐变 + 横向扫描线 + 随机全息抖动 + 轻微透视倾斜与流光）

private struct StageHoloLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let lineProgress: Double

    var body: some View {
        let phase = CGFloat(0.5 + 0.5 * sin(time * 2.1))
        let tick = Int(floor(time * 14.0))
        let holoJitter = StageHash.unit(tick &* 131) > 0.80
        let flickerAlpha = holoJitter ? 0.72 : 1.0
        let jitterX: CGFloat = holoJitter ? CGFloat((StageHash.unit(tick &* 41) - 0.5) * 4.5) : 0

        let laserGradient = LinearGradient(
            colors: [
                Color(red: 0.34, green: 0.98, blue: 1.0),
                Color(red: 0.66, green: 0.54, blue: 1.0),
                Color(red: 1.0, green: 0.44, blue: 0.82),
                Color(red: 1.0, green: 0.92, blue: 0.54),
                Color(red: 0.34, green: 0.98, blue: 1.0),
            ],
            startPoint: UnitPoint(x: phase * 0.5, y: 0),
            endPoint: UnitPoint(x: 0.5 + phase * 0.5, y: 1)
        )

        let bodyFlow = LyricFlowLayout(spaceWidth: 8, lineSpacing: 12, alignment: .center, layoutSignature: 1100) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                let p = token.progress(at: time)
                Text(token.text)
                    .font(.system(size: 31, weight: .heavy))
                    .foregroundStyle(laserGradient)
                    .opacity(0.30 + 0.70 * p)
                    .shadow(color: Color.cyan.opacity(0.45 * p), radius: 8)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutValue(
                        key: LyricFlowItem.self,
                        value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                    )
            }
        }

        VStack(spacing: -2) {
            bodyFlow
                .opacity(flickerAlpha)
                .offset(x: jitterX)
                .rotation3DEffect(.degrees(6.0), axis: (x: 0.4, y: 1.0, z: 0), perspective: 0.55)
            // 底部全息投影倒影
            bodyFlow
                .scaleEffect(x: 1, y: -0.55)
                .opacity(0.18 * flickerAlpha)
                .blur(radius: 2.2)
                .allowsHitTesting(false)
        }
    }
}

private struct HologramScanlinesOverlay: View {
    let time: TimeInterval

    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 4
            var y: CGFloat = CGFloat((time * 18).truncatingRemainder(dividingBy: Double(step)))
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Color.cyan.opacity(0.032)))
                y += step
            }
            // 缓慢上扫的全息流光带
            let sweepY = size.height * CGFloat((time * 0.18).truncatingRemainder(dividingBy: 1.0))
            let band = CGRect(x: 0, y: sweepY - 30, width: size.width, height: 60)
            ctx.fill(
                Path(band),
                with: .linearGradient(
                    Gradient(colors: [.clear, Color.cyan.opacity(0.06), .clear]),
                    startPoint: CGPoint(x: 0, y: band.minY),
                    endPoint: CGPoint(x: 0, y: band.maxY)
                )
            )
        }
    }
}

// MARK: - 公共组件：底部进度光条、确定性哈希、间奏脉冲

private struct StageGlowProgressBar: View {
    let progress: Double
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width * CGFloat(min(max(progress, 0), 1))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.12))
                    .frame(height: 3)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.35), accent, .white],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(w, 8), height: 3)
                    .shadow(color: accent.opacity(0.85), radius: 7)
            }
        }
        .frame(maxWidth: 230, maxHeight: 4)
    }
}

private enum StageHash {
    static func unit(_ value: Int) -> Double {
        var x = UInt64(bitPattern: Int64(value))
        x ^= x >> 33
        x &*= 0xff51afd7ed558ccd
        x ^= x >> 33
        x &*= 0xc4ceb9fe1a85ec53
        x ^= x >> 33
        return Double(x & 0xFFFF) / 65535.0
    }
}

private struct StageInterludePulse: View {
    let row: LyricRow
    let time: TimeInterval

    var body: some View {
        let total = max(row.end - row.start, 0.1)
        let frac = min(max((time - row.start) / total, 0), 1)
        HStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { i in
                let lit = min(max(frac * 3.0 - Double(i), 0), 1)
                let pulse = 1.0 + 0.14 * sin(time * 3.2 - Double(i) * 0.7)
                Circle()
                    .fill(Color.white.opacity(0.25 + 0.75 * lit))
                    .frame(width: 12, height: 12)
                    .scaleEffect(CGFloat(pulse))
            }
        }
        .padding(.vertical, 16)
    }
}
