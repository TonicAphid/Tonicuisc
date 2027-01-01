import SwiftUI
import TonicCore
import TonicDesign

// MARK: - 一行

/// 歌词行原生按钮样式：用 ButtonStyle 代替 `.onLongPressGesture(minimumDuration: 60)`，
/// 让外层 `ScrollView(.horizontal)` 在横向滑动时能原生接管并取消按压高亮，不再卡死左右翻页。
private struct LyricRowButtonStyle: ButtonStyle {
    let scaleAnchor: UnitPoint
    let isInterlude: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && !isInterlude
        configuration.label
            // 底色画在模糊 / 淡出之外：远处的行被压得很淡，按下去的反馈却要清清楚楚
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(pressed ? 0.14 : 0))
                    .animation(.easeOut(duration: 0.16), value: pressed)
            }
            // Apple Music 风格的轻按回弹手感
            .scaleEffect(pressed ? 0.97 : 1, anchor: scaleAnchor)
            .animation(.spring(response: 0.24, dampingFraction: 0.7), value: pressed)
    }
}

struct LyricRowView: View {
    let row: LyricRow
    /// 相对当前行的位置：负数唱过了，0 正在唱，正数还没唱。
    let relative: Int
    /// 是否处于当前活跃集合（支持同时间戳对唱多行同时点亮）。
    let isActive: Bool
    let isBrowsing: Bool
    let staggered: Bool
    /// 合成后的「减弱动态效果」（系统开了且 App 内没忽略）。由 `LyricsScroller` 显式传下来：
    /// 系统的 `accessibilityReduceMotion` 是只读环境值，覆盖不了。
    let reduceMotion: Bool
    let showTranslation: Bool
    let showRoman: Bool
    let translationLanguage: LyricTranslationLanguage
    let romanMode: LyricRomanMode
    let lyricStyle: LyricVisualStyle
    /// 传引用而不是传时间：这样只有「当前行」会订阅 `elapsed`，别的行不会被 0.25s 的进度叫醒。
    let player: AudioPlayer
    let offset: TimeInterval
    let onTap: () -> Void

    private var isCurrent: Bool { isActive }
    private var horizontalAlignment: HorizontalAlignment {
        if lyricStyle == .realtimePV { return .center }
        return row.isSecondaryVoice ? .trailing : .leading
    }
    private var frameAlignment: Alignment {
        if lyricStyle == .realtimePV { return .top }
        return row.isSecondaryVoice ? .topTrailing : .topLeading
    }
    private var textAlignment: TextAlignment {
        if lyricStyle == .realtimePV { return .center }
        return row.isSecondaryVoice ? .trailing : .leading
    }
    private var scaleAnchor: UnitPoint {
        if lyricStyle == .realtimePV { return .center }
        return row.isSecondaryVoice ? .topTrailing : .topLeading
    }

    /// 一行里每个字的「已唱比例」：唱过的整行写死 1，没唱的写死 0，只有当前行才跟着时间走。
    private func progress(of token: LyricToken, at time: TimeInterval) -> Double {
        if !isCurrent {
            return relative < 0 ? 1 : 0
        }
        return token.progress(at: time)
    }

