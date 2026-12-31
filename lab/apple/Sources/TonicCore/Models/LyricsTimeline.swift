import Foundation

// MARK: - 逐字单元

/// 渲染用的最小单元：一个字 / 一个英文单词 / 一个音节，带自己的起止时间（秒，歌词时间轴）。
///
/// 和服务端 `words` 的区别：空白已经折进 `spaceAfter`，标点已经并进前一个字，
/// 并且算好了「这里能不能换行」——英文不能把一个单词从中间断开，中文每个字之后都可以断。
public struct LyricToken: Sendable, Hashable {
    public let text: String
    public let start: TimeInterval
    public let end: TimeInterval
    /// 后面跟着一个空格（渲染时补一个固定宽度的空隙）。
    public let spaceAfter: Bool
    /// 这个单元之后允许换行。
    public let breakAfter: Bool
    /// 对应当前字 / 词的拼音或罗马音（用于逐字正上方对齐注音）。
    public let roman: String

    public init(
        text: String,
        start: TimeInterval,
        end: TimeInterval,
        spaceAfter: Bool,
        breakAfter: Bool,
        roman: String = ""
    ) {
        self.text = text
        self.start = start
        self.end = end
        self.spaceAfter = spaceAfter
        self.breakAfter = breakAfter
        self.roman = roman
    }

    /// 已唱到的比例（0...1）。用这个字自己的时长，所以每个字的快慢都是它自己的。
    public func progress(at time: TimeInterval) -> Double {
        let span = end - start
        guard span > 0.001 else { return time >= start ? 1 : 0 }
        return min(max((time - start) / span, 0), 1)
    }
}

extension LyricLine {
    /// 这一行真正唱完的时间：整行 `end` 和最后一个字的 `end` 取大。
    /// 服务端的行 `end` 经常比最后一个字早一点点，直接用会让间奏判断提前。
    public var effectiveEnd: TimeInterval {
        let lastWord = words.map(\.endTime).max() ?? 0
        return max(endTime, lastWord, startTime)
    }

    /// 服务端是否提供了真正可用的逐字时间（而非仅行级时间戳或退化的整句单 word）。
    public var hasRealWordTiming: Bool {
        LyricTokenizer.hasRealWordTiming(self)
    }

    /// 切成可渲染的逐字单元。
    ///
    /// - 服务端给了逐字时间（`words`）就按它来；
    /// - 只有整行时间的歌词，按字数把整行时长摊给每个字，保留兼容能力。
    public func tokens() -> [LyricToken] {
        LyricTokenizer.tokens(for: self)
    }
}

enum LyricTokenizer {
    private struct Piece {
        var text: String
        var start: TimeInterval
        var end: TimeInterval
        var spaceAfter: Bool
        var roman: String = ""
    }

    private typealias Raw = (text: String, start: TimeInterval, end: TimeInterval, roman: String)

