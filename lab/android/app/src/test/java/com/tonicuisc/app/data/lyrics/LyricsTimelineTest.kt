package com.tonicuisc.app.data.lyrics

import com.tonicuisc.app.data.model.EnhancedLyrics
import com.tonicuisc.app.data.model.LyricLine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 歌词时间轴的纯逻辑单测（不依赖 Android）。
 *
 * 用例对着 iOS `LyricsTimelineTests` 写：排序、空行、间奏插入、offset 换算、逐字切分。
 */
class LyricsTimelineTest {

    private fun lyrics(vararg lines: LyricLine, offsetMs: Int = 0) =
        EnhancedLyrics(ready = true, offsetMs = offsetMs, lines = lines.toList())

    @Test
    fun `前奏和长间隔都插间奏`() {
        val timeline = LyricsTimeline(
            lyrics(
                LyricLine(start = 4_000, end = 6_000, text = "第一句"),
                LyricLine(start = 12_000, end = 14_000, text = "第二句"),
            ),
        )
        // 前奏 4s ≥ 3s → 一行间奏；两句之间 6s ≥ 5s → 再一行
        assertEquals(4, timeline.rows.size)
        assertTrue(timeline.rows[0].isInterlude)
        assertEquals(0.0, timeline.rows[0].start, 0.001)
        assertEquals(4.0, timeline.rows[0].end, 0.001)
        assertFalse(timeline.rows[1].isInterlude)
        assertTrue(timeline.rows[2].isInterlude)
        assertEquals(6.0, timeline.rows[2].start, 0.001)
        assertEquals(12.0, timeline.rows[2].end, 0.001)
        assertFalse(timeline.rows[3].isInterlude)
    }

    @Test
    fun `短间隔不插间奏且空行被丢弃`() {
        val timeline = LyricsTimeline(
            lyrics(
                LyricLine(start = 0, end = 2_000, text = "甲"),
                LyricLine(start = 2_500, end = 4_000, text = "   "),
                LyricLine(start = 4_500, end = 6_000, text = "乙"),
            ),
        )
        assertEquals(2, timeline.rows.size)
        assertEquals("甲", timeline.rows[0].plainText)
        assertEquals("乙", timeline.rows[1].plainText)
    }

    @Test
    fun `当前行按歌词时间（含 offset）二分查找`() {
        val timeline = LyricsTimeline(
            lyrics(
                LyricLine(start = 1_000, end = 3_000, text = "甲"),
                LyricLine(start = 3_000, end = 5_000, text = "乙"),
                offsetMs = 500,
            ),
        )
        assertNull(timeline.indexAt(0.4))
        assertEquals(0, timeline.indexAt(0.5))
        assertEquals(0, timeline.indexAt(2.4))
        assertEquals(1, timeline.indexAt(2.5))
    }

    @Test
    fun `中文没有逐字时间时按字切分`() {
        val line = LyricLine(start = 0, end = 4_000, text = "你好世界")
        val tokens = LyricsTimeline(lyrics(line)).rows.first().tokens
        assertEquals(listOf("你", "好", "世", "界"), tokens.map { it.text })
        assertEquals(4.0, tokens.last().end, 0.01)
        assertTrue(tokens.all { it.breakAfter })
    }

    @Test
    fun `英文没有逐字时间时按词切分并保留空格`() {
        val line = LyricLine(start = 0, end = 4_000, text = "hello world")
        val tokens = LyricsTimeline(lyrics(line)).rows.first().tokens
        assertEquals(listOf("hello", "world"), tokens.map { it.text })
        assertTrue(tokens[0].spaceAfter)
        assertFalse(tokens[1].spaceAfter)
    }

    @Test
    fun `逐字时间可用时优先使用`() {
        val line = LyricLine(
            start = 0,
            end = 2_000,
            text = "你好",
            words = listOf(
                com.tonicuisc.app.data.model.LyricWord(startMs = 0, endMs = 800, text = "你"),
                com.tonicuisc.app.data.model.LyricWord(startMs = 1_000, endMs = 1_800, text = "好"),
            ),
        )
        val tokens = LyricsTimeline(lyrics(line)).rows.first().tokens
        assertEquals(2, tokens.size)
        assertEquals(0.0, tokens[0].start, 0.001)
        assertEquals(0.8, tokens[0].end, 0.001)
        assertEquals(1.0, tokens[1].start, 0.001)
    }

    @Test
    fun `只有标点的句子不会消失`() {
        val line = LyricLine(start = 0, end = 1_000, text = "……")
        val timeline = LyricsTimeline(lyrics(line))
        assertTrue(timeline.hasLines)
        assertEquals(1, timeline.rows.size)
        assertEquals("……", timeline.rows[0].plainText)
    }

    @Test
    fun `空歌词没有真正的行`() {
        assertFalse(LyricsTimeline(EnhancedLyrics()).hasLines)
        assertTrue(LyricsTimeline.empty.rows.isEmpty())
    }
}