    var body: some View {
        // 只有当前逐字行读 elapsed：暂停时拖进度条，TimelineView 不调度，靠它把当前行叫醒重算
        let _ = (isCurrent && (row.hasWordTiming || row.isInterlude)) ? player.elapsed : 0

        Button(action: onTap) {
            content
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, LyricsLayout.padH)
                .padding(.vertical, LyricsLayout.padV(for: row, showsSubtitle: showTranslation || showRoman))
                .frame(maxWidth: .infinity, alignment: frameAlignment)
                .contentShape(Rectangle())
                .scaleEffect(scale, anchor: scaleAnchor)
                .rotation3DEffect(
                    .degrees(rowTiltDegrees),
                    axis: rowTiltAxis,
                    anchor: .center,
                    perspective: 0.45
                )
                .opacity(rowOpacity)
                .blur(radius: blurRadius)
                // 缩放 / 透明度 / 模糊采用与 LyricsMotionEngine (ζ=0.68) 同节拍的 Q 弹曲线
                .animation(
                    reduceMotion
                        ? .easeOut(duration: 0.22)
                        : .spring(response: 0.44, dampingFraction: 0.72).delay(cascadeDelay),
                    value: relative
                )
                .animation(.easeOut(duration: 0.28), value: isBrowsing)
        }
        .buttonStyle(LyricRowButtonStyle(scaleAnchor: scaleAnchor, isInterlude: row.isInterlude))
        .disabled(row.isInterlude)
            // 每个字都是独立的视图，不合并的话 VoiceOver 会一个字一个字地读
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.isInterlude ? "间奏" : row.plainText)
            .accessibilityValue(isCurrent ? "正在播放" : "")
            .accessibilityAddTraits(row.isInterlude ? [] : .isButton)
            .accessibilityHint(row.isInterlude ? "" : "跳到这一句")
    }

    private var hasInlineRubyRoman: Bool {
        showRoman && romanMode == .pinyin && row.tokens.contains { !$0.roman.isEmpty }
    }

    private var traditionalBottomText: String {
        guard showRoman, romanMode == .traditional, !row.isCredit, !row.plainText.isEmpty else { return "" }
        let converted = TonicScriptConverter.toTraditional(row.plainText)
        // 纯英文或简繁完全相同的行不重复展示副行
        return converted == row.plainText ? "" : converted
    }

    private var displayTranslation: String {
        guard showTranslation, !row.translation.isEmpty else { return "" }
        return translationLanguage == .traditional
            ? TonicScriptConverter.toTraditional(row.translation)
            : row.translation
    }

    @ViewBuilder
    private var content: some View {
        if row.isInterlude {
            InterludeDots(row: row, isCurrent: isCurrent, player: player, offset: offset)
        } else {
            VStack(alignment: horizontalAlignment, spacing: 8) {
                let usesWordFlow = (row.hasWordTiming && lyricStyle != .classic) || hasInlineRubyRoman
                if usesWordFlow {
                    // 仅当前行与刚刚唱完的上一行保留扫光层（供 0.32s 柔和淡出），避免多行叠加离屏图层。
                    let withFill = isCurrent || relative == -1

                    TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !(isCurrent && player.isPlaying))) { _ in
                        let time = player.playbackTime() + offset
                        LyricFlowLayout(
                            spaceWidth: hasInlineRubyRoman ? LyricsLayout.wordSpaceWidth + 2 : LyricsLayout.wordSpaceWidth,
                            lineSpacing: hasInlineRubyRoman ? LyricsLayout.wordLineSpacing + 10 : LyricsLayout.wordLineSpacing,
                            alignment: horizontalAlignment,
                            layoutSignature: hasInlineRubyRoman ? 1 : 0
                        ) {
                            ForEach(Array(row.tokens.enumerated()), id: \.offset) { tokenIdx, token in
                                LyricWordView(
                                    text: token.text,
                                    roman: hasInlineRubyRoman ? token.roman : "",
                                    tokenIndex: tokenIdx,
                                    progress: progress(of: token, at: time),
                                    duration: max(token.end - token.start, 0),
                                    time: time,
                                    active: isCurrent,
                                    withFill: withFill,
                                    reduceMotion: reduceMotion,
                                    style: lyricStyle
                                )
                                .equatable()
                                .layoutValue(
                                    key: LyricFlowItem.self,
                                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                                )
                            }
                        }
                        .font(.system(size: LyricsLayout.fontSize(for: row), weight: LyricsLayout.fontWeight(for: row)))
                        .tracking(LyricsLayout.fontTracking)
                    }
                } else {
                    // 普通 LRC（无真实逐字时间）：直接用系统原生 Text 整行柔和点亮。
                    Text(row.plainText)
                        .font(.system(size: LyricsLayout.fontSize(for: row), weight: LyricsLayout.fontWeight(for: row)))
                        .tracking(LyricsLayout.fontTracking)
                        .multilineTextAlignment(textAlignment)
                        .lineSpacing(LyricsLayout.wordLineSpacing)
                        .foregroundStyle(Color.white.opacity(isCurrent ? 1.0 : 0.50))
                        .animation(.easeOut(duration: 0.32), value: isCurrent)
                }

                // 繁体中文模式：像翻译一样放在歌词正下方一排（跳过制作名单与简繁相同行）
                if !traditionalBottomText.isEmpty {
                    Text(traditionalBottomText)
                        .font(.system(size: LyricsLayout.translationFontSize, weight: .semibold))
                        .multilineTextAlignment(textAlignment)
                        .foregroundStyle(Color.white.opacity((isCurrent || isBrowsing) ? 0.78 : 0.48))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: scaleAnchor)))
                        .animation(.easeOut(duration: 0.32), value: isCurrent)
                } else if showRoman && romanMode == .pinyin && !hasInlineRubyRoman && !row.roman.isEmpty {
                    // 仅在无法逐字对齐时才退回整行拼音；能逐字对齐时已直接正上方居中贴在每个汉字上
                    Text(row.roman)
                        .font(.system(size: 14.5, weight: .medium))
                        .multilineTextAlignment(textAlignment)
                        .foregroundStyle(Color.white.opacity((isCurrent || isBrowsing) ? 0.72 : 0.42))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: scaleAnchor)))
                        .animation(.easeOut(duration: 0.32), value: isCurrent)
                }

                if !displayTranslation.isEmpty {
                    Text(displayTranslation)
                        .font(.system(size: LyricsLayout.translationFontSize, weight: .semibold))
                        .multilineTextAlignment(textAlignment)
                        .foregroundStyle(Color.white.opacity((isCurrent || isBrowsing) ? 0.78 : 0.48))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: scaleAnchor)))
                        .animation(.easeOut(duration: 0.35), value: isCurrent)
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: showTranslation)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: showRoman)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: romanMode)
        }
    }

    // MARK: 随距离变化的外观

    private var rowTiltDegrees: Double {
        guard !reduceMotion, !isBrowsing, !row.isInterlude else { return 0 }
        switch lyricStyle {
        case .wheel:
            return min(max(Double(-relative) * 16.0, -54.0), 54.0)
        case .depth3D:
            if isCurrent { return 0 }
            return relative < 0 ? 18.0 : -18.0
        default:
            return 0
        }
    }

    private var rowTiltAxis: (x: CGFloat, y: CGFloat, z: CGFloat) {
        switch lyricStyle {
        case .depth3D:
            return (x: 0.55, y: 0.45, z: 0)
        default:
            return (x: 1, y: 0, z: 0)
        }
    }

    private var scale: CGFloat {
        if row.isInterlude { return isCurrent ? 1 : 0.5 }
        if lyricStyle == .realtimePV {
            if isCurrent { return 1.06 }
            return isBrowsing ? 0.96 : 0.88
        }
        if isCurrent { return 1.0 }
        if isBrowsing { return 0.97 }
        return 0.95
    }

    private var rowOpacity: Double {
        if row.isInterlude { return isCurrent ? 1 : 0 }
        if isCurrent { return row.isSecondaryVoice ? 0.94 : 1 }
        if isBrowsing { return 0.92 }
        if lyricStyle == .realtimePV {
            return relative == 1 ? 0.36 : 0.16
        }
        // Apple Music：避免「文字 0.32 × 整行 0.34 = 0.11」双重叠暗导致发灰看不清，
        // 保持通透的半透明白层次。
        if relative < 0 {
            return relative == -1 ? 0.48 : 0.26
        }
        return max(0.46, 0.88 - 0.08 * Double(relative - 1))
    }

    private var blurRadius: CGFloat {
        if row.isInterlude || isCurrent || isBrowsing || reduceMotion { return 0 }
        let dist = abs(relative)
        if relative < 0 {
            return min(0.8 + 0.65 * CGFloat(dist - 1), 2.6)
        }
        return min(0.5 + 0.45 * CGFloat(dist - 1), 2.2)
    }

    private var cascadeDelay: Double {
        guard staggered, !reduceMotion else { return 0 }
        if relative >= 0 {
            return LyricsMotionEngine.cascadeDelay(forRank: relative)
        }
        // 已唱完行率先收束，保持波浪连贯
        return 0
    }
}

