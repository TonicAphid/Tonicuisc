import CoreText
import SwiftUI
import TonicCore
import TonicDesign

/// 独立舞台式动态歌词引擎（驱动除「普通」原版滚动之外的 11 套动态歌词渲染风格）。
///
/// 效果、参数、粒子物理、缓动曲线与出场/入场动画均严格对照原版实现：
/// 1. 动感 STAGE    — 疏朗大字舞台（30pt / 行距 16）+ 320ms 切换滑入缩放
/// 2. 立体 DEPTH    — 左对齐浮雕纵深（22×1.2pt）+ 多层挤出厚度 + 1400ms 视角漂移
/// 3. 打字机 TYPE   — 等宽动能敲击（easeOutBack 2.6）+ 撞击闪框 + 残影 + 光标平滑追随 + 关键词主题色 + 整行微震缩放
/// 4. 星尘 STARDUST — 0.30 暗底 + 4s 主题色流光扫过 + 放射光晕/十字星芒升腾粒子 + 演唱位置呼吸光球
/// 5. 流沙 SAND     — 竖条剥落蚀刻 + 重力加速度沙粒飘落散失
/// 6. 故障 GLITCH   — 2.3s 周期脉冲 + 6 段横向切片错位 + 红/青 RGB 分离 + 4 块数字噪点条 + 入场扫描线
/// 7. 光绘 TRACE    — CoreText 真实字形轮廓矢量描边 + 双层霓虹光笔 + 笔尖光斑 + 描完渐显填充
/// 8. 翻牌 FLAP     — 机场翻牌板（字号 25 / 格高 35）+ 24ms 错峰 90ms 3D 翻页 + 确认翻牌点亮
/// 9. 实时PV PV     — 关键词 1.3× 放大 + 取景框角标 + 底部进度指针 + 平行四边形横幅 + 三变体弹入与残影 + 印章爆闪
/// 10. 转轮 REEL    — 圆角金属玻璃窗 + 40ms 错峰纵向滚轮（easeOutBack 1.1）+ 演唱时刻微弹（1.8）点亮
/// 11. 全息 HOLO    — 2.6s 全息抖动闪烁 + 320ms 垂直扫描揭幕激光线 + 蓝图暗底 + 密集滚动扫描线 + 逐字扫描光带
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
                    HologramBackdropOverlay(time: time)
                        .allowsHitTesting(false)
                }

                if !rows.isEmpty {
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
        let clampedIdx = min(max(currentIdx, 0), rows.count - 1)
        let currentRow = rows[clampedIdx]
        let prevRow = clampedIdx > 0 ? rows[clampedIdx - 1] : nil
        let nextRow = clampedIdx + 1 < rows.count ? rows[clampedIdx + 1] : nil
        let isLeftAligned = (style == .depth3D)
        let hAlign: HorizontalAlignment = isLeftAligned ? .leading : .center
        let textAlign: TextAlignment = isLeftAligned ? .leading : .center
        let spacing: CGFloat = style == .dynamic ? 26 : 18

        VStack(alignment: hAlign, spacing: spacing) {
            Spacer(minLength: 10)

            // 上一句弱化参考
            if showsPrevLine, let prevRow, !prevRow.isInterlude {
                Button {
                    TonicHaptics.tap()
                    player.seek(to: timeline.playbackTime(forLyricTime: prevRow.start))
                } label: {
                    Text(prevRow.plainText)
                        .font(.system(size: style == .dynamic ? 20 : 16, weight: .medium))
                        .foregroundStyle(Color.white.opacity(style == .dynamic ? 0.34 : 0.24))
                        .multilineTextAlignment(textAlign)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: isLeftAligned ? .leading : .center)
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }

            // 当前焦点主句
            Group {
                if currentRow.isInterlude {
                    StageInterludePulse(row: currentRow, time: time)
                        .frame(maxWidth: .infinity, alignment: isLeftAligned ? .leading : .center)
                } else {
                    VStack(alignment: hAlign, spacing: 12) {
                        activeHeroLine(row: currentRow, time: time)
                            .id("\(style.rawValue)-\(currentRow.id)")
                            .transition(lineTransition)

                        if let sub = subtitleText(for: currentRow) {
                            Text(sub)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.70))
                                .multilineTextAlignment(textAlign)
                                .frame(maxWidth: .infinity, alignment: isLeftAligned ? .leading : .center)
                                .transition(.opacity)
                        }
                    }
                }
            }
            .animation(lineAnimation, value: currentRow.id)

            // 下一句预告
            if let nextRow, !nextRow.isInterlude {
                Button {
                    TonicHaptics.tap()
                    player.seek(to: timeline.playbackTime(forLyricTime: nextRow.start))
                } label: {
                    Text(nextRow.plainText)
                        .font(.system(size: style == .dynamic ? 21 : 17, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(style == .dynamic ? 0.48 : 0.40))
                        .multilineTextAlignment(textAlign)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: isLeftAligned ? .leading : .center)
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

    private var lineAnimation: Animation {
        switch style {
        case .dynamic:
            return .easeOut(duration: 0.32)
        case .depth3D:
            return .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.65)
        case .typewriter, .glitch:
            return .easeOut(duration: 0.12)
        case .stardust:
            return .easeOut(duration: 0.42)
        case .quicksand:
            return .easeOut(duration: 0.24)
        case .realtimePV, .hologram:
            return .easeOut(duration: 0.22)
        default:
            return .easeOut(duration: 0.20)
        }
    }

    private var lineTransition: AnyTransition {
        switch style {
        case .dynamic:
            return .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(y: 12)),
                removal: .opacity.combined(with: .offset(y: -12))
            )
        case .hologram:
            return .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 6)),
                removal: .opacity.combined(with: .offset(y: -14))
            )
        default:
            return .opacity
        }
    }

    // MARK: - 11 套风格分发

    @ViewBuilder
    private func activeHeroLine(row: LyricRow, time: TimeInterval) -> some View {
        let tokens = row.tokens
        let timeMs = time * 1000.0
        let startMs = row.start * 1000.0
        let endMs = max(row.end * 1000.0, startMs + 250.0)
        let lineProgress = StageMath.clamp((timeMs - startMs) / max(endMs - startMs, 1.0))

        switch style {
        case .dynamic, .classic:
            StageHeroLine(tokens: tokens, time: time, lineProgress: lineProgress, showRuby: showInlineRuby(row))
        case .depth3D:
            StageDepthLine(tokens: tokens, time: time, startMs: startMs, timeMs: timeMs)
        case .typewriter:
            StageTypewriterLine(tokens: tokens, startMs: startMs, endMs: endMs, timeMs: timeMs)
        case .stardust:
            StageStardustLine(tokens: tokens, time: time, startMs: startMs, timeMs: timeMs, rowID: row.id)
        case .quicksand:
            StageSandLine(tokens: tokens, time: time, startMs: startMs, timeMs: timeMs, rowID: row.id)
        case .glitch:
            StageGlitchLine(tokens: tokens, startMs: startMs, timeMs: timeMs, time: time, rowID: row.id)
        case .lightpaint:
            StageTraceLine(tokens: tokens, time: time, timeMs: timeMs)
        case .flipboard:
            StageFlapLine(rowText: row.plainText, tokens: tokens, startMs: startMs, timeMs: timeMs)
        case .realtimePV:
            StagePVLine(tokens: tokens, startMs: startMs, endMs: endMs, timeMs: timeMs)
        case .wheel:
            StageReelLine(tokens: tokens, startMs: startMs, timeMs: timeMs)
        case .hologram:
            StageHoloLine(tokens: tokens, startMs: startMs, timeMs: timeMs)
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

// MARK: - 1. 动感 STAGE（lc3.java：30pt 粗体、16pt 行距、320ms 滑入缩放）

private struct StageHeroLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let lineProgress: Double
    let showRuby: Bool

    var body: some View {
        let enter = StageMath.easeOutCubic(lineProgress / 0.16)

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
                        .shadow(color: .white.opacity(0.32 * pulse), radius: 8)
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
        .scaleEffect(CGFloat(0.94 + 0.06 * enter))
        .offset(y: CGFloat((1.0 - enter) * 10.0))
    }
}

// MARK: - 2. 立体 DEPTH（z83.java + vd3.b：左对齐 22×1.2pt 浮雕纵深 + 1400ms 视角漂移）

private struct StageDepthLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let startMs: Double
    let timeMs: Double

    var body: some View {
        let drift = StageMath.easeOutCubic((timeMs - startMs) / 1400.0)
        let tiltX = (1.0 - drift) * 14.0 - 3.0
        let tiltY = (1.0 - drift) * -8.0

        LyricFlowLayout(spaceWidth: 7, lineSpacing: 12, alignment: .leading, layoutSignature: 200) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                let p = token.progress(at: time)
                ZStack {
                    ForEach((1...6).reversed(), id: \.self) { depth in
                        let step = CGFloat(depth)
                        let shade = max(0.34 - Double(depth) * 0.045, 0.05)
                        Text(token.text)
                            .font(.system(size: 22, weight: .black))
                            .foregroundStyle(Color(white: shade).opacity(0.88))
                            .offset(x: step * 0.9, y: step * 1.15)
                    }
                    Text(token.text)
                        .font(.system(size: 22, weight: .black))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.white, Color(white: 0.85)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .opacity(0.45 + 0.55 * p)
                        .shadow(color: Color.white.opacity(0.28 * sin(p * .pi)), radius: 4)
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                )
            }
        }
        .scaleEffect(1.2, anchor: .leading)
        .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
        .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
    }
}

