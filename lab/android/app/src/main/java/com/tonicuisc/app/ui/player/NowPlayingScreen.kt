package com.tonicuisc.app.ui.player

import android.provider.Settings
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PlaylistPlay
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.tonicuisc.app.playback.AudioPlayer
import com.tonicuisc.app.playback.PlaybackState
import com.tonicuisc.app.ui.LocalAppModel
import kotlinx.coroutines.launch
import kotlin.math.max

/**
 * 全屏播放页（对标 iOS `NowPlayingView`）：左控制 / 右歌词，横向翻页。
 */
@Composable
fun NowPlayingScreen(onClose: () -> Unit) {
    val app = LocalAppModel.current
    val state by app.player.state.collectAsState()
    val song = state.current
    if (song == null) {
        Column(
            Modifier.fillMaxSize(),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text("未在播放")
            TextButton(onClick = onClose) { Text("返回") }
        }
        return
    }

    val scope = rememberCoroutineScope()
    val pager = rememberPagerState(pageCount = { 2 })
    val context = LocalContext.current
    val systemReduceMotion = remember(context) {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
    val reduceMotion = systemReduceMotion && !app.preferences.ignoreSystemReduceMotion

    val lyrics = remember { LyricsController(app.api) }
    LaunchedEffect(song.id) { lyrics.load(song.id) }
    val position = rememberPlaybackSeconds(app.player)

    var showQueue by remember { mutableStateOf(false) }

    Column(
        Modifier
            .fillMaxSize()
            .background(
                Brush.verticalGradient(
                    listOf(Color(0xFF23232E), MaterialTheme.colorScheme.background),
                )
            ),
    ) {
        Row(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onClose) {
                Icon(Icons.Filled.KeyboardArrowDown, contentDescription = "收起")
            }
            Text(
                "正在播放",
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.weight(1f),
                textAlign = TextAlign.Center,
            )
            IconButton(onClick = { showQueue = true }) {
                Icon(Icons.Filled.PlaylistPlay, contentDescription = "播放列表")
            }
        }

        HorizontalPager(state = pager, modifier = Modifier.weight(1f)) { page ->
            if (page == 0) {
                ControlsPage(
                    state = state,
                    onSeek = { app.player.seekTo(it) },
                    onToggle = { app.player.toggle() },
                    onNext = { app.player.next() },
                    onPrevious = { app.player.previous() },
                )
            } else {
                LyricsPage(
                    state = lyrics.state,
                    timeline = lyrics.timeline,
                    positionSeconds = position,
                    isPlaying = state.isPlaying,
                    reduceMotion = reduceMotion,
                    onSeekTo = { seconds -> app.player.seekTo((seconds * 1000).toLong()) },
                )
            }
        }

        Row(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(onClick = { app.player.cycleMode() }) {
                Text(state.mode.title, style = MaterialTheme.typography.bodySmall)
            }
            Text(
                if (pager.currentPage == 0) "封面" else "歌词",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.weight(1f),
                textAlign = TextAlign.Center,
            )
            TextButton(
                onClick = {
                    scope.launch { pager.animateScrollToPage(1 - pager.currentPage) }
                },
            ) {
                Text(if (pager.currentPage == 0) "歌词" else "封面", style = MaterialTheme.typography.bodySmall)
            }
        }
    }

    if (showQueue) {
        QueueDialog(
            state = state,
            onDismiss = { showQueue = false },
            onPick = {
                app.player.playSong(it)
                showQueue = false
            },
        )
    }
}