/// 比较时忽略 `onTap`：闭包没法比较，带着它 SwiftUI 就认为每一行的输入「每次都变了」，
/// 手指每动一下，屏幕上所有行（包括当前行的换行布局）都会重新求值。
extension LyricRowView: Equatable {
    static func == (lhs: LyricRowView, rhs: LyricRowView) -> Bool {
        lhs.row == rhs.row
            && lhs.relative == rhs.relative
            && lhs.isActive == rhs.isActive
            && lhs.isBrowsing == rhs.isBrowsing
            && lhs.staggered == rhs.staggered
            && lhs.reduceMotion == rhs.reduceMotion
            && lhs.showTranslation == rhs.showTranslation
            && lhs.showRoman == rhs.showRoman
            && lhs.translationLanguage == rhs.translationLanguage
            && lhs.romanMode == rhs.romanMode
            && lhs.lyricStyle == rhs.lyricStyle
            && lhs.player === rhs.player
            && lhs.offset == rhs.offset
    }
}

/// 只用来量高度的版本：版式必须和 `LyricRowView` 的内容完全一致（字号、间距、换行布局 / 原生 LRC），
/// 但不带扫光、动画这些，量完就拆。
struct LyricRowMetrics: View {
    let row: LyricRow
    let showTranslation: Bool
    let showRoman: Bool
    let translationLanguage: LyricTranslationLanguage
    let romanMode: LyricRomanMode

