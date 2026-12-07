package com.tonicuisc.app.ui.components

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.tonicuisc.app.data.model.Song

/** 封面：圆角小图，加载失败时显示一个占位色块（对标 iOS `AsyncCover`）。 */
@Composable
fun CoverImage(url: String?, size: Int = 48, corner: Int = 8, modifier: Modifier = Modifier) {
    Box(
        modifier = modifier
            .size(size.dp)
            .clip(RoundedCornerShape(corner.dp)),
    ) {
        if (!url.isNullOrBlank()) {
            AsyncImage(
                model = url,
                contentDescription = null,
                modifier = Modifier.matchParentSize(),
            )
        } else {
            Box(Modifier.matchParentSize(), contentAlignment = Alignment.Center) {
                Text("♪", style = MaterialTheme.typography.titleLarge)
            }
        }
    }
}

/**
 * 列表里的一首歌：封面 + 歌名/副标题 + 当前播放指示/时长 + 红心 + 右侧更多。
 * 点击行 = 播放，红心是收藏。
 */
@Composable
fun SongRow(
    song: Song,
    liked: Boolean,
    playing: Boolean = false,
    onPlay: () -> Unit,
    onToggleLike: () -> Unit,
    modifier: Modifier = Modifier,
    /** 是否是当前正在播放（或已选中）的那一首：标题变色 + 播完/暂停时显示喇叭。 */
    isCurrent: Boolean = false,
    /** 当前是否真的在出声；配合 [isCurrent] 决定显示喇叭还是时长。 */
    isPlaying: Boolean = playing,
    /** 行尾额外的操作（例如歌单详情里的「移除」）。 */
    trailing: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clickable(onClick = onPlay)
            .padding(horizontal = 16.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        CoverImage(song.coverUrl, size = 48)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = song.name,
                style = MaterialTheme.typography.bodyLarge,
                color = if (isCurrent) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onBackground,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = song.subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (isCurrent) {
            Icon(
                Icons.Filled.VolumeUp,
                contentDescription = if (isPlaying) "正在播放" else "已暂停",
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.padding(end = 4.dp).size(18.dp),
            )
        } else if (song.duration.isNotEmpty()) {
            Text(
                song.duration,
                style = MaterialTheme.typography.labelSmall,
                fontFamily = FontFamily.Monospace,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(end = 4.dp),
            )
        }
        IconButton(onClick = onToggleLike) {
            Icon(
                imageVector = if (liked) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder,
                contentDescription = if (liked) "取消喜欢" else "喜欢",
                tint = if (liked) Color(0xFFFF5C7A) else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        trailing?.invoke()
    }
}
