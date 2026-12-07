package com.tonicuisc.app.data.lyrics

import com.tonicuisc.app.data.model.EnhancedLyrics
import com.tonicuisc.app.data.model.LyricLine
import com.tonicuisc.app.data.model.LyricWord

// ---------------------------------------------------------------------------
// 歌词时间轴（纯 Kotlin，不依赖 Android）
//
// 这是 iOS 端 TonicCore/Models/Lyrics.swift + LyricsTimeline.swift 的移植：
// 这里只负责「把服务端给的歌词整理成可以直接画的模型」，UI 只管画。
// 1. 逐字单元：空白折进 spaceAfter、标点并进前一个字、算好换行点；
// 2. 行 / 间奏：两句之间空 5 秒以上（前奏 3 秒以上）插一行「三个点」；
// 3. 找当前行：二分查找，拖进度条 / 倒退都对；
// 4. offset：播放时间 + offset = 歌词时间。
//
// 所有时间统一用「秒（Double）」，和 iOS 的 TimeInterval 对齐；服务端的毫秒
// 只在这一层换算一次，UI 不再碰 /1000。
// ---------------------------------------------------------------------------

/**
 * 渲染用的最小单元：一个字 / 一个英文单词 / 一个音节，带自己的起止时间（秒）。
 *
 * 和服务端 `words` 的区别：空白已折进 [spaceAfter]，标点已并进前一个字，
 * 并且算好了「这里能不能换行」——英文不能把一个单词从中间断开，中文每个字
 * 之后都可以断。逐字扫光完全由每个单元自己的 s/e 决定快慢。
 */
data class LyricToken(
    val text: String,
    val start: Double,
    val end: Double,
    /** 后面跟着一个空格（渲染时补一个固定宽度的空隙）。 */
    val spaceAfter: Boolean,
    /** 这个单元之后允许换行。 */
    val breakAfter: Boolean,
) {
    /**
     * 已唱到的比例（0...1），用这个字自己的时长算。
     *
     * 和 iOS 一样：时长几乎为 0 的字（同一时间点上的两个字）按「到点即唱完」
     * 处理，避免除零得到 NaN 传到遮罩宽度上。
     */
    fun progressAt(timeSeconds: Double): Double {
        val span = end - start
        if (span <= 0.001) return if (timeSeconds >= start) 1.0 else 0.0
        return ((timeSeconds - start) / span).coerceIn(0.0, 1.0)
    }
}

/**
 * 歌词页里的一行：要么是一句歌词，要么是一段间奏（前奏也算）。
 *
 * [id] 是它在 rows 里的下标，也是渲染时的行 id——不能用 start 当 id，
 * 对唱 / 和声里两行同一时间开始非常常见（iOS 注释里特意强调过）。
 */
data class LyricRow(
    val id: Int,
    val isInterlude: Boolean,
    val start: Double,
    val end: Double,
    val translation: String,
    val tokens: List<LyricToken>,
) {
    /**
     * 这一句的纯文本。token 之间按 spaceAfter 补空格，否则英文逐词歌词会粘成
     * 一串（"Hello world" -> "Helloworld"）。无障碍朗读 / 播放页 header 用它。
     */
    val plainText: String
        get() {
            val builder = StringBuilder()
            for (token in tokens) {
                builder.append(token.text)
                if (token.spaceAfter) builder.append(' ')
            }
            return builder.toString().trim()
        }
}

/**
 * 一首歌的完整歌词时间轴。
 *
 * 两种构造方式：
 * - [LyricsTimeline] 直接给 rows + offset，方便测试 / 外部构造；
 * - 次级构造 [LyricsTimeline] 从 [EnhancedLyrics] 构建，自动插间奏、切 token。
 *
 * [offsetSeconds] 是服务端给的整首歌偏移：播放时间 + offset = 歌词时间。
 * 对齐人声全靠它，所以时间换算只在这里做一次，UI 不要再加减。
 */