    private var horizontalAlignment: HorizontalAlignment { row.isSecondaryVoice ? .trailing : .leading }
    private var frameAlignment: Alignment { row.isSecondaryVoice ? .topTrailing : .topLeading }
    private var textAlignment: TextAlignment { row.isSecondaryVoice ? .trailing : .leading }

    private var hasInlineRubyRoman: Bool {
        showRoman && romanMode == .pinyin && row.tokens.contains { !$0.roman.isEmpty }
    }

    private var traditionalBottomText: String {
        guard showRoman, romanMode == .traditional, !row.isCredit, !row.plainText.isEmpty else { return "" }
        let converted = TonicScriptConverter.toTraditional(row.plainText)
        return converted == row.plainText ? "" : converted
    }

    var body: some View {
        if row.isInterlude {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, LyricsLayout.padH)
                .padding(.vertical, LyricsLayout.padV(for: row, showsSubtitle: showTranslation || showRoman))
        } else {
            VStack(alignment: horizontalAlignment, spacing: 8) {
                if row.hasWordTiming || hasInlineRubyRoman {
                    LyricFlowLayout(
                        spaceWidth: hasInlineRubyRoman ? LyricsLayout.wordSpaceWidth + 2 : LyricsLayout.wordSpaceWidth,
                        lineSpacing: hasInlineRubyRoman ? LyricsLayout.wordLineSpacing + 10 : LyricsLayout.wordLineSpacing,
                        alignment: horizontalAlignment,
                        layoutSignature: hasInlineRubyRoman ? 1 : 0
                    ) {
                        ForEach(Array(row.tokens.enumerated()), id: \.offset) { _, token in
                            VStack(alignment: .center, spacing: 2) {
                                if hasInlineRubyRoman {
                                    Text(token.roman.isEmpty ? " " : token.roman)
                                        .font(.system(size: 10, weight: .medium))
                                        .tracking(-0.2)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .opacity(token.roman.isEmpty ? 0 : 1)
                                }
                                Text(token.text)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, hasInlineRubyRoman ? 1 : 0)
                            .fixedSize(horizontal: true, vertical: false)
                            .alignmentGuide(.firstTextBaseline) { d in d[.lastTextBaseline] }
                            .layoutValue(
                                key: LyricFlowItem.self,
                                value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                            )
                        }
                    }
                    .font(.system(size: LyricsLayout.fontSize(for: row), weight: LyricsLayout.fontWeight(for: row)))
                    .tracking(LyricsLayout.fontTracking)
                } else {
                    Text(row.plainText)
                        .font(.system(size: LyricsLayout.fontSize(for: row), weight: LyricsLayout.fontWeight(for: row)))
                        .tracking(LyricsLayout.fontTracking)
                        .multilineTextAlignment(textAlignment)
                        .lineSpacing(LyricsLayout.wordLineSpacing)
                }

                if !traditionalBottomText.isEmpty {
                    Text(traditionalBottomText)
                        .font(.system(size: LyricsLayout.translationFontSize, weight: .semibold))
                        .multilineTextAlignment(textAlignment)
                } else if showRoman && romanMode == .pinyin && !hasInlineRubyRoman && !row.roman.isEmpty {
                    Text(row.roman)
                        .font(.system(size: 14.5, weight: .medium))
                        .multilineTextAlignment(textAlignment)
                }

                if showTranslation && !row.translation.isEmpty {
                    Text(translationLanguage == .traditional ? TonicScriptConverter.toTraditional(row.translation) : row.translation)
                        .font(.system(size: LyricsLayout.translationFontSize, weight: .semibold))
                        .multilineTextAlignment(textAlignment)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, LyricsLayout.padH)
            .padding(.vertical, LyricsLayout.padV(for: row, showsSubtitle: showTranslation || showRoman))
            .frame(maxWidth: .infinity, alignment: frameAlignment)
        }
    }
}

// MARK: - 一个字（支持 12 套独立动态样式）

