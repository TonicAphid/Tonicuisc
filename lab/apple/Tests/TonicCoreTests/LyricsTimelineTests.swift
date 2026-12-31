import Foundation
import Testing

@testable import TonicCore

@Suite("歌词时间轴")
struct LyricsTimelineTests {
    private func lyrics(offsetMS: Int = 0, _ lines: [LyricLine]) -> EnhancedLyrics {
        EnhancedLyrics(ready: true, offsetMS: offsetMS, lines: lines)
    }

    private func word(_ text: String, _ start: Int, _ end: Int) -> LyricWord {
        LyricWord(start: start, end: end, text: text)
    }

    @Test("offset 会加到播放时间上再找行")
    func offsetIsApplied() {
        let timeline = LyricsTimeline(lyrics: lyrics(offsetMS: 500, [
            LyricLine(start: 1000, end: 3000, text: "A"),
            LyricLine(start: 4000, end: 6000, text: "B")
        ]))
        #expect(timeline.index(at: 0.4) == nil, "0.4 + 0.5 = 0.9，还没到第一行")
        #expect(timeline.index(at: 0.5) == 0, "0.5 + 0.5 = 1.0，正好第一行")
        #expect(timeline.index(at: 3.5) == 1, "3.5 + 0.5 = 4.0，第二行")
        #expect(timeline.playbackTime(forLyricTime: 4.0) == 3.5, "点歌词跳转要把 offset 减回去")
    }

    @Test("前奏和长间奏变成一行，短间隙不插")
    func interludes() {
        let timeline = LyricsTimeline(lyrics: lyrics([
            LyricLine(start: 5000, end: 7000, text: "A"),
            LyricLine(start: 20000, end: 22000, text: "B"),
            LyricLine(start: 23000, end: 25000, text: "C")
        ]))
        #expect(timeline.rows.map { $0.isInterlude } == [true, false, true, false, false])
        #expect(timeline.rows[0].start == 0)
        #expect(timeline.rows[0].end == 5)
        #expect(timeline.rows[2].start == 7)
        #expect(timeline.rows[2].end == 20)
        #expect(timeline.index(at: 6) == 1)
        #expect(timeline.index(at: 8) == 2, "A 唱完到 B 之前是间奏")
        #expect(timeline.index(at: 20) == 3)
        #expect(timeline.hasLines)
    }

    @Test("同一个 start 的两行保持服务端顺序，不会被排乱")
    func duplicateStartsKeepOrder() {
        let timeline = LyricsTimeline(lyrics: lyrics([
            LyricLine(start: 1000, end: 2000, text: "a"),
            LyricLine(start: 1000, end: 2000, text: "b"),
            LyricLine(start: 500, end: 900, text: "c")
        ]))
        #expect(timeline.rows.compactMap { $0.tokens.first?.text } == ["c", "a", "b"])
        #expect(timeline.rows.map { $0.id } == [0, 1, 2])
    }

    @Test("逐字：空白折进 spaceAfter，音节不会被从中间换行")
    func wordTokens() {
        let line = LyricLine(start: 1000, end: 3000, text: "Hello world", words: [
            word("Hel", 1000, 1500),
            word("lo ", 1500, 2000),
            word("world", 2000, 3000)
        ])
        let tokens = line.tokens()
        #expect(tokens.map { $0.text } == ["Hel", "lo", "world"])
        #expect(tokens.map { $0.spaceAfter } == [false, true, false])
        #expect(tokens.map { $0.breakAfter } == [false, true, true], "Hel 和 lo 是同一个单词")
        #expect(tokens[0].progress(at: 1.25) == 0.5, "每个字用自己的时长")
        #expect(tokens[0].progress(at: 0.5) == 0)
        #expect(tokens[0].progress(at: 9) == 1)
    }

    @Test("逐字：标点并进前一个字，不单独占一个单元")
    func punctuationGlues() {
        let line = LyricLine(start: 0, end: 2000, text: "好，吧", words: [
            word("好", 0, 800),
            word("，", 800, 1000),
            word("吧", 1000, 2000)
        ])
        #expect(line.tokens().map { $0.text } == ["好，", "吧"])
    }

    @Test("没有逐字数据：中文一字一个单元，标点不占时长")
    func synthesizedChinese() {
        let line = LyricLine(start: 1000, end: 4000, text: "晴天，好")
        let tokens = line.tokens()
        #expect(tokens.map { $0.text } == ["晴", "天，", "好"])
        #expect(tokens.allSatisfy { $0.breakAfter }, "中文每个字后面都能换行")
        #expect(abs(tokens[0].start - 1.0) < 0.001)
        #expect(abs(tokens[0].end - 2.0) < 0.001)
        #expect(abs(tokens[2].end - 4.0) < 0.001)
    }

    @Test("没有逐字数据：英文按词摊时长")
    func synthesizedEnglish() {
        let line = LyricLine(start: 0, end: 3000, text: "Hello big world")
        let tokens = line.tokens()
        #expect(tokens.map { $0.text } == ["Hello", "big", "world"])
        #expect(tokens.map { $0.spaceAfter } == [true, true, false])
        #expect(abs((tokens.last?.end ?? 0) - 3.0) < 0.001)
        // 字多的词分到的时间更长
        #expect(tokens[0].end - tokens[0].start > tokens[1].end - tokens[1].start)
    }

    @Test("没有任何有效行：不算有歌词")
    func emptyLyrics() {
        let timeline = LyricsTimeline(lyrics: lyrics([LyricLine(start: 0, end: 1000, text: "  ")]))
        #expect(!timeline.hasLines)
        #expect(timeline.rows.isEmpty)
        #expect(timeline.index(at: 5) == nil)
    }

