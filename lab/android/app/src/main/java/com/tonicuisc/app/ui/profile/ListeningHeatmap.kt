package com.tonicuisc.app.ui.profile

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import com.tonicuisc.app.data.model.ListenHeatmap
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit

/** 服务端返回的日期 key 是 `yyyyMMdd`（无分隔符），这里统一格式化，避免跨时区/格式错位。 */
private val HEATMAP_DATE_FORMAT: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyyMMdd")

/**
 * 听歌热力图（对标 iOS `ListeningHeatmapView`）：GitHub 贡献图那种「每天一格」。
 *
 * 数据来自 `/api/stats/heatmap`：`items[i].date` 是 `yyyyMMdd`，`seconds` 是当天累计听歌秒数。
 * 格子的深浅按峰值分 5 档；星期一行在上、依次往下排，横向按周滚动。
 */
@Composable
fun ListeningHeatmapView(heatmap: ListenHeatmap, modifier: Modifier = Modifier) {
    val byDate = remember(heatmap) { heatmap.items.associate { it.date to it.seconds } }
    val today = remember { LocalDate.now() }
    val days = heatmap.days.coerceAtLeast(1)
    val first = today.minusDays((days - 1).toLong())
    val peak = heatmap.peakSeconds.coerceAtLeast(1)

    // 从第一天的周一算起，才能把「周」对齐（否则左侧会缺格）
    val gridStart = first.minusDays((first.dayOfWeek.value - 1).toLong())
    val weekCount = (ChronoUnit.DAYS.between(gridStart, today).toInt() / 7 + 1)
    val weeks = remember(gridStart, weekCount) {
        List(weekCount) { weekIndex -> gridStart.plusWeeks(weekIndex.toLong()) }
    }

    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Metric("总时长", formatDuration(heatmap.totalSeconds))
            Metric("打卡", "${heatmap.streakDays} 天")
            Metric("峰值", formatDuration(heatmap.peakSeconds))
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            weeks.forEach { weekStart ->
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    for (offset in 0..6) {
                        val date = weekStart.plusDays(offset.toLong())
                        val seconds = when {
                            date.isAfter(today) -> -1
                            date.isBefore(first) -> -1
                            else -> byDate[HEATMAP_DATE_FORMAT.format(date)] ?: 0
                        }
                        HeatCell(seconds = seconds, peak = peak)
                    }
                }
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                "浅",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            listOf(0, 1, 2, 3, 4).forEach { level ->
                Box(
                    Modifier
                        .size(10.dp)
                        .clip(RoundedCornerShape(2.dp))
                        .background(levelColor(level, peak)),
                )
            }
            Text(
                "深",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun Metric(title: String, value: String) {
    Column {
        Text(
            title,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(value, style = MaterialTheme.typography.titleSmall)
    }
}

@Composable
private fun HeatCell(seconds: Int, peak: Int) {
    val color = when {
        seconds < 0 -> Color.Transparent
        seconds == 0 -> MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.35f)
        else -> levelColor(levelFor(seconds, peak), peak)
    }
    Box(
        Modifier
            .size(10.dp)
            .clip(RoundedCornerShape(2.dp))
            .background(color),
    )
}

private fun levelFor(seconds: Int, peak: Int): Int {
    if (seconds <= 0) return 0
    val ratio = seconds.toFloat() / peak.toFloat()
    return when {
        ratio <= 0.15f -> 1
        ratio <= 0.4f -> 2
        ratio <= 0.7f -> 3
        else -> 4
    }
}

private fun levelColor(level: Int, peak: Int): Color {
    // 峰值只用来分档，这里颜色用品牌蓝的不同透明度；0 档给一个几乎看不见的底色
    val base = Color(0xFF5B8CFF)
    return when (level) {
        1 -> base.copy(alpha = 0.22f)
        2 -> base.copy(alpha = 0.40f)
        3 -> base.copy(alpha = 0.65f)
        4 -> base.copy(alpha = 0.95f)
        else -> base.copy(alpha = 0.0f)
    }
}

private fun formatDuration(seconds: Int): String {
    if (seconds <= 0) return "0 分钟"
    val hours = seconds / 3600
    val minutes = (seconds % 3600) / 60
    return when {
        hours > 0 -> "$hours 小时 $minutes 分"
        else -> "$minutes 分钟"
    }
}