private struct LyricWordView: View, Equatable {
    let text: String
    var roman: String = ""
    let tokenIndex: Int
    let progress: Double
    /// 这个字 / 音节的持续时长（秒），长音会有更明显的 Apple Music 发光与微放大绽放感。
    let duration: TimeInterval
    let time: TimeInterval
    let active: Bool
    /// false：纯文字，不带扫光那一层。
    let withFill: Bool
    let reduceMotion: Bool
    let style: LyricVisualStyle

    var body: some View {
        let p = min(max(progress, 0), 1)
        let wordBody = styledWord(p: p)

        if roman.isEmpty {
            wordBody
                .animation(.easeInOut(duration: 0.32), value: active)
        } else {
            // 逐字注音（Ruby）：fixedSize 保证 zhōng / chuáng 等宽拼音永不省略成 zh...，并居中绑定汉字
            VStack(alignment: .center, spacing: 2) {
                Text(roman)
                    .font(.system(size: 10, weight: .medium))
                    .tracking(-0.2)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(Color.white.opacity(active ? (0.50 + 0.44 * p) : 0.42))
                wordBody
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 1)
            .fixedSize(horizontal: true, vertical: false)
            .alignmentGuide(.firstTextBaseline) { d in d[.lastTextBaseline] }
            .animation(.easeInOut(duration: 0.32), value: active)
        }
    }

    @ViewBuilder
    private func styledWord(p: Double) -> some View {
        switch style {
        case .classic, .dynamic, .wheel:
            dynamicWord(p: p)
        case .depth3D:
            depth3DWord(p: p)
        case .typewriter:
            typewriterWord(p: p)
        case .stardust:
            stardustWord(p: p)
        case .quicksand:
            quicksandWord(p: p)
        case .glitch:
            glitchWord(p: p)
        case .lightpaint:
            lightpaintWord(p: p)
        case .flipboard:
            flipboardWord(p: p)
        case .realtimePV:
            realtimePVWord(p: p)
        case .hologram:
            hologramWord(p: p)
        }
    }