class LyricsTimeline(
    val rows: List<LyricRow>,
    val offsetSeconds: Double,
) {
    /** 有没有真正的歌词行（只有间奏不算）。空歌词页用它决定要不要显示占位。 */
    val hasLines: Boolean
        get() = rows.any { !it.isInterlude }

    constructor(
        lyrics: EnhancedLyrics,
        interludeThreshold: Double = 5.0,
        introThreshold: Double = 3.0,
    ) : this(
        rows = buildTimelineRows(lyrics, interludeThreshold, introThreshold),
        offsetSeconds = lyrics.offsetMs / 1000.0,
    )

    // ---------------------------------------------------------------- 时间换算

    /** 播放器时间 → 歌词时间（加上 offset）。 */
    fun lyricTimeAt(playbackSeconds: Double): Double = playbackSeconds + offsetSeconds

    /** 歌词时间 → 播放器时间（点某一行 seek 时用，要减回去）。 */
    fun playbackTimeForLyricTime(lyricSeconds: Double): Double = lyricSeconds - offsetSeconds

    /** 当前行；还没到第一行时返回 null。 */
    fun indexAt(positionSeconds: Double): Int? = indexAtLyricTime(lyricTimeAt(positionSeconds))

    /**
     * 按歌词时间二分查找「最后一个 start <= time」的行。
     *
     * 返回的是 rows 的下标（= 行 id）。间奏也在 rows 里，所以查找结果
     * 自然会落在间奏行上，UI 画三个点即可。
     */
    fun indexAtLyricTime(lyricTime: Double): Int? {
        var low = 0
        var high = rows.size - 1
        var result: Int? = null
        while (low <= high) {
            val mid = (low + high) / 2
            if (rows[mid].start <= lyricTime) {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }

    companion object {
        /** 空时间轴（还没拿到歌词时用）。 */
        val empty: LyricsTimeline = LyricsTimeline(emptyList(), 0.0)
    }
}

// ---------------------------------------------------------------------------
// 构建：排序 + 过滤空行 + 插间奏
// ---------------------------------------------------------------------------

/**
 * 把服务端歌词整理成 rows。
 *
 * 和 iOS `LyricsTimeline.init(lyrics:)` 一致：
 * - 同一个 start 的行保持服务端给的顺序（sortedWith 带原下标，不依赖排序稳定性）；
 * - 整行只有空白的行直接丢掉；
 * - 前奏 ≥ introThreshold 秒插一行间奏；两句之间间隔 ≥ interludeThreshold 秒也插一行。
 *
 * 间奏判断用 [effectiveEndOf]（整行 end 和最后一个字的 end 取大）：服务端的行 end
 * 经常比最后一个字早一点点，直接用会让间奏提前开始。
 */
private fun buildTimelineRows(
    lyrics: EnhancedLyrics,
    interludeThreshold: Double,
    introThreshold: Double,
): List<LyricRow> {
    val sorted = lyrics.lines
        .withIndex()
        .sortedWith(
            compareBy<IndexedValue<LyricLine>>(
                { it.value.start },
                { it.index },
            ),
        )
        .map { it.value }
        .filter { it.text.isNotBlank() }

    val rows = ArrayList<LyricRow>(sorted.size + 4)

    fun addInterlude(from: Double, to: Double) {
        rows.add(
            LyricRow(
                id = rows.size,
                isInterlude = true,
                start = from,
                end = to,
                translation = "",
                tokens = emptyList(),
            ),
        )
    }

    val first = sorted.firstOrNull()
    if (first != null && first.startTime >= introThreshold) {
        addInterlude(0.0, first.startTime)
    }

    sorted.forEachIndexed { index, line ->
        val start = line.startTime
        val end = effectiveEndOf(line)
        rows.add(
            LyricRow(
                id = rows.size,
                isInterlude = false,
                start = start,
                end = end,
                translation = line.translation,
                tokens = LyricTokenizer.tokens(line),
            ),
        )
        val next = sorted.getOrNull(index + 1)
        if (next != null && next.startTime - end >= interludeThreshold) {
            addInterlude(end, next.startTime)
        }
    }
    return rows
}

/**
 * 这一行真正唱完的时间：整行 `end` 和最后一个字的 `end` 取大。
 *
 * 服务端的行 end 经常比最后一个字早一点点，直接用会让间奏判断提前。
 */
private fun effectiveEndOf(line: LyricLine): Double {
    var end = line.endTime
    for (word in line.words) {
        if (word.endTime > end) end = word.endTime
    }
    return maxOf(end, line.startTime)
}

// ---------------------------------------------------------------------------
// 逐字切分（LyricTokenizer）
// ---------------------------------------------------------------------------

/**
 * 把一行切成可渲染的逐字单元。
 *
 * 服务端的逐字数据不一定可信：
 * - 整句只有一个 word / 一个 word 里塞了好几个字：遮罩会同时扫过整句；
 * - 所有 word 的时间都等于整行时间：整句一起亮。
 * 所以先判断逐字时间「可不可用」，不可用就按字数把整行时长摊给每个字；
 * 可用时补全缺失的 end，再把太粗的 word 细分到「一字 / 一词」。
 */
object LyricTokenizer {

    private data class RawPiece(val text: String, val start: Double, val end: Double)

    private class Piece(
        var text: String,
        var start: Double,
        var end: Double,
        var spaceAfter: Boolean,
    )

    fun tokens(line: LyricLine): List<LyricToken> {
        val raw: List<RawPiece> = if (hasUsableTiming(line.words)) refine(line) else synthesize(line)
        val pieces = ArrayList<Piece>(raw.size)

        for (item in raw) {
            val text = item.text
            val hasLeading = text.firstOrNull()?.isWhitespace() == true
            val hasTrailing = text.lastOrNull()?.isWhitespace() == true
            val trimmed = text.trim()

            if (hasLeading && pieces.isNotEmpty()) {
                pieces[pieces.size - 1].spaceAfter = true
            }
            if (trimmed.isEmpty()) {
                // 纯空白 / 换气：不占单元，只在前一个字后面留个空
                if (pieces.isNotEmpty()) pieces[pieces.size - 1].spaceAfter = true
                continue
            }

            // 标点贴着前一个字：不然换行时会出现一行以「，」开头
            val last = pieces.lastOrNull()
            if (last != null && !hasLeading && !last.spaceAfter && isPunctuationOnly(trimmed)) {
                last.text += trimmed
                last.end = maxOf(last.end, item.end)
                last.spaceAfter = hasTrailing
                continue
            }

            pieces.add(
                Piece(
                    text = trimmed,
                    start = item.start,
                    end = maxOf(item.end, item.start),
                    spaceAfter = hasTrailing,
                ),
            )
        }

        return pieces.mapIndexed { index, piece ->
            val next = pieces.getOrNull(index + 1)
            var canBreak = piece.spaceAfter || next == null
            // 中文每个字之后都可以断行
            if (!canBreak) canBreak = endsWithCjk(piece.text)
            // 下一个单元以中文开头，也可以在它前面断
            if (!canBreak && next != null) canBreak = startsWithCjk(next.text)
            LyricToken(
                text = piece.text,
                start = piece.start,
                end = piece.end,
                spaceAfter = piece.spaceAfter,
                breakAfter = canBreak,
            )
        }
    }

    /**
     * 逐字时间能不能用：至少要有两个不同的开始时间（否则等于没有逐字）。
     * 只有一个 word 时，要求它自己有非零时长。
     */
    private fun hasUsableTiming(words: List<LyricWord>): Boolean {
        if (words.isEmpty()) return false
        if (words.size == 1) return words[0].endMs > words[0].startMs
        return words.map { it.startMs }.toSet().size > 1
    }

    /** 服务端给了可用的逐字数据：补全缺失的结束时间，再把太粗的 word 细分。 */
    private fun refine(line: LyricLine): List<RawPiece> {
        val words = line.words
        val result = ArrayList<RawPiece>(words.size)
        for (index in words.indices) {
            val word = words[index]
            val start = word.startTime
            var end = word.endTime
            if (end <= start) {
                // 只给了开始时间：到下一个字开始为止；最后一个字到整行结束
                end = if (index + 1 < words.size) {
                    words[index + 1].startTime
                } else {
                    maxOf(effectiveEndOf(line), start)
                }
            }
            result.addAll(subdivide(word.text, start, end))
        }
        return result
    }

    /** 一个 word 里如果有多个字 / 多个词，按字数把它的时长摊开；单个字 / 音节原样返回。 */
    private fun subdivide(text: String, start: Double, end: Double): List<RawPiece> {
        val segments = split(text)
        val weights = segmentWeights(segments)
        if (weights.count { it > 0.0 } <= 1) {
            return listOf(RawPiece(text, start, end))
        }
        return spread(segments, weights, start, end)
    }

    /**
     * 没有可用的逐字数据：中文一字一个单元，英文一词一个单元，时长按字数摊。
     *
     * 整句只有标点（「……」「—」）时，没有「字」可摊时间，但这句不能凭空消失，
     * 否则歌词页会多出一个空白行——和 iOS 一样退化成「整句一个单元」。
     */
    private fun synthesize(line: LyricLine): List<RawPiece> {
        val segments = split(line.text)
        val weights = segmentWeights(segments)
        val begin = line.startTime
        val end = maxOf(effectiveEndOf(line), begin + 0.2)
        if (weights.sum() <= 0.0) {
            val text = line.text.trim()
            return if (text.isEmpty()) emptyList() else listOf(RawPiece(text, begin, end))
        }
        return spread(segments, weights, begin, end)
    }

    /**
     * 切成「一个汉字 / 一个英文词（带尾随空白）」。
     *
     * 逐代码点遍历：CJK（含扩展区）每个字独立成段；英文 / 数字 / 空白累积到
     * 下一个空白或 CJK 字为止，这样 "Hello world" -> ["Hello ", "big ", "world"]。
     */
    private fun split(text: String): List<String> {
        val segments = ArrayList<String>()
        val buffer = StringBuilder()

        fun flush() {
            if (buffer.isNotEmpty()) {
                segments.add(buffer.toString())
                buffer.setLength(0)
            }
        }

        fun bufferLastIsWhitespace(): Boolean =
            buffer.isNotEmpty() && buffer.last().isWhitespace()

        fun bufferEndsWithCjk(): Boolean =
            buffer.isNotEmpty() && isCjkCodePoint(Character.codePointBefore(buffer, buffer.length))

        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            val isWhitespace = Character.isWhitespace(codePoint)
            if (!isWhitespace && bufferLastIsWhitespace()) flush()

            if (!isWhitespace && isCjkCodePoint(codePoint)) {
                flush()
                buffer.appendCodePoint(codePoint)
            } else {
                if (bufferEndsWithCjk()) flush()
                buffer.appendCodePoint(codePoint)
            }
            index += Character.charCount(codePoint)
        }
        flush()
        return segments
    }

    /**
     * 每段的「唱的时间权重」：字数。
     *
     * 空白和标点不占唱的时间，否则一句话里每个逗号都会拖慢后面的字。
     */
    private fun segmentWeights(segments: List<String>): DoubleArray =
        DoubleArray(segments.size) { index ->
            val trimmed = segments[index].trim()
            if (trimmed.isEmpty() || isPunctuationOnly(trimmed)) {
                0.0
            } else {
                // 用代码点数而不是 UTF-16 长度，emoji / 扩展汉字不会被算成两个字
                trimmed.codePointCount(0, trimmed.length).toDouble()
            }
        }

    /** 按权重把 [start]..[end] 摊给每一段（保留原始文本，含尾随空白）。 */
    private fun spread(
        segments: List<String>,
        weights: DoubleArray,
        start: Double,
        end: Double,
    ): List<RawPiece> {
        val total = weights.sum()
        if (total <= 0.0) return emptyList()
        var cursor = start
        val result = ArrayList<RawPiece>(segments.size)
        for (index in segments.indices) {
            val span = (end - start) * weights[index] / total
            result.add(RawPiece(segments[index], cursor, cursor + span))
            cursor += span
        }
        return result
    }

    private fun startsWithCjk(text: String): Boolean =
        text.isNotEmpty() && isCjkCodePoint(text.codePointAt(0))

    private fun endsWithCjk(text: String): Boolean =
        text.isNotEmpty() && isCjkCodePoint(Character.codePointBefore(text, text.length))

    /**
     * CJK / 全角字符范围（和 iOS 的 `LyricTokenizer.isCJK` 一致）。
     * 包括部首、假名、汉字、兼容汉字、全角符号、扩展汉字。
     */
    fun isCjkCodePoint(codePoint: Int): Boolean = when (codePoint) {
        in 0x2E80..0x9FFF,
        in 0xF900..0xFAFF,
        in 0xFF00..0xFFEF,
        in 0x20000..0x2FA1F,
        -> true

        else -> false
    }

    /**
     * 是不是「纯标点」（和 Foundation 的 CharacterSet.punctuationCharacters 对齐）。
     * 空白不算标点；调用方传进来的都是 trim 过的文本。
     */
    private fun isPunctuationOnly(text: String): Boolean {
        if (text.isEmpty()) return false
        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            if (!isPunctuation(codePoint)) return false
            index += Character.charCount(codePoint)
        }
        return true
    }

    private fun isPunctuation(codePoint: Int): Boolean =
        when (Character.getType(codePoint).toByte()) {
            Character.CONNECTOR_PUNCTUATION,
            Character.DASH_PUNCTUATION,
            Character.START_PUNCTUATION,
            Character.END_PUNCTUATION,
            Character.INITIAL_QUOTE_PUNCTUATION,
            Character.FINAL_QUOTE_PUNCTUATION,
            Character.OTHER_PUNCTUATION,
            -> true

            else -> false
        }
}