    @Test("服务端整句只给了一个 word：细分成逐字，不能整句一起扫")
    func coarseWordIsSubdivided() {
        let line = LyricLine(start: 1000, end: 4000, text: "晴天好", words: [word("晴天好", 1000, 4000)])
        let tokens = line.tokens()
        #expect(tokens.map { $0.text } == ["晴", "天", "好"])
        #expect(abs(tokens[1].start - 2.0) < 0.001)
        #expect(abs(tokens[2].end - 4.0) < 0.001)
    }

    @Test("所有 word 的时间都等于整行时间：当成没有逐字数据，整行重新摊")
    func degenerateWordTimingFallsBack() {
        let line = LyricLine(start: 0, end: 3000, text: "Hello big world", words: [
            word("Hello ", 0, 3000),
            word("big ", 0, 3000),
            word("world", 0, 3000)
        ])
        let tokens = line.tokens()
        #expect(tokens.map { $0.text } == ["Hello", "big", "world"])
        #expect(tokens[1].start > tokens[0].start, "不能再同时开始")
        #expect(tokens[2].start >= tokens[1].end - 0.001)
    }

    @Test("只给了开始时间：每个字持续到下一个字开始")
    func missingEndUsesNextStart() {
        let line = LyricLine(start: 0, end: 3000, text: "ab", words: [
            LyricWord(start: 0, end: 0, text: "a"),
            LyricWord(start: 1500, end: 0, text: "b")
        ])
        let tokens = line.tokens()
        #expect(abs(tokens[0].end - 1.5) < 0.001)
        #expect(abs(tokens[1].end - 3.0) < 0.001)
    }

    @Test("plainText：英文逐词歌词按 spaceAfter 补空格")
    func plainTextJoinsTokens() {
        let timeline = LyricsTimeline(lyrics: lyrics([
            LyricLine(start: 0, end: 3000, text: "Hello world", words: [
                word("Hel", 0, 500),
                word("lo ", 500, 1000),
                word("world", 1000, 3000)
            ]),
            LyricLine(start: 4000, end: 6000, text: "晴天好")
        ]))
        #expect(timeline.rows.map { $0.plainText } == ["Hello world", "晴天好"])
    }

    @Test("真实逐字与普通 LRC 区分：普通 LRC 与退化单 word 标为 false")
    func realWordTimingDetection() {
        let timeline = LyricsTimeline(lyrics: lyrics([
            LyricLine(start: 0, end: 3000, text: "晴天好"),
            LyricLine(start: 4000, end: 7000, text: "晴天好", words: [word("晴天好", 4000, 7000)]),
            LyricLine(start: 8000, end: 11000, text: "晴天", words: [
                word("晴", 8000, 9500),
                word("天", 9500, 11000)
            ])
        ]))
        #expect(timeline.rows.map { $0.hasWordTiming } == [false, false, true])
    }

    @Test("同时间戳对唱行：同时返回多个活跃下标并标记副声部")
    func simultaneousDuetActiveIndices() {
        let timeline = LyricsTimeline(lyrics: lyrics([
            LyricLine(start: 1000, end: 4000, text: "主唱"),
            LyricLine(start: 1000, end: 4000, text: "和声"),
            LyricLine(start: 5000, end: 7000, text: "下一句")
        ]))
        #expect(timeline.rows.map { $0.isSecondaryVoice } == [false, true, false])
        #expect(timeline.activeIndices(at: 2.0) == Set([0, 1]))
        #expect(timeline.activeIndices(at: 5.5) == Set([2]))
    }

    @Test("副歌识别：从重复段落定位首次副歌起始时间并扣除 offset")
    func detectsChorusFromRepeatedBlock() {
        let timeline = LyricsTimeline(lyrics: lyrics(offsetMS: 500, [
            LyricLine(start: 5_000, end: 12_000, text: "故事的小黄花"),
            LyricLine(start: 15_000, end: 25_000, text: "从出生那年就飘着"),
            LyricLine(start: 30_000, end: 40_000, text: "童年的荡秋千"),
            // 副歌第一次出现（52s）
            LyricLine(start: 52_000, end: 60_000, text: "刮风这天我试过握着你手"),
            LyricLine(start: 60_000, end: 68_000, text: "但偏偏雨渐渐大到我看你不见"),
            LyricLine(start: 80_000, end: 90_000, text: "第二段主歌"),
            // 副歌第二次出现（115s）
            LyricLine(start: 115_000, end: 123_000, text: "刮风这天我试过握着你手"),
            LyricLine(start: 123_000, end: 131_000, text: "但偏偏雨渐渐大到我看你不见"),
            LyricLine(start: 145_000, end: 160_000, text: "尾声")
        ]))
        #expect(timeline.chorusTime == 51.5)
    }

    @Test("副歌识别：无重复段落的歌不强行标点")
    func noChorusWhenNoRepeats() {
        let timeline = LyricsTimeline(lyrics: lyrics([
            LyricLine(start: 5_000, end: 15_000, text: "第一句不同的词"),
            LyricLine(start: 20_000, end: 30_000, text: "第二句不同的词"),
            LyricLine(start: 35_000, end: 45_000, text: "第三句不同的词"),
            LyricLine(start: 50_000, end: 60_000, text: "第四句不同的词"),
            LyricLine(start: 65_000, end: 75_000, text: "第五句不同的词"),
            LyricLine(start: 80_000, end: 95_000, text: "第六句不同的词")
        ]))
        #expect(timeline.chorusTime == nil)
    }
}