    /// 动感（默认 Apple Music 风格）
    private func dynamicWord(p: Double) -> some View {
        let sustain = min(max((duration - 0.45) / 0.9, 0), 1)
        let singingPulse = sin(p * .pi)
        let glowOpacity = (active && withFill && !reduceMotion && p > 0.001 && p < 0.999)
            ? (0.18 + 0.28 * sustain) * singingPulse
            : 0
        let glowRadius: CGFloat = (active && withFill && !reduceMotion) ? 7 : 0

        let liftSpan = min(max(duration, 0.12), 0.38)
        let liftP = duration > 0.001 ? min(max((p * duration) / liftSpan, 0), 1) : (p >= 0.5 ? 1 : 0)
        let liftEased = liftP * liftP * (3 - 2 * liftP)
        let liftY: CGFloat = (active && !reduceMotion) ? -2.0 * CGFloat(liftEased) : 0

        return Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(active ? 0.38 : 0.50))
            .overlay(alignment: .leading) {
                if withFill {
                    Text(text)
                        .lineLimit(1)
                        .foregroundStyle(Color.white)
                        .mask { SoftEdgeMask(progress: p) }
                        .shadow(color: .white.opacity(glowOpacity), radius: glowRadius, x: 0, y: 0)
                        .opacity(active ? 1 : 0)
                        .animation(.easeInOut(duration: 0.32), value: active)
                }
            }
            .offset(y: liftY)
    }

    /// 立体：逐字沿 Y 轴从 -42° 旋转正面迎出
    private func depth3DWord(p: Double) -> some View {
        let eased = p * p * (3 - 2 * p)
        let deg: Double = (active && !reduceMotion) ? (1 - eased) * -42.0 : 0
        return dynamicWord(p: p)
            .rotation3DEffect(.degrees(deg), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
    }

    /// 打字机：逐字干脆敲出 + 当前字末尾闪烁竖线光标
    private func typewriterWord(p: Double) -> some View {
        let revealed = !active || p >= 0.08
        let isTyping = active && p > 0.01 && p < 0.99
        let cursorBlink = sin(time * 12.0) > -0.15 ? 1.0 : 0.25

        return Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(active ? (revealed ? 1.0 : 0.14) : 0.48))
            .overlay(alignment: .trailing) {
                if isTyping && !reduceMotion {
                    Rectangle()
                        .fill(Color.white.opacity(cursorBlink))
                        .frame(width: 2.2)
                        .padding(.vertical, 2)
                        .offset(x: 2.5)
                }
            }
    }

    /// 星尘（参考截图 2）：未唱/边缘字由密集白色粒子星尘汇聚成实字
    private func stardustWord(p: Double) -> some View {
        let solidOpacity: Double = active ? (p < 0.18 ? 0.08 : min(1.0, (p - 0.15) / 0.55)) : 0.50
        let dustStrength: Double = active ? (p < 0.92 ? (1.0 - max(0, (p - 0.25) / 0.70)) : 0) : 0
        let scatter: Double = active ? (1.0 - p) : 0

        return Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(solidOpacity))
            .shadow(color: .white.opacity(active ? 0.26 * sin(p * .pi) : 0), radius: 5)
            .overlay {
                if active && !reduceMotion && dustStrength > 0.03 {
                    LyricStardustCanvas(
                        seed: tokenIndex &* 31 &+ text.hashValue,
                        scatter: scatter,
                        opacity: dustStrength,
                        time: time
                    )
                    .allowsHitTesting(false)
                }
            }
    }

    /// 流沙：字符从右下方柔焦流沙般聚拢成形，带细微漂移与柔光
    private func quicksandWord(p: Double) -> some View {
        let eased = p * p * (3 - 2 * p)
        let driftX: CGFloat = (active && !reduceMotion) ? CGFloat((1 - eased) * 9.0) : 0
        let driftY: CGFloat = (active && !reduceMotion) ? CGFloat((1 - eased) * 3.5) : 0
        let blur: CGFloat = (active && !reduceMotion) ? CGFloat((1 - eased) * 2.2) : 0

        return Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(active ? (0.28 + 0.72 * eased) : 0.48))
            .blur(radius: blur)
            .offset(x: driftX, y: driftY)
            .overlay {
                if active && !reduceMotion && p > 0.02 && p < 0.88 {
                    LyricStardustCanvas(
                        seed: tokenIndex &* 17 &+ 9,
                        scatter: 1.0 - eased,
                        opacity: (1.0 - eased) * 0.65,
                        time: time,
                        warmTint: true
                    )
                    .offset(x: driftX * 0.6, y: driftY * 0.6)
                    .allowsHitTesting(false)
                }
            }
    }

    /// 故障：赛博 RGB 红/青色差瞬态抖动，唱完瞬间收束清晰
    private func glitchWord(p: Double) -> some View {
        let jitterActive = active && !reduceMotion && p > 0.02 && p < 0.94
        let wave = sin(time * 38.0 + Double(tokenIndex) * 2.1)
        let shift: CGFloat = jitterActive ? CGFloat(wave * 2.6) : 0

        return ZStack {
            if jitterActive {
                Text(text)
                    .lineLimit(1)
                    .foregroundStyle(Color.cyan.opacity(0.62))
                    .offset(x: -shift, y: shift * 0.25)
                Text(text)
                    .lineLimit(1)
                    .foregroundStyle(Color.red.opacity(0.62))
                    .offset(x: shift, y: -shift * 0.25)
            }
            Text(text)
                .lineLimit(1)
                .foregroundStyle(Color.white.opacity(active ? (p >= 0.05 ? 1.0 : 0.32) : 0.48))
        }
    }

    /// 光绘：高饱和亮白+主题色霓虹光晕笔触扫过
    private func lightpaintWord(p: Double) -> some View {
        let pulse = sin(p * .pi)
        return Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(active ? 0.30 : 0.48))
            .overlay(alignment: .leading) {
                if withFill {
                    Text(text)
                        .lineLimit(1)
                        .foregroundStyle(Color.white)
                        .mask { SoftEdgeMask(progress: p, feather: 0.34) }
                        .shadow(color: TonicColor.accent.opacity(active ? 0.85 * (0.4 + 0.6 * pulse) : 0), radius: 10)
                        .shadow(color: .white.opacity(active ? 0.75 * pulse : 0), radius: 4)
                        .opacity(active ? 1 : 0)
                        .animation(.easeInOut(duration: 0.32), value: active)
                }
            }
    }

    /// 翻牌：机械翻页牌沿 X 轴翻转拍入
    private func flipboardWord(p: Double) -> some View {
        let flipP = min(max(p * 1.45, 0), 1)
        let eased = flipP * flipP * (3 - 2 * flipP)
        let angle: Double = (active && !reduceMotion) ? (1.0 - eased) * -86.0 : 0

        return Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(active ? (0.30 + 0.70 * eased) : 0.48))
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), anchor: .center, perspective: 0.5)
    }

    /// 实时PV：电影级居中大字弹性弹入
    private func realtimePVWord(p: Double) -> some View {
        let pop = sin(p * .pi)
        let scale: CGFloat = (active && !reduceMotion) ? CGFloat(0.92 + 0.08 * p + 0.10 * pop) : 1.0
        return dynamicWord(p: p)
            .scaleEffect(scale)
    }

    /// 全息：流动彩虹全息渐变扫描
    private func hologramWord(p: Double) -> some View {
        let shift = CGFloat(0.5 + 0.5 * sin(time * 1.6 + Double(tokenIndex) * 0.35))
        let gradient = LinearGradient(
            colors: [
                Color(red: 0.45, green: 0.95, blue: 1.0),
                Color(red: 0.74, green: 0.56, blue: 1.0),
                Color(red: 1.0, green: 0.52, blue: 0.78),
                Color(red: 1.0, green: 0.90, blue: 0.55),
            ],
            startPoint: UnitPoint(x: shift * 0.4, y: 0),
            endPoint: UnitPoint(x: 0.6 + shift * 0.4, y: 1)
        )

        return Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(active ? 0.32 : 0.48))
            .overlay(alignment: .leading) {
                if withFill {
                    Text(text)
                        .lineLimit(1)
                        .foregroundStyle(gradient)
                        .mask { SoftEdgeMask(progress: p, feather: 0.28) }
                        .shadow(color: Color.cyan.opacity(active ? 0.38 : 0), radius: 6)
                        .opacity(active ? 1 : 0)
                        .animation(.easeInOut(duration: 0.32), value: active)
                }
            }
    }
}

