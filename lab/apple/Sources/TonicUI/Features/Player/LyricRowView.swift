import SwiftUI
import TonicCore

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
    /// 传引用而不是传时间：这样只有「当前行」会订阅 `elapsed`，别的行不会被 0.25s 的进度叫醒。
    let player: AudioPlayer
    let offset: TimeInterval
    let onTap: () -> Void

    private var isCurrent: Bool { isActive }
    private var horizontalAlignment: HorizontalAlignment { row.isSecondaryVoice ? .trailing : .leading }
    private var frameAlignment: Alignment { row.isSecondaryVoice ? .topTrailing : .topLeading }
    private var textAlignment: TextAlignment { row.isSecondaryVoice ? .trailing : .leading }
    private var scaleAnchor: UnitPoint { row.isSecondaryVoice ? .topTrailing : .topLeading }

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
                if row.hasWordTiming || hasInlineRubyRoman {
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
                            ForEach(Array(row.tokens.enumerated()), id: \.offset) { _, token in
                                LyricWordView(
                                    text: token.text,
                                    roman: hasInlineRubyRoman ? token.roman : "",
                                    progress: progress(of: token, at: time),
                                    duration: max(token.end - token.start, 0),
                                    active: isCurrent,
                                    withFill: withFill,
                                    reduceMotion: reduceMotion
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

    private var scale: CGFloat {
        if row.isInterlude { return isCurrent ? 1 : 0.5 }
        if isCurrent { return 1.0 }
        if isBrowsing { return 0.97 }
        return 0.95
    }

    private var rowOpacity: Double {
        if row.isInterlude { return isCurrent ? 1 : 0 }
        if isCurrent { return row.isSecondaryVoice ? 0.94 : 1 }
        if isBrowsing { return 0.92 }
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

// MARK: - 一个字

private struct LyricWordView: View, Equatable {
    let text: String
    var roman: String = ""
    let progress: Double
    /// 这个字 / 音节的持续时长（秒），长音会有更明显的 Apple Music 发光与微放大绽放感。
    let duration: TimeInterval
    let active: Bool
    /// false：纯文字，不带扫光那一层。
    let withFill: Bool
    let reduceMotion: Bool

    var body: some View {
        let p = min(max(progress, 0), 1)
        // 长音权重（0...1）：超过 0.45 秒的拖腔字用平滑的亮度柔光（256 级 alpha，无像素网格阶梯感）表达余韵
        let sustain = min(max((duration - 0.45) / 0.9, 0), 1)
        let singingPulse = sin(p * .pi)
        // 仅在「正在扫过当前字」期间点亮柔光；半径在整行激活期间保持恒定，
        // 避免字中段 glowRadius 在 0↔8 间突变触发离屏阴影缓冲重建卡顿。
        let glowOpacity = (active && withFill && !reduceMotion && p > 0.001 && p < 0.999)
            ? (0.18 + 0.28 * sustain) * singingPulse
            : 0
        let glowRadius: CGFloat = (active && withFill && !reduceMotion) ? 7 : 0

        // 几何上浮只在前 0.38 秒内流畅完成，绝不把 2pt 位移摊到 2~3 秒长音上导致「每秒跳 1 个像素」的顿挫感；
        // 所有字上浮终点统一为 -2.0pt，长音期间靠扫光与柔光平滑过渡，基线纹丝不动、零锯齿抖动。
        let liftSpan = min(max(duration, 0.12), 0.38)
        let liftP = duration > 0.001 ? min(max((p * duration) / liftSpan, 0), 1) : (p >= 0.5 ? 1 : 0)
        let liftEased = liftP * liftP * (3 - 2 * liftP)
        let liftY: CGFloat = (active && !reduceMotion) ? -2.0 * CGFloat(liftEased) : 0

        let wordBody = Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(active ? 0.38 : 0.50))
            .overlay(alignment: .leading) {
                if withFill {
                    // 保持单一稳定视图结构，绝不在扫光中途切换 if/else 导致 CALayer 销毁重建掉帧。
                    Text(text)
                        .lineLimit(1)
                        .foregroundStyle(Color.white)
                        .mask { SoftEdgeMask(progress: p) }
                        .shadow(color: .white.opacity(glowOpacity), radius: glowRadius, x: 0, y: 0)
                        .opacity(active ? 1 : 0)
                        .animation(.easeInOut(duration: 0.32), value: active)
                }
            }

        if roman.isEmpty {
            wordBody
                .offset(y: liftY)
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
            .offset(y: liftY)
            .animation(.easeInOut(duration: 0.32), value: active)
        }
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