// MARK: - 3. 打字机 TYPE（da3.e + y93：等宽动能敲击 + 撞击闪框 + 残影 + 光标 + 关键词主题色）

private struct StageTypewriterLine: View {
    let tokens: [LyricToken]
    let startMs: Double
    let endMs: Double
    let timeMs: Double

    var body: some View {
        let glyphs = StageGlyph.flatten(tokens)
        let emphasisTokenIdx = StageMath.emphasisTokenIndex(tokens)
        let lineSpan = max(endMs - startMs, 1.0)
        let lineProgress = StageMath.clamp((timeMs - startMs) / lineSpan)
        let lineZoom = 1.0 + StageMath.easeOutCubic(lineProgress) * 0.04
        let baseTilt = StageMath.signedRand(salt: 2, seed: Int64(startMs)) * 1.5

        // 计算最新已敲击的字符索引及敲击后经过的毫秒数，驱动整行微震
        let lastTypedIdx = glyphs.lastIndex { timeMs >= $0.startMs }
        let sinceLastHit: Double = {
            guard let idx = lastTypedIdx else { return 999.0 }
            return max(timeMs - glyphs[idx].startMs, 0.0)
        }()
        let recoilRaw = (lastTypedIdx != nil && sinceLastHit < 110.0) ? StageMath.clamp(1.0 - sinceLastHit / 110.0) : 0.0
        let recoilY = recoilRaw * recoilRaw * 1.4
        let caretIdx = (lastTypedIdx ?? -1) + 1
        let preRollAlpha = StageMath.clamp((timeMs - (startMs - 160.0)) / 120.0)

        LyricFlowLayout(spaceWidth: 6, lineSpacing: 12, alignment: .center, layoutSignature: 300) {
            ForEach(glyphs) { glyph in
                TypewriterGlyphView(
                    glyph: glyph,
                    timeMs: timeMs,
                    lineStartMs: startMs,
                    isEmphasis: glyph.tokenIndex == emphasisTokenIdx,
                    showsCaret: glyph.index == caretIdx && preRollAlpha > 0.05
                )
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: glyph.spaceAfter, breakAfter: glyph.breakAfter)
                )
            }
        }
        .opacity(preRollAlpha)
        .scaleEffect(CGFloat(lineZoom))
        .rotationEffect(.degrees(baseTilt))
        .offset(y: CGFloat(recoilY))
    }
}

private struct TypewriterGlyphView: View {
    let glyph: StageGlyph
    let timeMs: Double
    let lineStartMs: Double
    let isEmphasis: Bool
    let showsCaret: Bool