/// 星尘 / 流沙粒子画布：无状态确定性粒子群，随唱词进度聚拢消散。
private struct LyricStardustCanvas: View {
    let seed: Int
    let scatter: Double
    let opacity: Double
    let time: TimeInterval
    var warmTint: Bool = false

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
            let particleCount = 14
            for i in 0..<particleCount {
                let h1 = Self.hash(seed ^ (i &* 73856093))
                let h2 = Self.hash(seed ^ (i &* 19349663))
                let h3 = Self.hash(seed ^ (i &* 83492791))

                let baseX = size.width * CGFloat(h1)
                let baseY = size.height * CGFloat(h2)
                let angle = h3 * .pi * 2.0
                let radius = CGFloat(scatter * (4.0 + 10.0 * h3))
                let wobble = CGFloat(sin(time * 3.5 + Double(i)) * 1.4 * scatter)

                let x = baseX + cos(CGFloat(angle)) * radius + wobble
                let y = baseY + sin(CGFloat(angle)) * radius - CGFloat(scatter * 2.5)
                let dotSize = CGFloat(1.3 + 2.0 * h1)
                let alpha = opacity * (0.45 + 0.55 * abs(sin(time * 4.0 + Double(i))))

                let rect = CGRect(x: x - dotSize * 0.5, y: y - dotSize * 0.5, width: dotSize, height: dotSize)
                let color = warmTint
                    ? Color(red: 1.0, green: 0.94, blue: 0.80).opacity(alpha)
                    : Color.white.opacity(alpha)
                ctx.fill(Path(ellipseIn: rect), with: .color(color))
            }
        }
    }

    private static func hash(_ value: Int) -> Double {
        var x = UInt64(bitPattern: Int64(value))
        x ^= x >> 33
        x &*= 0xff51afd7ed558ccd
        x ^= x >> 33
        x &*= 0xc4ceb9fe1a85ec53
        x ^= x >> 33
        return Double(x & 0xFFFF) / 65535.0
    }
}

/// 带居中羽化边缘的从左到右揭开。
///
/// 以前 `edge = p * (1 + 0.42)` 会让羽化前沿提前跑出 42%，拉长音唱到 70% 时整字就提前亮满，
/// 视觉上明显「超过人声」。改为以 `p` 为中心做对称窄羽化（`feather = 0.24`），
/// 并在两端自然收口，拉长音全程紧咬人声不超前。
private struct SoftEdgeMask: View {
    let progress: Double
    var feather: Double = 0.24