    static func tokens(for line: LyricLine) -> [LyricToken] {
        // 服务端的逐字数据不一定可信：
        // - 整句只有一个 word / 一个 word 里塞了好几个字：遮罩会同时扫过这句换行后的所有行；
        // - 所有 word 的时间都等于整行时间：整句一起亮。
        // 所以逐字数据先过一遍：时间不可用就整行重新摊，太粗的 word 再细分到「一字 / 一词」。
        let raw: [Raw] = hasUsableTiming(line.words)
            ? refine(line)
            : synthesize(line)

        var pieces: [Piece] = []
        for item in raw {
            let text = item.text
            let hasLeading = text.first?.isWhitespace ?? false
            let hasTrailing = text.last?.isWhitespace ?? false
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

            if hasLeading, !pieces.isEmpty {
                pieces[pieces.count - 1].spaceAfter = true
            }
            if trimmed.isEmpty {
                // 纯空白 / 换气：不占单元，只在前一个字后面留个空
                if !pieces.isEmpty { pieces[pieces.count - 1].spaceAfter = true }
                continue
            }

            // 标点贴着前一个字：不然换行时会出现一行以「，」开头
            if let last = pieces.last, !hasLeading, !last.spaceAfter, isPunctuationOnly(trimmed) {
                pieces[pieces.count - 1].text += trimmed
                pieces[pieces.count - 1].end = max(last.end, item.end)
                pieces[pieces.count - 1].spaceAfter = hasTrailing
                continue
            }

            pieces.append(Piece(
                text: trimmed,
                start: item.start,
                end: max(item.end, item.start),
                spaceAfter: hasTrailing,
                roman: item.roman.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }

        // 若逐字没有自带 roman，尝试把整行 `line.roman` 按空格一一对齐到含文字的 token 上
        if !pieces.contains(where: { !$0.roman.isEmpty }) {
            let syllables = line.roman
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
            if !syllables.isEmpty {
                let wordIndices = pieces.indices.filter { !isPunctuationOnly(pieces[$0].text) }
                if syllables.count == wordIndices.count {
                    for (syl, idx) in zip(syllables, wordIndices) {
                        pieces[idx].roman = syl
                    }
                }
            }
        }

        return pieces.enumerated().map { index, piece in
            let next = index + 1 < pieces.count ? pieces[index + 1] : nil
            var canBreak = piece.spaceAfter || next == nil
            if !canBreak, let tail = piece.text.unicodeScalars.last, isCJK(tail) { canBreak = true }
            if !canBreak, let head = next?.text.unicodeScalars.first, isCJK(head) { canBreak = true }
            return LyricToken(
                text: piece.text,
                start: piece.start,
                end: piece.end,
                spaceAfter: piece.spaceAfter,
                breakAfter: canBreak,
                roman: piece.roman
            )
        }
    }

    /// 逐字时间能不能用：至少要有两个不同的开始时间（否则等于没有逐字）。
    private static func hasUsableTiming(_ words: [LyricWord]) -> Bool {
        guard !words.isEmpty else { return false }
        if words.count == 1 { return words[0].end > words[0].start }
        return Set(words.map(\.start)).count > 1
    }

    /// 供渲染层判断：这行歌词是真正的逐字卡拉 OK，还是普通 LRC（行级时间戳）。
    ///
    /// 普通 LRC 不应该强行按字数匀速扫光（慢歌拖音/换气时会明显跑偏），而应使用整行柔和点亮。
    static func hasRealWordTiming(_ line: LyricLine) -> Bool {
        let words = line.words
        guard !words.isEmpty else { return false }
        if words.count == 1 {
            guard words[0].end > words[0].start else { return false }
            let segments = split(words[0].text)
            let nonEmptyCount = segmentWeights(for: segments).filter { $0 > 0 }.count
            return nonEmptyCount <= 1
        }
        return Set(words.map(\.start)).count > 1
    }

    /// 服务端给了可用的逐字数据：补全缺失的结束时间，再把太粗的 word 细分。
    private static func refine(_ line: LyricLine) -> [Raw] {
        let words = line.words
        var result: [Raw] = []
        for (index, word) in words.enumerated() {
            var end = word.endTime
            if end <= word.startTime {
                // 只给了开始时间：到下一个字开始为止
                end = index + 1 < words.count
                    ? words[index + 1].startTime
                    : max(line.effectiveEnd, word.startTime)
            }
            result.append(contentsOf: subdivide(word.text, from: word.startTime, to: end, roman: word.roman))
        }
        return result
    }

    /// 一个 word 里如果有多个字 / 多个词，按字数把它的时长摊开；单个字 / 音节原样返回。
    private static func subdivide(_ text: String, from start: TimeInterval, to end: TimeInterval, roman: String = "") -> [Raw] {
        let segments = split(text)
        let weights = segmentWeights(for: segments)
        guard weights.filter({ $0 > 0 }).count > 1 else { return [(text, start, end, roman)] }
        let syllables = roman.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let nonEmptyIndices = weights.indices.filter { weights[$0] > 0 }
        var perSegmentRoman = Array(repeating: "", count: segments.count)
        if syllables.count == nonEmptyIndices.count {
            for (syl, idx) in zip(syllables, nonEmptyIndices) {
                perSegmentRoman[idx] = syl
            }
        }
        return spread(segments, weights: weights, from: start, to: end, romans: perSegmentRoman)
    }

    /// 没有可用的逐字数据：中文一字一个单元，英文一词一个单元，时长按字数摊。
    private static func synthesize(_ line: LyricLine) -> [Raw] {
        let segments = split(line.text)
        let weights = segmentWeights(for: segments)
        let begin = line.startTime
        let end = max(line.effectiveEnd, begin + 0.2)
        guard weights.reduce(0, +) > 0 else {
            // 整句只有标点（「……」「—」）：没有「字」可摊时间，但这句不能凭空消失，
            // 否则歌词页会多出一个空白行
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [(text, begin, end, "")]
        }
        let syllables = line.roman.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let nonEmptyIndices = weights.indices.filter { weights[$0] > 0 }
        var perSegmentRoman = Array(repeating: "", count: segments.count)
        if syllables.count == nonEmptyIndices.count {
            for (syl, idx) in zip(syllables, nonEmptyIndices) {
                perSegmentRoman[idx] = syl
            }
        }
        return spread(segments, weights: weights, from: begin, to: end, romans: perSegmentRoman)
    }

    /// 切成「一个汉字 / 一个英文词（带尾随空白）」。
    private static func split(_ text: String) -> [String] {
        var segments: [String] = []
        var buffer = ""

        func flush() {
            if !buffer.isEmpty {
                segments.append(buffer)
                buffer = ""
            }
        }

        for ch in text {
            if !ch.isWhitespace, let last = buffer.last, last.isWhitespace { flush() }

            if !ch.isWhitespace, let scalar = ch.unicodeScalars.first, isCJK(scalar) {
                flush()
                buffer = String(ch)
            } else {
                if let last = buffer.last, !last.isWhitespace,
                   let scalar = last.unicodeScalars.first, isCJK(scalar) {
                    flush()
                }
                buffer.append(ch)
            }
        }
        flush()
        return segments
    }

    private static func segmentWeights(for segments: [String]) -> [Double] {
        segments.map { segment in
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            // 空白和标点不占唱的时间，否则一句话里每个逗号都会拖慢后面的字
            if trimmed.isEmpty || isPunctuationOnly(trimmed) { return 0 }
            return Double(trimmed.count)
        }
    }

    private static func spread(
        _ segments: [String],
        weights: [Double],
        from start: TimeInterval,
        to end: TimeInterval,
        romans: [String] = []
    ) -> [Raw] {
        let total = weights.reduce(0, +)
        guard total > 0 else { return [] }
        var cursor = start
        var result: [Raw] = []
        for (index, (segment, weight)) in zip(segments, weights).enumerated() {
            let span = (end - start) * weight / total
            let r = index < romans.count ? romans[index] : ""
            result.append((segment, cursor, cursor + span, r))
            cursor += span
        }
        return result
    }

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x9FFF,      // 部首 / 符号 / 假名 / 汉字
             0xF900...0xFAFF,      // 兼容汉字
             0xFF00...0xFFEF,      // 全角
             0x20000...0x2FA1F:    // 扩展汉字
            return true
        default:
            return false
        }
    }