    var body: some View {
        let elapsed = timeMs - glyph.startMs
        let typed = elapsed >= 0
        let enterT = StageMath.clamp(elapsed / 150.0)
        let backI = 1.0 - StageMath.easeOutBack(enterT, overshoot: 2.6)
        let seed = Int64(glyph.index) * 31 + Int64(lineStartMs)
        let angle = StageMath.signedRand(salt: 5, seed: seed) * 2.4
        let jitterY = StageMath.signedRand(salt: 6, seed: seed) * 0.7

        let fontH: CGFloat = 34.0
        let offsetY = CGFloat(jitterY - fontH * 0.20 * backI)
        let scale = CGFloat(1.0 + 0.60 * backI)
        let glyphColor: Color = isEmphasis ? StageMath.mixRGB(StageMath.accentRGB, StageMath.whiteRGB, amount: 0.30) : .white

        // 220ms 撞击闪框
        let flashActive = typed && elapsed < 220.0
        let flashT = flashActive ? elapsed / 220.0 : 1.0
        let flashScale = CGFloat(0.90 + StageMath.easeOutCubic(flashT) * 0.35)
        let flashAlpha = flashActive ? (1.0 - flashT) * 0.30 : 0.0

        // 480ms 残影拖尾
        let ghostT = StageMath.easeOutCubic(elapsed / 480.0)
        let ghostAlpha = (typed && ghostT < 1.0) ? (1.0 - ghostT) * 0.50 : 0.0

        // 光标呼吸
        let caretBlink = showsCaret ? (0.55 + 0.45 * sin(timeMs / 160.0)) : 0.0

        ZStack(alignment: .leading) {
            // 撞击闪框背景
            if flashActive {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(TonicColor.accent.opacity(flashAlpha))
                    .scaleEffect(flashScale)
                    .allowsHitTesting(false)
            }

            // 残影
            if ghostAlpha > 0.01 {
                Text(glyph.text)
                    .font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .foregroundStyle(TonicColor.accent.opacity(ghostAlpha))
                    .offset(x: 1.5, y: offsetY + 0.5)
                    .scaleEffect(scale)
                    .rotationEffect(.degrees(angle))
                    .allowsHitTesting(false)
            }

            // 主字符
            Text(glyph.text)
                .font(.system(size: 30, weight: .semibold, design: .monospaced))
                .foregroundStyle(glyphColor.opacity(typed ? 1.0 : 0.0))
                .offset(y: offsetY)
                .scaleEffect(scale)
                .rotationEffect(.degrees(angle))

            // 跟随光标
            if showsCaret {
                RoundedRectangle(cornerRadius: 1)
                    .fill(TonicColor.accent.opacity(caretBlink))
                    .frame(width: 2.5, height: 28)
                    .offset(x: -1)
                    .shadow(color: TonicColor.accent.opacity(0.65 * caretBlink), radius: 5)
                    .allowsHitTesting(false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 4. 星尘 STARDUST（vd3.A + a06 + ub3：0.30 暗底 + 流光扫过 + 放射光晕/十字星芒 + 呼吸光球）

private struct StageStardustLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let startMs: Double
    let timeMs: Double
    let rowID: Int

    var body: some View {
        let shimmerPhase = CGFloat((timeMs.truncatingRemainder(dividingBy: 4000.0)) / 4000.0)
        let shimmerMid = StageMath.mixRGB(StageMath.whiteRGB, StageMath.accentRGB, amount: 0.70)
        let shimmerGrad = LinearGradient(
            colors: [.white, shimmerMid, .white],
            startPoint: UnitPoint(x: shimmerPhase * 2.0 - 1.0, y: 0.25),
            endPoint: UnitPoint(x: shimmerPhase * 2.0, y: 0.25)
        )

        LyricFlowLayout(spaceWidth: 9, lineSpacing: 14, alignment: .center, layoutSignature: 400) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                let p = token.progress(at: time)
                let tokenStartMs = token.start * 1000.0
                let tokenEndMs = max(token.end * 1000.0, tokenStartMs + 1.0)
                let isCurrent = timeMs >= tokenStartMs && timeMs < tokenEndMs

                ZStack {
                    // 0.30 透明度暗底
                    Text(token.text)
                        .font(.system(size: 31, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.30))

                    // 流光扫过已唱部分
                    if p > 0.001 {
                        Text(token.text)
                            .font(.system(size: 31, weight: .bold))
                            .foregroundStyle(shimmerGrad)
                            .mask(alignment: .leading) {
                                GeometryReader { geo in
                                    Rectangle().frame(width: geo.size.width * CGFloat(p))
                                }
                            }
                    }

                    // 升腾星尘光晕与十字星芒
                    if p > 0.001 {
                        StardustParticleCanvas(
                            tokenStartMs: tokenStartMs,
                            tokenEndMs: tokenEndMs,
                            timeMs: timeMs,
                            seedBase: Int64(rowID) * 10007 + Int64(idx) * 131 + Int64(startMs),
                            isCurrent: isCurrent,
                            cursorFraction: p
                        )
                        .frame(height: 86)
                        .offset(y: -18)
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

private struct StardustParticleCanvas: View {
    let tokenStartMs: Double
    let tokenEndMs: Double
    let timeMs: Double
    let seedBase: Int64
    let isCurrent: Bool
    let cursorFraction: Double

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
            let durationMs = max(tokenEndMs - tokenStartMs, 1.0)
            let count = min(max(Int(durationMs / 70.0), 3), 12)

            for i in 0..<count {
                let seed = seedBase + Int64(i) * 17
                let frac = (Double(i) + 0.5) / Double(count)
                let spawnMs = tokenStartMs + durationMs * frac
                let age = timeMs - spawnMs
                let lifetime = (StageMath.signedRand(salt: 4, seed: seed) + 1.0) * 125.0 + 750.0
                guard age >= 0 && age <= lifetime else { continue }

                let p = age / lifetime
                let inv = 1.0 - p
                let ease = 1.0 - inv * inv

                let baseX = size.width * CGFloat(0.08 + 0.84 * frac)
                let baseY = size.height * (0.64 + CGFloat(StageMath.signedRand(salt: 1, seed: seed) * 0.14))
                let driftX = StageMath.signedRand(salt: 2, seed: seed) * 22.0
                let riseY = -((StageMath.signedRand(salt: 3, seed: seed) + 1.0) * 18.0 + 16.0)

                let cx = baseX + CGFloat(driftX * ease)
                let cy = baseY + CGFloat(riseY * ease)

                let twinkle = 0.60 + 0.40 * sin(age / 65.0 + StageMath.signedRand(salt: 8, seed: seed) * 6.28)
                let fadeIn = min(age / 60.0, 1.0)
                let alpha = fadeIn * inv * sqrt(inv) * twinkle
                guard alpha > 0.01 else { continue }

                let rBase = (StageMath.signedRand(salt: 5, seed: seed) + 1.0) * 1.1 + 1.4
                let r = rBase * (1.0 - p * 0.55)
                let tintMix = (StageMath.signedRand(salt: 7, seed: seed) + 1.0) * 0.5 * 0.80
                let pColor = StageMath.mixRGB(StageMath.whiteRGB, StageMath.accentRGB, amount: tintMix)

                // 放射光晕
                let haloR = CGFloat(r * 3.2)
                let center = CGPoint(x: cx, y: cy)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: cx - haloR, y: cy - haloR, width: haloR * 2, height: haloR * 2)),
                    with: .radialGradient(
                        Gradient(colors: [pColor.opacity(0.55 * alpha), .clear]),
                        center: center,
                        startRadius: 0,
                        endRadius: haloR
                    )
                )

                // 十字星芒（80% 概率）
                if StageMath.signedRand(salt: 6, seed: seed) > -0.60 {
                    let arm = CGFloat(r * 3.0)
                    var cross = Path()
                    cross.move(to: CGPoint(x: cx - arm, y: cy))
                    cross.addLine(to: CGPoint(x: cx + arm, y: cy))
                    cross.move(to: CGPoint(x: cx, y: cy - arm))
                    cross.addLine(to: CGPoint(x: cx, y: cy + arm))
                    ctx.stroke(
                        cross,
                        with: .color(pColor.opacity(alpha)),
                        style: StrokeStyle(lineWidth: CGFloat(max(r * 0.45, 0.7)), lineCap: .round)
                    )
                }

                // 白色核心
                let coreR = CGFloat(r * 0.75)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: cx - coreR, y: cy - coreR, width: coreR * 2, height: coreR * 2)),
                    with: .color(Color.white.opacity(alpha))
                )
            }

            // 演唱位置呼吸光球
            if isCurrent {
                let cx = size.width * CGFloat(StageMath.clamp(cursorFraction))
                let cy = size.height * 0.62
                let pulse = 0.86 + 0.14 * sin(timeMs / 90.0)
                let glowR = CGFloat(17.0 * pulse)
                let center = CGPoint(x: cx, y: cy)
                let midTint = StageMath.mixRGB(StageMath.whiteRGB, StageMath.accentRGB, amount: 0.70)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: cx - glowR, y: cy - glowR, width: glowR * 2, height: glowR * 2)),
                    with: .radialGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.85),
                            midTint.opacity(0.40),
                            .clear,
                        ]),
                        center: center,
                        startRadius: 0,
                        endRadius: glowR
                    )
                )
                ctx.fill(
                    Path(ellipseIn: CGRect(x: cx - 2.2, y: cy - 2.2, width: 4.4, height: 4.4)),
                    with: .color(.white)
                )
            }
        }
    }
}

// MARK: - 5. 流沙 SAND（x83.c：竖条剥落蚀刻 + 重力加速度沙粒飘落散失）

private struct StageSandLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let startMs: Double
    let timeMs: Double
    let rowID: Int

    var body: some View {
        let enter = StageMath.easeOutCubic((timeMs - (startMs - 160.0)) / 240.0)

        LyricFlowLayout(spaceWidth: 8, lineSpacing: 14, alignment: .center, layoutSignature: 500) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                SandTokenView(
                    text: token.text,
                    progress: token.progress(at: time),
                    time: time,
                    seed: rowID &* 673 &+ idx &* 29
                )
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                )
            }
        }
        .opacity(enter)
    }
}

private struct SandTokenView: View {
    let text: String
    let progress: Double
    let time: TimeInterval
    let seed: Int