    var body: some View {
        // 始终保持单一 LinearGradient 视图类型：绝不在 0 / 0...1 / 1 之间切换 Color 与 LinearGradient，
        // 彻底消除每个字起唱与唱完瞬间销毁重建 CALayer 遮罩带来的微掉帧。
        let p = min(max(progress, 0), 1)
        let half = feather * 0.5
        let solid: Double = p <= 0.001 ? 0 : (p >= 0.999 ? 1 : min(max(p - half, 0), 1))
        let clear: Double = p <= 0.001 ? 0 : (p >= 0.999 ? 1 : min(max(p + half, 0), 1))
        let leadingColor: Color = p <= 0.001 ? .clear : .white
        let trailingColor: Color = p >= 0.999 ? .white : .clear

        LinearGradient(
            stops: [
                .init(color: leadingColor, location: 0),
                .init(color: leadingColor, location: solid),
                .init(color: trailingColor, location: clear),
                .init(color: trailingColor, location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

// MARK: - 间奏

/// 间奏 / 前奏三点（Apple Music 质感）：
/// 1. 进场：三颗点带 80ms 错峰轻弹出现，不生硬；
/// 2. 过程：按时间依次从雾白点亮到纯白（直观感知还剩多久开口），叠加柔和的相位波浪呼吸；
/// 3. 临唱收束：下一句开始前 0.65s 先轻微蓄力膨胀提示「准备开唱」，最后 0.4s 柔和缩隐让位。
private struct InterludeDots: View {
    let row: LyricRow
    let isCurrent: Bool
    let player: AudioPlayer
    let offset: TimeInterval

    private static func backOut(_ t: Double) -> Double {
        let p = min(max(t, 0), 1)
        let c1 = 1.70158
        let c3 = c1 + 1
        let inv = p - 1
        return 1 + c3 * inv * inv * inv + c1 * inv * inv
    }

    /// 临唱前 0.65s 蓄力轻膨 → 最后 0.40s 柔和收束淡出（抽成纯函数避免 @ViewBuilder 误判 if/else）。
    private static func exitEnvelope(remaining: TimeInterval, total: TimeInterval) -> (scale: Double, opacity: Double) {
        let exitWindow = min(0.65, total * 0.45)
        let anticSpan = exitWindow * 0.38
        let shrinkSpan = max(exitWindow - anticSpan, 0.05)

        if remaining < shrinkSpan {
            let u = min(max(remaining / shrinkSpan, 0), 1)
            let smooth = u * u * (3 - 2 * u)
            return (0.32 + 0.82 * smooth, smooth)
        } else if remaining < exitWindow {
            let u = min(max((exitWindow - remaining) / max(anticSpan, 0.05), 0), 1)
            let swell = sin(u * .pi * 0.5)
            return (1.0 + 0.14 * swell, 1.0)
        }
        return (1.0, 1.0)
    }

    var body: some View {
        let _ = isCurrent ? player.elapsed : 0

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !(isCurrent && player.isPlaying))) { _ in
            let time = player.playbackTime() + offset
            let total = max(row.end - row.start, 0.1)
            let elapsedInRow = max(time - row.start, 0)
            let fraction = min(max(elapsedInRow / total, 0), 1)
            let remaining = max(row.end - time, 0)
            let exit = Self.exitEnvelope(remaining: remaining, total: total)

            HStack(spacing: 11) {
                ForEach(0..<3, id: \.self) { index in
                    // 错峰弹性进场（每颗点晚 80ms）
                    let dotEnterT = min(max((elapsedInRow - Double(index) * 0.08) / 0.36, 0), 1)
                    let dotEnterScale = Self.backOut(dotEnterT)
                    let dotEnterOpacity = min(max(dotEnterT * 1.4, 0), 1)

                    // 顺序进度点亮（smoothstep）
                    let raw = min(max(fraction * 3.0 - Double(index), 0), 1)
                    let lit = raw * raw * (3 - 2 * raw)

                    // 去掉 1~2pt 的上下 offset 位移（小圆点慢速纵向移动会被像素网格吸附成一格一格的顿挫）；
                    // 改为水平基线纹丝不动 + 纯缩放呼吸与柔和亮度波浪，配合 drawingGroup 做 Metal 亚像素抗锯齿。
                    let phase = time * 2.0 * .pi / 2.0 - Double(index) * 0.65
                    let wave = sin(phase)
                    let breathe = 1.0 + (0.06 + 0.11 * lit) * wave

                    let dotScale = max(0.01, dotEnterScale * (0.86 + 0.18 * lit) * breathe)
                    let dotOpacity = min(max(dotEnterOpacity * (0.24 + 0.72 * lit + 0.06 * wave), 0), 1)

                    Circle()
                        .fill(Color.white)
                        .opacity(dotOpacity)
                        .frame(width: 12, height: 12)
                        .shadow(color: .white.opacity(0.18 * lit), radius: 3 * lit, x: 0, y: 0)
                        .scaleEffect(dotScale)
                }
            }
            .scaleEffect(exit.scale, anchor: .center)
            .opacity(exit.opacity)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
    }
}