@Composable
private fun ControlsPage(
    state: PlaybackState,
    onSeek: (Long) -> Unit,
    onToggle: () -> Unit,
    onNext: () -> Unit,
    onPrevious: () -> Unit,
) {
    val song = state.current ?: return
    var dragValue by remember { mutableStateOf<Float?>(null) }

    Column(
        Modifier
            .fillMaxSize()
            .padding(horizontal = 28.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        AsyncImage(
            model = song.coverUrl,
            contentDescription = null,
            modifier = Modifier
                .fillMaxWidth(0.82f)
                .aspectRatio(1f)
                .clip(RoundedCornerShape(18.dp)),
        )

        Column(Modifier.fillMaxWidth().padding(top = 24.dp)) {
            Text(song.name, style = MaterialTheme.typography.headlineSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(
                song.artistLine,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }

        Slider(
            value = dragValue ?: state.progress,
            onValueChange = { dragValue = it },
            onValueChangeFinished = {
                val value = dragValue
                if (value != null && state.durationMs > 0) onSeek((value * state.durationMs).toLong())
                dragValue = null
            },
            modifier = Modifier.fillMaxWidth().padding(top = 12.dp),
        )
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(formatMs(((dragValue ?: state.progress) * state.durationMs).toLong()), style = MaterialTheme.typography.bodySmall)
            Text(formatMs(state.durationMs), style = MaterialTheme.typography.bodySmall)
        }

        Row(
            Modifier.fillMaxWidth().padding(top = 8.dp),
            horizontalArrangement = Arrangement.SpaceEvenly,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onPrevious) {
                Icon(Icons.Filled.SkipPrevious, contentDescription = "上一首", modifier = Modifier.padding(8.dp))
            }
            IconButton(onClick = onToggle) {
                if (state.isPreparing) {
                    CircularProgressIndicator(Modifier.padding(8.dp))
                } else {
                    Icon(
                        if (state.isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                        contentDescription = if (state.isPlaying) "暂停" else "播放",
                        modifier = Modifier.padding(8.dp),
                    )
                }
            }
            IconButton(onClick = onNext) {
                Icon(Icons.Filled.SkipNext, contentDescription = "下一首", modifier = Modifier.padding(8.dp))
            }
        }
    }
}

@Composable
private fun LyricsPage(
    state: LyricsState,
    timeline: com.tonicuisc.app.data.lyrics.LyricsTimeline,
    positionSeconds: Double,
    isPlaying: Boolean,
    reduceMotion: Boolean,
    onSeekTo: (Double) -> Unit,
) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        when (state) {
            LyricsState.IDLE, LyricsState.LOADING -> CircularProgressIndicator()
            LyricsState.UNAVAILABLE -> Text(
                "暂无歌词",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            LyricsState.READY -> LyricsPanel(
                timeline = timeline,
                positionSeconds = positionSeconds,
                isPlaying = isPlaying,
                reduceMotion = reduceMotion,
                onSeekTo = onSeekTo,
                modifier = Modifier.fillMaxSize().padding(horizontal = 8.dp),
            )
        }
    }
}

@Composable
private fun QueueDialog(state: PlaybackState, onDismiss: () -> Unit, onPick: (com.tonicuisc.app.data.model.Song) -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("播放列表（${state.queue.size}）") },
        text = {
            LazyColumn(Modifier.heightIn(max = 420.dp)) {
                items(state.queue, key = { it.id }) { song ->
                    val current = song.id == state.current?.id
                    Text(
                        text = "${song.name} · ${song.singers}",
                        color = if (current) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onPick(song) }
                            .padding(vertical = 8.dp),
                    )
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
    )
}

/** 逐帧读播放器真实位置：逐字扫光 / 歌词滚动需要连续时间（每秒 4 次的状态更新太跳）。 */
@Composable
private fun rememberPlaybackSeconds(player: AudioPlayer): Double {
    var seconds by remember { mutableDoubleStateOf(0.0) }
    LaunchedEffect(player) {
        while (true) {
            withFrameNanos { seconds = max(0L, player.exoPlayer.currentPosition) / 1000.0 }
        }
    }
    return seconds
}

private fun formatMs(milliseconds: Long): String {
    val total = (milliseconds / 1000).coerceAtLeast(0)
    val minutes = total / 60
    val seconds = total % 60
    return "%d:%02d".format(minutes, seconds)
}