    var body: some View {
        let erode = StageMath.clamp((progress - 0.14) / 0.86)

        ZStack {
            ForEach(0..<4, id: \.self) { slice in
                let sliceOffset = CGFloat(slice) / 4.0
                let sliceFall = CGFloat(erode * (2.8 + Double(slice) * 1.5))
                Text(text)
                    .font(.system(size: 31, weight: .bold))
                    .foregroundStyle(Color.white.opacity(max(0.24, 1.0 - erode * 0.52)))
                    .offset(y: sliceFall)
                    .mask {
                        GeometryReader { geo in
                            Rectangle()
                                .frame(width: geo.size.width / 4.0 + 0.5)
                                .offset(x: geo.size.width * sliceOffset)
                        }
                    }
            }

            if progress > 0.02 {
                FallingSandCanvas(seed: seed, time: time, erode: max(erode, 0.25))
                    .frame(height: 68)
                    .offset(y: 12)
                    .allowsHitTesting(false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct FallingSandCanvas: View {
    let seed: Int
    let time: TimeInterval
    let erode: Double

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
            let count = 24
            let cycle = 0.95
            for i in 0..<count {
                let h1 = StageMath.unitHash(seed ^ (i &* 49979687))
                let h2 = StageMath.unitHash(seed ^ (i &* 15485863))
                let h3 = StageMath.unitHash(seed ^ (i &* 32452843))

                let t = (time * (0.85 + 0.42 * h3) + h1 * cycle).truncatingRemainder(dividingBy: cycle) / cycle
                let alpha = (1.0 - t) * erode * 0.92
                guard alpha > 0.03 else { continue }

                let x = size.width * CGFloat(h2) + CGFloat(t * (4.0 + 10.0 * (h3 - 0.35)))
                let y = size.height * 0.24 + CGFloat(t * t * Double(size.height * 0.72))
                let side = CGFloat(1.5 + 2.1 * h1)
                let sandColor = Color(red: 1.0, green: 0.93, blue: 0.78).opacity(alpha)
                ctx.fill(Path(CGRect(x: x, y: y, width: side, height: side)), with: .color(sandColor))
            }
        }
    }
}

// MARK: - 6. 故障 GLITCH（x83.b + f + g + h + q83：2.3s 周期脉冲 + 6 段切片 + RGB 分离 + 噪点条）

private struct StageGlitchLine: View {
    let tokens: [LyricToken]
    let startMs: Double
    let timeMs: Double
    let time: TimeInterval
    let rowID: Int

    private static let cyanSplit = Color(red: 0.0, green: 0.94, blue: 1.0)
    private static let redSplit = Color(red: 1.0, green: 0.09, blue: 0.33)

    var body: some View {
        let j6 = startMs - 160.0
        let entryBurst = 1.0 - StageMath.clamp((timeMs - j6) / 380.0)
        let burstTick = Int64(timeMs / 45.0)
        let cycleBurst = glitchBurstIntensity(timeMs: timeMs, seedBase: Int64(startMs))
        let intensity = max(entryBurst, cycleBurst)
        let sliceCount = intensity > 0.05 ? 6 : 1
        let rgbSplit = CGFloat(4.0 * intensity)
        let rgbAlpha = 0.60 * intensity

        // 入场扫光线垂直缩放
        let scanT = StageMath.clamp((timeMs - j6) / 160.0)
        let scanInv = 1.0 - scanT
        let scaleY = CGFloat(scanT >= 1.0 ? 1.0 : ((1.0 - scanInv * scanInv) * 0.965 + 0.035))

        let baseFlow = LyricFlowLayout(spaceWidth: 8, lineSpacing: 13, alignment: .center, layoutSignature: 600) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                GlitchTokenView(
                    token: token,
                    index: idx,
                    time: time,
                    timeMs: timeMs,
                    lineIntensity: intensity,
                    cyanSplit: Self.cyanSplit,
                    redSplit: Self.redSplit
                )
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                )
            }
        }

        ZStack {
            if sliceCount == 1 {
                baseFlow
            } else {
                ForEach(0..<6, id: \.self) { band in
                    let r = StageMath.signedRand(salt: 1, seed: Int64(band) * 7 + burstTick * 31 + Int64(rowID))
                    let shift = abs(r) > 0.30 ? CGFloat(r * 14.0 * intensity) : 0

                    ZStack {
                        if rgbAlpha > 0.01 && rgbSplit > 0.1 {
                            baseFlow
                                .colorMultiply(Self.cyanSplit)
                                .opacity(rgbAlpha)
                                .offset(x: shift - rgbSplit)
                            baseFlow
                                .colorMultiply(Self.redSplit)
                                .opacity(rgbAlpha)
                                .offset(x: shift + rgbSplit)
                        }
                        baseFlow.offset(x: shift)
                    }
                    .mask {
                        GeometryReader { geo in
                            let h = geo.size.height / 6.0
                            Rectangle()
                                .frame(height: h + 0.6)
                                .offset(y: h * CGFloat(band))
                        }
                    }
                }
            }

            // 数字噪点块（x83.f）
            if intensity > 0.30 {
                GlitchArtifactBars(intensity: intensity, tick: burstTick, seed: Int64(startMs) + 5)
                    .allowsHitTesting(false)
            }
        }
        .scaleEffect(x: 1.0, y: scaleY)
    }

    private func glitchBurstIntensity(timeMs: Double, seedBase: Int64) -> Double {
        guard timeMs >= 0 else { return 0.0 }
        let bucket = Int64(timeMs / 2300.0)
        let seed = bucket * 7919 + seedBase
        guard StageMath.signedRand(salt: 1, seed: seed) >= 0.15 else { return 0.0 }
        let triggerOffset = ((StageMath.signedRand(salt: 2, seed: seed) + 1.0) * 0.5) * 2000.0
        let duration = (StageMath.signedRand(salt: 3, seed: seed) + 1.0) * 70.0 + 90.0
        let local = timeMs.truncatingRemainder(dividingBy: 2300.0) - triggerOffset
        guard local >= 0 && local <= duration else { return 0.0 }
        return (StageMath.signedRand(salt: 4, seed: seed) + 1.0) * 0.20 + 0.45
    }
}

private struct GlitchTokenView: View {
    let token: LyricToken
    let index: Int
    let time: TimeInterval
    let timeMs: Double
    let lineIntensity: Double
    let cyanSplit: Color
    let redSplit: Color

    var body: some View {
        let tokenStartMs: Double = token.start * 1000.0
        let progress: Double = token.progress(at: time)
        let wordFlash: Double = timeMs >= tokenStartMs ? max(0.0, 1.0 - (timeMs - tokenStartMs) / 260.0) : 0.0
        let wordIntensity: Double = max(wordFlash, lineIntensity)
        let wave: Double = sin(timeMs / 460.0 + Double(index)) * 0.5 + 0.5
        let baseOffset: Double = 1.1 + 0.5 * wave
        let wordSplit: CGFloat = CGFloat(5.0 * wordIntensity + baseOffset)
        let splitShift: CGFloat = wordSplit * 0.45

        ZStack {
            if wordIntensity > 0.04 {
                Text(token.text)
                    .font(.system(size: 31, weight: .bold))
                    .foregroundStyle(cyanSplit.opacity(0.75 * wordIntensity))
                    .offset(x: -splitShift)
                Text(token.text)
                    .font(.system(size: 31, weight: .bold))
                    .foregroundStyle(redSplit.opacity(0.75 * wordIntensity))
                    .offset(x: splitShift)
            }
            Text(token.text)
                .font(.system(size: 31, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.32 + 0.68 * progress))
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct GlitchArtifactBars: View {
    let intensity: Double
    let tick: Int64
    let seed: Int64

    var body: some View {
        Canvas { ctx, size in
            for i in 0..<4 {
                let s = Int64(i) * 101 + tick * 13 + seed
                guard StageMath.signedRand(salt: 1, seed: s) >= -0.10 else { continue }
                let bw = CGFloat((StageMath.signedRand(salt: 2, seed: s) + 1.0) * 16.0 + 6.0)
                let bh = CGFloat((StageMath.signedRand(salt: 3, seed: s) + 1.0) * 2.5 + 1.5)
                let cx = size.width * 0.5 + CGFloat(StageMath.signedRand(salt: 4, seed: s) * 0.60) * size.width
                let cy = size.height * 0.5 + CGFloat(StageMath.signedRand(salt: 5, seed: s) * 0.70) * size.height
                let pick = StageMath.signedRand(salt: 6, seed: s)
                let color: Color = pick > 0.30
                    ? Color(red: 1.0, green: 0.09, blue: 0.33)
                    : (pick > -0.30 ? Color(red: 0.0, green: 0.94, blue: 1.0) : .white)
                ctx.fill(
                    Path(CGRect(x: cx - bw * 0.5, y: cy - bh * 0.5, width: bw, height: bh)),
                    with: .color(color.opacity(0.85 * intensity))
                )
            }
        }
    }
}

private struct GlitchBackdropOverlay: View {
    let time: TimeInterval

    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 5
            var y: CGFloat = 0
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.white.opacity(0.03)))
                y += step
            }
        }
    }
}