    private static func isPunctuationOnly(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) }
    }
}

// MARK: - 行 / 间奏

/// 歌词页里的一行：要么是一句歌词，要么是一段间奏（前奏也算）。
public struct LyricRow: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case line
        case interlude
    }

    /// 在 `rows` 里的下标，也是 SwiftUI 的行 id（不用 `start`，同一时间出现两行很常见）。
    public let id: Int
    public let kind: Kind
    public let start: TimeInterval
    public let end: TimeInterval
    public let translation: String
    /// 拼音 / 罗马音（来自服务端 `roman` 或逐字 `r` 拼接）。
    public let roman: String
    public let tokens: [LyricToken]
    /// 是否有服务端真实逐字时间戳。false 表示普通行级 LRC，渲染层使用原生 Text 柔和整行高亮。
    public let hasWordTiming: Bool
    /// 是否为同时间戳对唱 / 和声中的副声部行（与前一行同时开唱），渲染层可做右对齐区分。
    public let isSecondaryVoice: Bool
    /// 是否为独立的括号背景和声行（如 `(Ooh yeah)` / `（和声…）`），渲染为更精致的小号副行。
    public let isBackgroundVocal: Bool
    /// 是否为开头连续的制作名单 / 简介信息行（保留全部文字，渲染层用紧凑排版与平滑滚动，避免快切抽搐）。
    public let isCredit: Bool

    public var isInterlude: Bool { kind == .interlude }

    /// 这一句的纯文本。token 之间按 `spaceAfter` 补空格（英文逐词歌词不补会粘成一串）。
    /// 无障碍朗读、控制中心第二行、以及普通 LRC 原生渲染都用它。
    public var plainText: String {
        var text = ""
        for token in tokens {
            text += token.text
            if token.spaceAfter { text += " " }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(
        id: Int,
        kind: Kind,
        start: TimeInterval,
        end: TimeInterval,
        translation: String,
        roman: String = "",
        tokens: [LyricToken],
        hasWordTiming: Bool = true,
        isSecondaryVoice: Bool = false,
        isBackgroundVocal: Bool = false,
        isCredit: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.translation = translation
        self.roman = roman
        self.tokens = tokens
        self.hasWordTiming = hasWordTiming
        self.isSecondaryVoice = isSecondaryVoice
        self.isBackgroundVocal = isBackgroundVocal
        self.isCredit = isCredit
    }
}

/// 一首歌的完整歌词时间轴。
///
/// 三件事都收在这里，UI 只管画：
/// 1. **offset**：服务端给的 `offset_ms`，播放时间 + offset = 歌词时间；
/// 2. **找当前行**：二分查找，拖进度条 / 倒退都对，同时支持同时间戳对唱多行共亮；
/// 3. **间奏**：两句之间空了 5 秒以上（或前奏 3 秒以上）就插一行，UI 画成三个点。
public struct LyricsTimeline: Sendable {
    /// 判定为「同时开唱的对唱 / 和声行」的最大起始时间差（秒）。
    public static let simultaneousThreshold: TimeInterval = 0.05

    public let rows: [LyricRow]
    public let offset: TimeInterval
    /// 识别出的副歌 / 高潮起始位置（**播放器时间**，秒）；识别不到时为 nil。
    public let chorusTime: TimeInterval?
    /// 每次构建一个新值，SwiftUI 的 `.task(id:)` 靠它判断「换歌了」。
    public let identity: UUID

    public static let empty = LyricsTimeline(rows: [], offset: 0)

    public var hasLines: Bool { rows.contains { !$0.isInterlude } }
    public var hasTranslation: Bool { rows.contains { !$0.translation.isEmpty } }
    public var hasRoman: Bool {
        rows.contains { !$0.roman.isEmpty || $0.tokens.contains { !$0.roman.isEmpty } }
    }

    public init(rows: [LyricRow], offset: TimeInterval, chorusTime: TimeInterval? = nil) {
        self.rows = rows
        self.offset = offset
        self.chorusTime = chorusTime
        self.identity = UUID()
    }

    public init(
        lyrics: EnhancedLyrics,
        interludeThreshold: TimeInterval = 5,
        introThreshold: TimeInterval = 3
    ) {
        // 同一个 start 的行保持服务端给的顺序（`sorted` 不保证稳定，所以带上下标）
        let sorted = lyrics.lines
            .enumerated()
            .sorted { lhs, rhs in
                lhs.element.start != rhs.element.start
                    ? lhs.element.start < rhs.element.start
                    : lhs.offset < rhs.offset
            }
            .map { $0.element }
            .filter { line in
                if !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                return line.words.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }

        var rows: [LyricRow] = []

        func addInterlude(from start: TimeInterval, to end: TimeInterval) {
            rows.append(LyricRow(
                id: rows.count, kind: .interlude,
                start: start, end: end, translation: "", tokens: [],
                hasWordTiming: false, isSecondaryVoice: false
            ))
        }

        if let first = sorted.first, first.startTime >= introThreshold {
            addInterlude(from: 0, to: first.startTime)
        }

        // 先按结构识别开头连续的制作名单块（如《天地龙鳞》开头 60+ 行），一个字都不删，
        // 只打上 `isCredit` 标记，渲染层用轻量紧凑排版 + 无回弹顺滑滚动，避免快切时动画堆叠错乱。
        var creditPrefixCount = 0
        for line in sorted.prefix(150) {
            if Self.looksLikeCreditLine(line) {
                creditPrefixCount += 1
            } else {
                break
            }
        }

        var lastLineStart: TimeInterval?

        for (index, line) in sorted.enumerated() {
            let credit = index < creditPrefixCount || Self.isMetadataCreditLine(line.text)
            let isSecondary: Bool
            if !credit,
               line.startTime >= 1.0,
               let prevStart = lastLineStart,
               abs(line.startTime - prevStart) <= Self.simultaneousThreshold {
                isSecondary = true
            } else {
                isSecondary = false
                lastLineStart = credit ? nil : line.startTime
            }

            let bgVocal = !credit && Self.isBackgroundVocalLine(line.text)
            let directRoman = line.roman.trimmingCharacters(in: .whitespacesAndNewlines)
            let romanText: String
            if !directRoman.isEmpty {
                romanText = directRoman
            } else {
                romanText = line.words
                    .map { $0.roman.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            rows.append(LyricRow(
                id: rows.count, kind: .line,
                start: line.startTime, end: line.effectiveEnd,
                translation: line.translation,
                roman: romanText,
                tokens: line.tokens(),
                // 开头简介/制作名单也保留真实逐字时间（由渲染层按速度自适应调度，快的快、慢的慢）
                hasWordTiming: line.hasRealWordTiming,
                isSecondaryVoice: isSecondary,
                isBackgroundVocal: bgVocal,
                isCredit: credit
            ))

            if index + 1 < sorted.count {
                let gapStart = line.effectiveEnd
                let gapEnd = sorted[index + 1].startTime
                if gapEnd - gapStart >= interludeThreshold {
                    addInterlude(from: gapStart, to: gapEnd)
                }
            }
        }

        let chorus = Self.detectChorusTime(rows: rows, offset: lyrics.offset)
        self.init(rows: rows, offset: lyrics.offset, chorusTime: chorus)
    }

    /// 结构化判断单行是否像开头制作名单（与服务端 `clean.py` 一致，不依赖穷举词表）。
    private static func looksLikeCreditLine(_ line: LyricLine) -> Bool {
        let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if isMetadataCreditLine(trimmed) { return true }
        // 「标签：内容」且标签 <= 16 字、不含句子标点
        if let colon = trimmed.range(of: "：") ?? trimmed.range(of: ":") {
            let prefix = trimmed[..<colon.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let hasSentencePunct = prefix.contains { "。，！？；…,.!?".contains($0) }
            if !prefix.isEmpty && prefix.count <= 16 && !hasSentencePunct {
                return true
            }
        }
        // 「张三/李四/王五」名单行或「xxx团队」小标题
        if trimmed.contains("/") || trimmed.contains("、") {
            let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "、" })
            if parts.count >= 2 && parts.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).count <= 16 }) {
                return true
            }
        }
        let sectionSuffixes = ["团队", "名单", "阵容", "人员", "鸣谢", "致谢", "工作组", "筹备组"]
        if trimmed.count <= 18 && sectionSuffixes.contains(where: { trimmed.hasSuffix($0) }) {
            return true
        }
        // KRC 占位时间：整行 <= 1.5s 且平均每字 <= 60ms
        let span = line.effectiveEnd - line.startTime
        if trimmed.count >= 2 && span > 0 && span <= 1.5 && (span / Double(trimmed.count)) <= 0.06 {
            return true
        }
        return false
    }

    /// 识别开头的作词/作曲/编曲/制作人等制作信息行：这些行常共用 00:00 或相近时间戳，
    /// 不应被误判为「同时间戳对唱副声部」而右对齐。
    private static func isMetadataCreditLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let colonRange = trimmed.range(of: "：") ?? trimmed.range(of: ":") else {
            return false
        }
        let prefix = trimmed[..<colonRange.lowerBound].lowercased()
        let keywords = [
            "词", "曲", "编曲", "制作", "和声", "混音", "母带", "录音", "出品", "监制", "发行",
            "统筹", "策划", "文案", "设计", "封面", "宣传", "推广", "版权", "吉他", "贝斯", "钢琴",
            "弦乐", "鼓", "笛", "箫", "琵琶", "古筝", "二胡", "配唱", "人声", "op", "sp",
            "lyricist", "composer", "arranger", "producer", "mixer", "mastering", "vocal",
            "backing", "guitar", "bass", "drum", "piano", "string", "recording", "studio",
        ]
        return keywords.contains { prefix.contains($0) }
    }

    /// 识别独立的括号背景和声行（如 `(Ooh yeah)` / `（和声）`）。
    private static func isBackgroundVocalLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return false }
        let isASCIIParen = trimmed.hasPrefix("(") && trimmed.hasSuffix(")")
        let isCJKParen = trimmed.hasPrefix("（") && trimmed.hasSuffix("）")
        return isASCIIParen || isCJKParen
    }

    /// 从歌词重复段落里自动识别副歌起始时间（播放器时间，秒）。
    ///
    /// 流行歌的副歌通常是 2 句以上连续重复的段落（至少间隔 18 秒再次出现），
    /// 且首次进入副歌落在整首歌 14% ~ 68% 的区间里；没有重复段落的歌返回 nil，不强行画假点。
    private static func detectChorusTime(rows: [LyricRow], offset: TimeInterval) -> TimeInterval? {
        let lines = rows.filter { !$0.isInterlude && !$0.isSecondaryVoice }
        guard lines.count >= 6, let first = lines.first, let last = lines.last else { return nil }
        let totalSpan = last.end - first.start
        guard totalSpan >= 45 else { return nil }

        let norms = lines.map { normalizeForChorus($0.plainText) }
        let minStart = first.start + max(15, totalSpan * 0.14)
        let maxStart = first.start + totalSpan * 0.68
        let sweetStart = first.start + totalSpan * 0.22
        let sweetEnd = first.start + totalSpan * 0.55

        var bestScore = -1
        var bestStart: TimeInterval?

        for i in 0..<lines.count {
            let start = lines[i].start
            guard start >= minStart, start <= maxStart else { continue }
            guard norms[i].count >= 3 else { continue }

            var maxRun = 0
            var repeatCount = 0
            var lastRepeatTime = start

            for j in (i + 1)..<lines.count {
                guard lines[j].start - start >= 18 else { continue }
                guard norms[j] == norms[i] else { continue }

                var run = 1
                while i + run < lines.count, j + run < lines.count,
                      !norms[i + run].isEmpty,
                      norms[i + run] == norms[j + run] {
                    run += 1
                }
                if run > maxRun { maxRun = run }
                if lines[j].start - lastRepeatTime >= 15 {
                    repeatCount += 1
                    lastRepeatTime = lines[j].start
                }
            }

            // 至少 2 句连续重复（经典副歌块），或单句长钩子重复 3 次以上
            guard maxRun >= 2 || (repeatCount >= 2 && norms[i].count >= 5) else { continue }

            var score = maxRun * 10 + repeatCount * 4
            if start >= sweetStart && start <= sweetEnd {
                score += 6
            }
            // 同分保留更早出现的起点（即副歌第一句）
            if score > bestScore {
                bestScore = score
                bestStart = start
            }
        }

        guard let bestStart else { return nil }
        return max(bestStart - offset, 0)
    }

    private static func normalizeForChorus(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 过滤制作信息行（如「词：xxx」「编曲：xxx」）
        if trimmed.contains("：") || trimmed.contains(":") { return "" }
        let filtered = trimmed.lowercased().unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
        }
        return String(String.UnicodeScalarView(filtered))
    }

    // MARK: 时间换算

    /// 播放器时间 → 歌词时间。
    public func lyricTime(at playbackTime: TimeInterval) -> TimeInterval {
        playbackTime + offset
    }

    /// 歌词时间 → 播放器时间（点一行歌词跳转时用）。
    public func playbackTime(forLyricTime lyricTime: TimeInterval) -> TimeInterval {
        lyricTime - offset
    }

    /// 当前行；还没到第一行时返回 nil。
    public func index(at playbackTime: TimeInterval) -> Int? {
        index(atLyricTime: lyricTime(at: playbackTime))
    }

    public func index(atLyricTime time: TimeInterval) -> Int? {
        var low = 0
        var high = rows.count - 1
        var result: Int?
        while low <= high {
            let mid = (low + high) / 2
            if rows[mid].start <= time {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }

    /// 当前时刻所有活跃行（普通句仅包含 1 行；同时间戳的对唱 / 和声行会一起返回）。
    public func activeIndices(at playbackTime: TimeInterval) -> Set<Int> {
        activeIndices(atLyricTime: lyricTime(at: playbackTime))
    }

    public func activeIndices(atLyricTime time: TimeInterval) -> Set<Int> {
        guard let primary = index(atLyricTime: time), rows.indices.contains(primary) else {
            return []
        }
        var result: Set<Int> = [primary]
        let anchorRow = rows[primary]
        guard !anchorRow.isInterlude, !anchorRow.isCredit else { return result }

        // 向前收拢所有与当前行同时开唱的声部行（跳过制作名单行，避免多行简介与首句歌词一起高亮）
        var cursor = primary - 1
        while cursor >= 0 {
            let candidate = rows[cursor]
            guard !candidate.isInterlude,
                  !candidate.isCredit,
                  abs(candidate.start - anchorRow.start) <= Self.simultaneousThreshold else {
                break
            }
            result.insert(cursor)
            cursor -= 1
        }
        return result
    }
}
