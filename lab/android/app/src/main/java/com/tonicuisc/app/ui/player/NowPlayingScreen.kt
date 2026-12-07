package com.tonicuisc.app.ui.player

import android.provider.Settings
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PlaylistPlay
import androidx.compose.material.icons.filled.Repeat
import androidx.compose.material.icons.filled.RepeatOne
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import com.tonicuisc.app.data.model.Song
import com.tonicuisc.app.playback.AudioPlayer
import com.tonicuisc.app.playback.PlaybackMode
import com.tonicuisc.app.playback.PlaybackState
import com.tonicuisc.app.ui.LocalAppModel
import com.tonicuisc.app.ui.components.CoverImage
import kotlin.math.max

/**
 * 全屏播放页（对标 iOS `NowPlayingView`）：左控制 / 右歌词，横向翻页。
 *
 * 背景跟着封面走：封面放大 + 模糊 + 压暗，换歌时整片颜色渐变。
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

    Box(Modifier.fillMaxSize()) {
        ArtworkBackdrop(song.coverUrl)

        Column(Modifier.fillMaxSize()) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .statusBarsPadding()
                    .padding(horizontal = 12.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(onClick = onClose) {
                    Icon(Icons.Filled.KeyboardArrowDown, contentDescription = "收起")
                }
                Spacer(Modifier.weight(1f))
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
                        song = song,
                        state = lyrics.state,
                        timeline = lyrics.timeline,
                        positionSeconds = position,
                        isPlaying = state.isPlaying,
                        isPreparing = state.isPreparing,
                        reduceMotion = reduceMotion,
                        onToggle = { app.player.toggle() },
                        onSeekTo = { seconds -> app.player.seekTo((seconds * 1000).toLong()) },
                    )
                }
            }

            Column(Modifier.fillMaxWidth().navigationBarsPadding()) {
                HorizontalDivider(
                    modifier = Modifier.padding(horizontal = 30.dp),
                    thickness = 0.5.dp,
                    color = Color.White.copy(alpha = 0.18f),
                )
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 30.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    TextButton(
                        onClick = { app.player.cycleMode() },
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(
                            modeIcon(state.mode),
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(14.dp),
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(
                            state.mode.title,
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    TextButton(
                        onClick = { showQueue = true },
                        modifier = Modifier.weight(1f),
                    ) {
                        Icon(
                            Icons.Filled.PlaylistPlay,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.size(16.dp),
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(
                            "播放列表",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    }

    if (showQueue) {
        QueueSheet(
            state = state,
            onDismiss = { showQueue = false },
            onPick = {
                app.player.playSong(it)
                showQueue = false
            },
        )
    }
}

private fun modeIcon(mode: PlaybackMode): ImageVector = when (mode) {
    PlaybackMode.SEQUENTIAL -> Icons.AutoMirrored.Filled.ArrowForward
    PlaybackMode.REPEAT_ALL -> Icons.Filled.Repeat
    PlaybackMode.REPEAT_ONE -> Icons.Filled.RepeatOne
    PlaybackMode.SHUFFLE -> Icons.Filled.Shuffle
}

/** 播放页背景：封面放大、模糊、压暗，保证上面的白字始终看得清。 */
@Composable
private fun ArtworkBackdrop(url: String?) {
    Box(Modifier.fillMaxSize()) {
        if (!url.isNullOrBlank()) {
            AsyncImage(
                model = url,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier
                    .fillMaxSize()
                    .scale(1.35f)
                    .alpha(0.85f)
                    .blur(60.dp),
            )
        } else {
            Box(Modifier.fillMaxSize().background(Color(0xFF23232E)))
        }
        Box(
            Modifier
                .fillMaxSize()
                .background(
                    Brush.verticalGradient(
                        listOf(Color.Black.copy(alpha = 0.28f), Color.Black.copy(alpha = 0.58f)),
                    ),
                ),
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

    // 「准备中」也算在播：切歌时封面不要先缩一下再弹回来
    val isActive = state.isPlaying || state.isPreparing
    val coverScale by animateFloatAsState(
        targetValue = if (isActive) 1f else 0.86f,
        animationSpec = spring(dampingRatio = 0.72f),
        label = "coverScale",
    )

    Column(
        Modifier
            .fillMaxSize()
            .padding(horizontal = 30.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        AsyncImage(
            model = song.coverUrl,
            contentDescription = null,
            contentScale = ContentScale.Crop,
            modifier = Modifier
                .fillMaxWidth(0.82f)
                .aspectRatio(1f)
                .scale(coverScale)
                .clip(RoundedCornerShape(18.dp)),
        )

        Column(
            Modifier.fillMaxWidth().padding(top = 24.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                song.name,
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold,
                lineHeight = 27.sp,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                song.artistLine,
                fontSize = 19.sp,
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
    song: Song,
    state: LyricsState,
    timeline: com.tonicuisc.app.data.lyrics.LyricsTimeline,
    positionSeconds: Double,
    isPlaying: Boolean,
    isPreparing: Boolean,
    reduceMotion: Boolean,
    onToggle: () -> Unit,
    onSeekTo: (Double) -> Unit,
) {
    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize()) {
            // 小封面 + 歌名 / 歌手，左对齐（对标 iOS 歌词页头部）
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CoverImage(song.coverUrl, size = 48, corner = 8)
                Column(
                    Modifier
                        .weight(1f)
                        .padding(start = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        song.name,
                        style = MaterialTheme.typography.titleSmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        song.singers,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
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

        // 歌词页右下的悬浮播放 / 暂停按钮
        Box(
            Modifier
                .align(Alignment.BottomEnd)
                .padding(end = 22.dp, bottom = 18.dp)
                .size(48.dp)
                .clip(CircleShape)
                .background(Color.Black.copy(alpha = 0.35f))
                .clickable(onClick = onToggle),
            contentAlignment = Alignment.Center,
        ) {
            if (isPreparing) {
                CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp, color = Color.White)
            } else {
                Icon(
                    if (isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                    contentDescription = if (isPlaying) "暂停" else "播放",
                    tint = Color.White,
                    modifier = Modifier.size(26.dp),
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun QueueSheet(
    state: PlaybackState,
    onDismiss: () -> Unit,
    onPick: (Song) -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheetState) {
        Text(
            "播放列表（${state.queue.size}）",
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.padding(horizontal = 20.dp, vertical = 4.dp),
        )
        LazyColumn(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 480.dp)
                .padding(bottom = 12.dp),
        ) {
            items(state.queue, key = { it.id }) { song ->
                val current = song.id == state.current?.id
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clickable { onPick(song) }
                        .padding(horizontal = 20.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CoverImage(song.coverUrl, size = 40, corner = 6)
                    Column(
                        Modifier
                            .weight(1f)
                            .padding(horizontal = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        Text(
                            song.name,
                            style = MaterialTheme.typography.bodyMedium,
                            color = if (current) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            song.singers,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (current) {
                        Icon(
                            Icons.Filled.VolumeUp,
                            contentDescription = if (state.isPlaying) "正在播放" else "已暂停",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            }
        }
    }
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