// MARK: - 7. 光绘 TRACE（x83.d：CoreText 真实字形轮廓路径 + 双层霓虹光笔描边）

private struct StageTraceLine: View {
    let tokens: [LyricToken]
    let time: TimeInterval
    let timeMs: Double

    var body: some View {
        LyricFlowLayout(spaceWidth: 8, lineSpacing: 14, alignment: .center, layoutSignature: 700) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                GlyphTraceView(text: token.text, fontSize: 31, progress: token.progress(at: time), timeMs: timeMs)
                    .layoutValue(
                        key: LyricFlowItem.self,
                        value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                    )
            }
        }
    }
}

private struct GlyphTraceView: View {
    let text: String
    let fontSize: CGFloat
    let progress: Double
    let timeMs: Double

    var body: some View {
        let p = StageMath.clamp(progress)
        let outline = GlyphPathCache.path(for: text, fontSize: fontSize)
        let pulse = 0.85 + 0.15 * sin(timeMs / 180.0)

        Text(text)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(Color.white.opacity(p > 0.68 ? min(0.95, (p - 0.68) / 0.32) : 0.08))
            .fixedSize(horizontal: true, vertical: false)
            .overlay {
                if let outline {
                    ZStack {
                        outline
                            .stroke(Color.white.opacity(0.16), lineWidth: 1.0)
                        outline
                            .trim(from: 0, to: CGFloat(p))
                            .stroke(
                                TonicColor.accent.opacity(0.90 * pulse),
                                style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
                            )
                            .blur(radius: 3.6)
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
        var flip = CGAffineTransform(translationX: -bounds.minX, y: bounds.maxY).scaledBy(x: 1, y: -1)
        guard let normalized = combined.copy(using: &flip) else { return nil }
        let swiftPath = Path(normalized)
        cache.setObject(Box(swiftPath), forKey: key)
        return swiftPath
    }
}

// MARK: - 8. 翻牌 FLAP（x83.a + v83.java case 0：24ms 错峰 90ms 翻页 + 原版字池 + 确认翻牌点亮）

private struct StageFlapLine: View {
    let rowText: String
    let tokens: [LyricToken]
    let startMs: Double
    let timeMs: Double

    private static let fallbackCJK = Array("光影声音梦星夜心风雨海天").map(String.init)
    private static let asciiPool = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").map(String.init)

    var body: some View {
        let glyphs = StageGlyph.flatten(tokens)
        let localCJK: [String] = rowText.compactMap { ch in
            let s = String(ch)
            return StageMath.isCJK(s) ? s : nil
        }
        let cjkPool = localCJK.isEmpty ? Self.fallbackCJK : (localCJK + Self.fallbackCJK)

        LyricFlowLayout(spaceWidth: 10, lineSpacing: 8, alignment: .center, layoutSignature: 800) {
            ForEach(glyphs) { glyph in
                FlapTileView(
                    glyph: glyph,
                    lineStartMs: startMs,
                    timeMs: timeMs,
                    cjkPool: cjkPool,
                    asciiPool: Self.asciiPool
                )
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: glyph.spaceAfter, breakAfter: glyph.breakAfter)
                )
            }
        }
    }
}

private struct FlapTileView: View {
    let glyph: StageGlyph
    let lineStartMs: Double
    let timeMs: Double
    let cjkPool: [String]
    let asciiPool: [String]

    private struct FlapState {
        let displayGlyph: String
        let foldAngle: Double
        let isLit: Bool
    }

    private func computeState() -> FlapState {
        let j0 = lineStartMs - 160.0
        let relTime = timeMs - j0
        let startDelay = Double(glyph.index) * 24.0
        let seed = Int64(glyph.index) * 7919 + Int64(lineStartMs)
        let extraFlips = min(Int((StageMath.signedRand(salt: 1, seed: seed) + 1.0) * 1.5), 2)
        let steps = extraFlips + 2 // 中间随机字个数
        let flipDuration = 90.0
        let cycleEnd = startDelay + Double(steps) * flipDuration
        let confirmStart = max(glyph.startMs - j0, cycleEnd)
        let pool = StageMath.isCJK(glyph.text) ? cjkPool : asciiPool

        if relTime < startDelay {
            return FlapState(displayGlyph: "", foldAngle: 0, isLit: false)
        } else if relTime < cycleEnd {
            let local = relTime - startDelay
            let stepIdx = min(Int(local / flipDuration), steps - 1)
            let frac = local.truncatingRemainder(dividingBy: flipDuration) / flipDuration
            let picked: String
            if stepIdx == steps - 1 && frac > 0.5 {
                picked = glyph.text
            } else {
                let r = (StageMath.signedRand(salt: Int64(stepIdx + 10), seed: seed) + 1.0) * 0.5
                let pick = min(max(Int(r * Double(pool.count)), 0), pool.count - 1)
                picked = pool[pick]
            }
            return FlapState(displayGlyph: picked, foldAngle: (frac - 0.5) * -90.0, isLit: false)
        } else if relTime < confirmStart {
            return FlapState(displayGlyph: glyph.text, foldAngle: 0, isLit: false)
        } else if relTime < confirmStart + flipDuration {
            let frac = (relTime - confirmStart) / flipDuration
            return FlapState(displayGlyph: glyph.text, foldAngle: (frac - 0.5) * -90.0, isLit: frac > 0.5)
        } else {
            return FlapState(displayGlyph: glyph.text, foldAngle: 0, isLit: true)
        }
    }

    var body: some View {
        let state = computeState()
        let tileH: CGFloat = 35.0
        let textAlpha: Double = state.isLit ? 1.0 : (state.displayGlyph.isEmpty ? 0.0 : 0.52)

        Text(state.displayGlyph.isEmpty ? " " : state.displayGlyph)
            .font(.system(size: 25, weight: .bold, design: .rounded))
            .foregroundStyle(Color.white.opacity(textAlpha))
            .padding(.horizontal, 4)
            .frame(minWidth: 22)
            .frame(height: tileH)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(state.isLit ? 0.14 : 0.08))
                    .overlay {
                        Rectangle()
                            .fill(Color.black.opacity(0.55))
                            .frame(height: 1)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(state.isLit ? 0.24 : 0.13), lineWidth: 0.8)
                    }
            )
            .rotation3DEffect(.degrees(state.foldAngle), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 9. 实时PV PV（da3.c + f + g + h + k + m + w93：MV 取景框 + 平行四边形横幅 + 三变体弹入与印章爆闪）

private struct StagePVLine: View {
    let tokens: [LyricToken]
    let startMs: Double
    let endMs: Double
    let timeMs: Double

    var body: some View {
        let glyphs = StageGlyph.flatten(tokens)
        let emphasisIdx = StageMath.emphasisTokenIndex(tokens)
        let lineSpan = max(endMs - startMs, 1.0)
        let lineProgress = StageMath.clamp((timeMs - startMs) / lineSpan)
        let cameraZoom = 1.0 + StageMath.easeOutCubic(lineProgress) * 0.06
        let cameraTilt = StageMath.signedRand(salt: 1, seed: Int64(startMs)) * 4.0
        let chromeEnter = StageMath.easeOutCubic((timeMs - (startMs - 220.0)) / 320.0)
        let accent = TonicColor.accent

        VStack(spacing: 12) {
            LyricFlowLayout(spaceWidth: 10, lineSpacing: 8, alignment: .center, layoutSignature: 900) {
                ForEach(glyphs) { glyph in
                    PVGlyphView(
                        glyph: glyph,
                        lineStartMs: startMs,
                        timeMs: timeMs,
                        isEmphasis: glyph.tokenIndex == emphasisIdx,
                        emphasisStartMs: (emphasisIdx >= 0 && emphasisIdx < tokens.count) ? tokens[emphasisIdx].start * 1000.0 : nil
                    )
                    .layoutValue(
                        key: LyricFlowItem.self,
                        value: LyricFlowInfo(spaceAfter: glyph.spaceAfter, breakAfter: glyph.breakAfter)
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .overlay {
                PVViewfinderBrackets(enter: chromeEnter, accent: accent)
                    .allowsHitTesting(false)
            }

            // 底部 MV 进度线 + 白色指示圆点（da3.g）
            PVProgressLine(progress: lineProgress, enter: chromeEnter, accent: accent)
                .padding(.horizontal, 14)
        }
        .scaleEffect(CGFloat(cameraZoom))
        .rotationEffect(.degrees(cameraTilt))
    }
}

private struct PVGlyphView: View {
    let glyph: StageGlyph
    let lineStartMs: Double
    let timeMs: Double
    let isEmphasis: Bool
    let emphasisStartMs: Double?

    var body: some View {
        let enterStart = glyph.startMs - 220.0
        let rawT = (timeMs - enterStart) / 220.0
        let visible = timeMs >= enterStart
        let variant = StageMath.positiveMod(Int(lineStartMs / 7.0) + glyph.tokenIndex, 3)
        let dir = StageMath.signedRand(salt: Int64(glyph.tokenIndex + 20), seed: Int64(lineStartMs)) >= 0 ? 1.0 : -1.0
        let fontSize: CGFloat = isEmphasis ? 41.6 : 32.0
        let accent = TonicColor.accent

        let tf = pvTransform(progress: rawT, dir: dir, variant: variant, height: Double(fontSize))
        let alpha = visible ? StageMath.clamp(rawT * 2.5) : 0.0

        // 关键词平行四边形横幅擦出（da3.f）
        let bannerWipe: Double = {
            guard isEmphasis, let empStart = emphasisStartMs else { return 0.0 }
            return StageMath.easeOutCubic((timeMs - empStart + 73.0) / 180.0)
        }()
        let textColor: Color = (isEmphasis && bannerWipe > 0.45) ? Color(red: 0.06, green: 0.06, blue: 0.08) : .white

        // 260ms 印章爆闪（da3.h）
        let hitElapsed = timeMs - glyph.startMs
        let stampActive = hitElapsed >= 0 && hitElapsed < 260.0
        let stampT = stampActive ? hitElapsed / 260.0 : 1.0
        let stampScale = CGFloat(1.0 + StageMath.easeOutCubic(stampT) * 0.70)
        let stampAlpha = stampActive ? (1.0 - stampT) : 0.0

        ZStack {
            // 关键词平行四边形主题色横幅
            if isEmphasis && bannerWipe > 0.01 {
                PVParallelogramShape()
                    .fill(accent)
                    .mask(alignment: .leading) {
                        GeometryReader { geo in
                            Rectangle().frame(width: geo.size.width * CGFloat(bannerWipe))
                        }
                    }
                    .padding(.horizontal, -4)
                    .padding(.vertical, 1)
                    .allowsHitTesting(false)
            }

            // 双层运动残影（da3.a: delay 0.14/alpha 0.28, delay 0.28/alpha 0.12）
            if visible && rawT < 1.0 {
                let echo1 = rawT - 0.14
                if echo1 > 0 {
                    let e1 = pvTransform(progress: echo1, dir: dir, variant: variant, height: Double(fontSize))
                    Text(glyph.text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundStyle(textColor.opacity(0.28 * echo1))
                        .scaleEffect(CGFloat(e1.scale))
                        .rotationEffect(.degrees(e1.angle))
                        .offset(x: CGFloat(e1.x), y: CGFloat(e1.y))
                        .allowsHitTesting(false)
                }
                let echo2 = rawT - 0.28
                if echo2 > 0 {
                    let e2 = pvTransform(progress: echo2, dir: dir, variant: variant, height: Double(fontSize))
                    Text(glyph.text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundStyle(textColor.opacity(0.12 * echo2))
                        .scaleEffect(CGFloat(e2.scale))
                        .rotationEffect(.degrees(e2.angle))
                        .offset(x: CGFloat(e2.x), y: CGFloat(e2.y))
                        .allowsHitTesting(false)
                }
            }

            // 印章爆闪矩形框 + 横向白光斩线
            if stampActive {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(accent.opacity(0.75 * stampAlpha), lineWidth: CGFloat(2.0 * stampAlpha + 0.5))
                    .scaleEffect(stampScale)
                    .allowsHitTesting(false)
                Rectangle()
                    .fill(Color.white.opacity(0.70 * stampAlpha))
                    .frame(height: 1.5)
                    .scaleEffect(x: CGFloat(1.2 + StageMath.easeOutCubic(stampT) * 2.2), y: 1.0)
                    .allowsHitTesting(false)
            }

            Text(glyph.text)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(textColor.opacity(alpha))
                .scaleEffect(CGFloat(tf.scale))
                .rotationEffect(.degrees(tf.angle))
                .offset(x: CGFloat(tf.x), y: CGFloat(tf.y))
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func pvTransform(progress: Double, dir: Double, variant: Int, height: Double) -> (x: Double, y: Double, scale: Double, angle: Double) {
        let fI = 1.0 - StageMath.easeOutBack(progress, overshoot: 2.2)
        switch variant {
        case 0:
            return (0, 0, 1.0 + 1.6 * fI, dir * -12.0 * fI)
        case 1:
            return (height * 1.3 * dir * fI, 0, 1.0 + 0.25 * fI, 0)
        default:
            return (0, -height * 0.95 * fI, 1.0, dir * 22.0 * fI)
        }
    }
}

private struct PVParallelogramShape: Shape {
    func path(in rect: CGRect) -> Path {
        let skew = rect.height * 0.16
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + skew, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX + skew, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - skew, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX - skew, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

private struct PVViewfinderBrackets: View {
    let enter: Double
    let accent: Color

    var body: some View {
        let inset = CGFloat((1.0 - enter) * 20.0)
        let arm: CGFloat = 16
        Canvas { ctx, size in
            guard enter > 0.01 else { return }
            let col = accent.opacity(0.90 * enter)
            let stroke = StrokeStyle(lineWidth: 2.0, lineCap: .square)

            var tl = Path()
            tl.move(to: CGPoint(x: -inset, y: -inset + arm))
            tl.addLine(to: CGPoint(x: -inset, y: -inset))
            tl.addLine(to: CGPoint(x: -inset + arm, y: -inset))
            ctx.stroke(tl, with: .color(col), style: stroke)

            var br = Path()
            br.move(to: CGPoint(x: size.width + inset, y: size.height + inset - arm))
            br.addLine(to: CGPoint(x: size.width + inset, y: size.height + inset))
            br.addLine(to: CGPoint(x: size.width + inset - arm, y: size.height + inset))
            ctx.stroke(br, with: .color(col), style: stroke)
        }
    }
}

private struct PVProgressLine: View {
    let progress: Double
    let enter: Double
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x = w * CGFloat(StageMath.clamp(progress))
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.white.opacity(0.16 * enter))
                    .frame(height: 1.5)
                Rectangle()
                    .fill(accent.opacity(0.95 * enter))
                    .frame(width: max(x, 0), height: 2.0)
                Circle()
                    .fill(Color.white.opacity(enter))
                    .frame(width: 5.2, height: 5.2)
                    .offset(x: x - 2.6)
            }
        }
        .frame(height: 6)
    }
}

// MARK: - 10. 转轮 REEL（da3.d + v83.java case 1：40ms 错峰纵向滚轮 easeOutBack 1.1 + 演唱微弹 1.8）

private struct StageReelLine: View {
    let tokens: [LyricToken]
    let startMs: Double
    let timeMs: Double

    private static let symbols = Array("音律节拍光影风月星辰海浪云端梦境回声流年").map(String.init)

    var body: some View {
        let glyphs = StageGlyph.flatten(tokens)

        LyricFlowLayout(spaceWidth: 6, lineSpacing: 10, alignment: .center, layoutSignature: 1000) {
            ForEach(glyphs) { glyph in
                ReelCellView(
                    glyph: glyph,
                    lineStartMs: startMs,
                    timeMs: timeMs,
                    symbols: Self.symbols
                )
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: glyph.spaceAfter, breakAfter: glyph.breakAfter)
                )
            }
        }
    }
}

private struct ReelCellView: View {
    let glyph: StageGlyph
    let lineStartMs: Double
    let timeMs: Double
    let symbols: [String]

    var body: some View {
        let j0 = lineStartMs - 160.0
        let relTime = timeMs - j0
        let idx = glyph.index
        let spinStart = Double(idx) * 40.0
        let spinDuration = 460.0 + min(Double(idx) * 14.0, 280.0)
        let spinEnd = spinStart + spinDuration
        let hitStart = max(glyph.startMs - j0, spinEnd)
        let hitProgress = relTime < hitStart ? 0.0 : StageMath.clamp((relTime - hitStart) / 260.0)
        let stripCount = 5 // 0..4 为随机字，5 为目标字

        let pos: Double = {
            if relTime < spinStart { return -1.0 }
            if relTime < spinEnd {
                return StageMath.easeOutBack((relTime - spinStart) / spinDuration, overshoot: 1.1) * Double(stripCount)
            }
            var p = Double(stripCount)
            if hitProgress > 0 {
                p += StageMath.easeOutBack(hitProgress, overshoot: 1.8) * 0.14 * (1.0 - hitProgress)
            }
            return p
        }()

        let cellH: CGFloat = 36.0
        let topGrad = StageMath.mixRGB((0.16, 0.16, 0.16), StageMath.accentRGB, amount: hitProgress * 0.30)
        let botGrad = StageMath.mixRGB((0.08, 0.08, 0.08), StageMath.accentRGB, amount: hitProgress * 0.18)

        ZStack {
            if pos >= 0 {
                let floorIdx = Int(floor(pos))
                ForEach((floorIdx - 1)...(floorIdx + 1), id: \.self) { slot in
                    if slot >= 0 {
                        let clampedSlot = min(slot, stripCount)
                        let text: String = clampedSlot == stripCount
                            ? glyph.text
                            : symbols[StageMath.positiveMod(clampedSlot * 3 + idx * 7 + Int(lineStartMs), symbols.count)]
                        let yOff = CGFloat(Double(slot) - pos) * cellH
                        let color: Color = {
                            if clampedSlot == stripCount && hitProgress > 0.01 { return .white }
                            return Color.white.opacity(clampedSlot == stripCount ? 0.50 : 0.38)
                        }()
                        Text(text)
                            .font(.system(size: 25, weight: .bold))
                            .foregroundStyle(color)
                            .offset(y: yOff)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(minWidth: 26)
        .frame(height: cellH)
        .clipped()
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [topGrad, botGrad], startPoint: .top, endPoint: .bottom))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.white.opacity(hitProgress > 0.05 ? 0.24 : 0.11), lineWidth: 0.8)
                }
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 11. 全息 HOLO（da3.a + aa3：2.6s 闪烁抖动 + 320ms 垂直扫描揭幕 + 蓝图暗底 + 密集滚动扫描线）

private struct StageHoloLine: View {
    let tokens: [LyricToken]
    let startMs: Double
    let timeMs: Double

    var body: some View {
        let j4 = startMs - 160.0
        let scanEnter = StageMath.easeOutCubic((timeMs - j4) / 320.0)
        let holoTint = StageMath.mixRGB(StageMath.accentRGB, StageMath.holoCyanRGB, amount: 0.55)
        let glitch = holoFlicker(timeMs: timeMs, seedBase: Int64(startMs))

        LyricFlowLayout(spaceWidth: 8, lineSpacing: 13, alignment: .center, layoutSignature: 1100) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                HoloTokenView(
                    text: token.text,
                    tokenStartMs: token.start * 1000.0,
                    timeMs: timeMs,
                    holoTint: holoTint,
                    alphaScale: glitch.alpha
                )
                .layoutValue(
                    key: LyricFlowItem.self,
                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                )
            }
        }
        // 连续密集横向扫描线
        .overlay {
            HoloDenseScanlines(timeMs: timeMs)
                .allowsHitTesting(false)
        }
        // 320ms 垂直扫描揭幕遮罩
        .mask(alignment: .top) {
            GeometryReader { geo in
                Rectangle().frame(height: max(geo.size.height * CGFloat(scanEnter), 0))
            }
        }
        // 揭幕激光横条
        .overlay {
            if scanEnter > 0.01 && scanEnter < 0.99 {
                GeometryReader { geo in
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [.clear, holoTint, holoTint, .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 3.0)
                        .offset(y: geo.size.height * CGFloat(scanEnter) - 1.5)
                        .opacity(1.0 - scanEnter * 0.6)
                        .shadow(color: holoTint.opacity(0.8), radius: 6)
                }
                .allowsHitTesting(false)
            }
        }
        .offset(x: CGFloat(glitch.shiftX))
    }

    private func holoFlicker(timeMs: Double, seedBase: Int64) -> (alpha: Double, shiftX: Double) {
        guard timeMs >= 0 else { return (1.0, 0.0) }
        let bucket = Int64(timeMs / 2600.0)
        let seed = bucket * 7919 + seedBase
        guard StageMath.signedRand(salt: 1, seed: seed) >= 0.20 else { return (1.0, 0.0) }
        let triggerOffset = ((StageMath.signedRand(salt: 2, seed: seed) + 1.0) * 0.5) * 2400.0
        let local = timeMs.truncatingRemainder(dividingBy: 2600.0) - triggerOffset
        guard local >= 0 && local <= 110.0 else { return (1.0, 0.0) }
        let phase = Int(local / 35.0)
        let alpha = phase.isMultiple(of: 2) ? 0.55 : 0.85
        let shiftX = StageMath.signedRand(salt: Int64(phase + 3), seed: seed) * 3.0
        return (alpha, shiftX)
    }
}

private struct HoloTokenView: View {
    let text: String
    let tokenStartMs: Double
    let timeMs: Double
    let holoTint: Color
    let alphaScale: Double

    var body: some View {
        let reveal = StageMath.clamp((timeMs - tokenStartMs) / 240.0)
        let lit = timeMs >= tokenStartMs

        ZStack {
            // 蓝图暗底填充 + 描边感
            Text(text)
                .font(.system(size: 31, weight: .bold))
                .foregroundStyle(holoTint.opacity(0.13 * alphaScale))
            Text(text)
                .font(.system(size: 31, weight: .bold))
                .foregroundStyle(holoTint.opacity(0.55 * alphaScale))
                .blur(radius: 0.6)

            if lit {
                // +1.2pt 主题色重影
                ZStack {
                    Text(text)
                        .font(.system(size: 31, weight: .bold))
                        .foregroundStyle(holoTint.opacity(0.55 * alphaScale))
                        .offset(x: 1.2)
                    Text(text)
                        .font(.system(size: 31, weight: .bold))
                        .foregroundStyle(Color.white.opacity(alphaScale))
                }
                .mask(alignment: .top) {
                    GeometryReader { geo in
                        Rectangle().frame(height: max(geo.size.height * CGFloat(reveal), 0))
                    }
                }

                // 扫描亮边
                if reveal > 0.01 && reveal < 0.99 {
                    GeometryReader { geo in
                        let y = geo.size.height * CGFloat(reveal)
                        Rectangle()
                            .fill(holoTint.opacity(0.35 * alphaScale))
                            .frame(height: 6)
                            .offset(y: y - 3)
                        Rectangle()
                            .fill(Color.white.opacity(0.90 * alphaScale))
                            .frame(height: 1.5)
                            .offset(y: y - 0.75)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct HoloDenseScanlines: View {
    let timeMs: Double

    var body: some View {
        Canvas { ctx, size in
            let pitch: CGFloat = 3.2
            let scroll = CGFloat((timeMs / 110.0).truncatingRemainder(dividingBy: 1.0)) * pitch
            var y = -pitch + scroll
            while y < size.height {
                ctx.fill(
                    Path(CGRect(x: 0, y: y, width: size.width, height: 0.8)),
                    with: .color(Color.black.opacity(0.32))
                )
                y += pitch
            }
        }
    }
}

private struct HologramBackdropOverlay: View {
    let time: TimeInterval

    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 4
            var y: CGFloat = CGFloat((time * 18).truncatingRemainder(dividingBy: Double(step)))
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Color.cyan.opacity(0.028)))
                y += step
            }
        }
    }
}

// MARK: - 公共数学、哈希、字符展平与间奏脉冲

private struct StageGlyph: Identifiable {
    let id: Int
    let index: Int
    let tokenIndex: Int
    let text: String
    let startMs: Double
    let endMs: Double
    let spaceAfter: Bool
    let breakAfter: Bool

    static func flatten(_ tokens: [LyricToken]) -> [StageGlyph] {
        var result: [StageGlyph] = []
        var idx = 0
        for (tIdx, token) in tokens.enumerated() {
            let chars = Array(token.text)
            guard !chars.isEmpty else { continue }
            let startMs = token.start * 1000.0
            let endMs = max(token.end * 1000.0, startMs + 1.0)
            let span = (endMs - startMs) / Double(chars.count)
            for (cIdx, ch) in chars.enumerated() {
                let isLast = cIdx == chars.count - 1
                result.append(
                    StageGlyph(
                        id: idx,
                        index: idx,
                        tokenIndex: tIdx,
                        text: String(ch),
                        startMs: startMs + Double(cIdx) * span,
                        endMs: startMs + Double(cIdx + 1) * span,
                        spaceAfter: isLast && token.spaceAfter,
                        breakAfter: isLast && token.breakAfter
                    )
                )
                idx += 1
            }
        }
        return result
    }
}

private enum StageMath {
    static func clamp(_ value: Double, min lo: Double = 0.0, max hi: Double = 1.0) -> Double {
        Swift.min(Swift.max(value, lo), hi)
    }

    /// 对应 `da3.j`: easeOutCubic
    static func easeOutCubic(_ value: Double) -> Double {
        let inv = 1.0 - clamp(value)
        return 1.0 - inv * inv * inv
    }

    /// 对应 `da3.i`: easeOutBack
    static func easeOutBack(_ value: Double, overshoot: Double) -> Double {
        let t = clamp(value) - 1.0
        return overshoot * t * t + (overshoot + 1.0) * t * t * t + 1.0
    }

    /// 对应 `vd3.R`: 确定性伪随机 [-1, 1]
    static func signedRand(salt: Int64, seed: Int64) -> Double {
        var x = UInt64(bitPattern: seed &* 6364136223846793005 &+ salt &* 1442695040888963407)
        x ^= x >> 33
        x &*= 0xff51afd7ed558ccd
        x ^= x >> 33
        x &*= 0xc4ceb9fe1a85ec53
        x ^= x >> 33
        return Double(x & 0xFFFF) / 32767.5 - 1.0
    }

    static func unitHash(_ value: Int) -> Double {
        var x = UInt64(bitPattern: Int64(value))
        x ^= x >> 33
        x &*= 0xff51afd7ed558ccd
        x ^= x >> 33
        x &*= 0xc4ceb9fe1a85ec53
        x ^= x >> 33
        return Double(x & 0xFFFF) / 65535.0
    }

    static func positiveMod(_ a: Int, _ b: Int) -> Int {
        guard b > 0 else { return 0 }
        let r = a % b
        return r >= 0 ? r : r + b
    }

    static func isCJK(_ s: String) -> Bool {
        guard let scalar = s.unicodeScalars.first else { return false }
        return scalar.value >= 11904
    }

    /// 对应 `da3.k`: 选出强调关键词（时长最长且 ≥ 1.4× 中位时长，否则最后一个有效词）
    static func emphasisTokenIndex(_ tokens: [LyricToken]) -> Int {
        let valid = tokens.indices.filter { !tokens[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard valid.count >= 2 else { return -1 }
        let durations = valid.map { max(tokens[$0].end - tokens[$0].start, 0.001) }
        let sorted = durations.sorted()
        let median = max(sorted[sorted.count / 2], 0.001)
        var bestIdx = valid[0]
        var bestDur = max(tokens[bestIdx].end - tokens[bestIdx].start, 0.001)
        for i in valid.dropFirst() {
            let d = max(tokens[i].end - tokens[i].start, 0.001)
            if d > bestDur {
                bestDur = d
                bestIdx = i
            }
        }
        return bestDur >= median * 1.4 ? bestIdx : valid.last ?? -1
    }

    static let accentRGB: (Double, Double, Double) = (0.980, 0.176, 0.333)
    static let whiteRGB: (Double, Double, Double) = (1.0, 1.0, 1.0)
    static let holoCyanRGB: (Double, Double, Double) = (0.690, 0.940, 1.000)

    /// 线性混合两个 sRGB 颜色（近似 `ou0.S`）
    static func mixRGB(_ a: (Double, Double, Double), _ b: (Double, Double, Double), amount: Double) -> Color {
        let t = clamp(amount)
        return Color(
            red: a.0 + (b.0 - a.0) * t,
            green: a.1 + (b.1 - a.1) * t,
            blue: a.2 + (b.2 - a.2) * t
        )
    }
}

private struct StageInterludePulse: View {
    let row: LyricRow
    let time: TimeInterval

    var body: some View {
        let total = max(row.end - row.start, 0.1)
        let frac = StageMath.clamp((time - row.start) / total)
        HStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { i in
                let lit = StageMath.clamp(frac * 3.0 - Double(i))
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
