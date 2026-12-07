package com.tonicuisc.app.ui.library

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.PlaylistPlay
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.tonicuisc.app.data.model.LibraryKind
import com.tonicuisc.app.data.model.Playlist
import com.tonicuisc.app.data.model.Song
import com.tonicuisc.app.ui.LocalAppModel
import com.tonicuisc.app.ui.components.SongRow
import kotlinx.coroutines.launch

/**
 * 资料库（对标 iOS `LibraryView` + `PlaylistDetailView`）：
 * 喜欢 / 收藏 / 最近 三个列表 + 我创建的歌单；点歌单进入详情。
 */
@Composable
fun LibraryScreen(onPlay: (Song, List<Song>) -> Unit) {
    val app = LocalAppModel.current
    var selectedPlaylist by remember { mutableStateOf<Playlist?>(null) }

    val playlist = selectedPlaylist
    if (playlist != null) {
        PlaylistDetailScreen(
            playlistId = playlist.id,
            fallbackName = playlist.name,
            onBack = { selectedPlaylist = null },
            onPlay = onPlay,
        )
        return
    }

    val scope = rememberCoroutineScope()
    val kinds = listOf(LibraryKind.LIKE, LibraryKind.FAVORITE, LibraryKind.HISTORY)
    var tab by remember { mutableIntStateOf(0) }
    val kind = kinds[tab]

    var items by remember { mutableStateOf<List<Song>>(emptyList()) }
    var playlists by remember { mutableStateOf<List<Playlist>>(emptyList()) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(kind, app.isAuthenticated) {
        if (!app.isAuthenticated) {
            items = emptyList()
            return@LaunchedEffect
        }
        loading = true
        error = null
        runCatching { app.api.libraryItems(kind) }
            .onSuccess { items = it.items }
            .onFailure { error = it.message }
        loading = false
    }

    LaunchedEffect(app.isAuthenticated) {
        playlists = if (app.isAuthenticated) {
            runCatching { app.api.myPlaylists() }.getOrDefault(emptyList())
        } else {
            emptyList()
        }
    }

    Column(Modifier.fillMaxSize()) {
        Text(
            "资料库",
            style = MaterialTheme.typography.headlineMedium,
            modifier = Modifier.padding(start = 16.dp, top = 8.dp, end = 16.dp),
        )

        if (!app.isAuthenticated) {
            Column(
                Modifier.fillMaxSize(),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text("登录后同步喜欢 / 收藏 / 播放历史")
                Text(
                    "去「我的」里用设备码登录",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            return
        }

        TabRow(selectedTabIndex = tab) {
            kinds.forEachIndexed { index, item ->
                Tab(
                    selected = tab == index,
                    onClick = { tab = index },
                    text = { Text(item.title) },
                )
            }
        }

        when {
            loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator()
            }

            error != null -> Text(
                error.orEmpty(),
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(16.dp),
            )

            else -> LazyColumn(Modifier.fillMaxSize()) {
                if (tab == 0 && playlists.isNotEmpty()) {
                    item {
                        Text(
                            "我的歌单",
                            style = MaterialTheme.typography.titleMedium,
                            modifier = Modifier.padding(start = 16.dp, top = 12.dp, bottom = 4.dp),
                        )
                    }
                    items(playlists, key = { "playlist-${it.id}" }) { playlist ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { selectedPlaylist = playlist }
                                .padding(horizontal = 16.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.Filled.PlaylistPlay, contentDescription = null)
                            Column(Modifier.weight(1f).padding(start = 12.dp)) {
                                Text(playlist.name, style = MaterialTheme.typography.bodyLarge)
                                Text(
                                    "${playlist.count} 首${if (playlist.isMine) "" else " · ${playlist.owner}"}",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                    item { HorizontalDivider(Modifier.padding(vertical = 8.dp)) }
                }

                if (items.isEmpty()) {
                    item {
                        Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                            Text(
                                "这里还空着",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                } else {
                    items(items, key = { it.id }) { song ->
                        SongRow(
                            song = song,
                            liked = app.isLiked(song.id),
                            onPlay = { onPlay(song, items) },
                            onToggleLike = { app.toggle(LibraryKind.LIKE, song.id) },
                        )
                    }
                }
            }
        }
    }
}

/** 歌单详情：进来再拉一次完整内容（列表里可能只带了数量）。 */
@Composable
private fun PlaylistDetailScreen(
    playlistId: String,
    fallbackName: String,
    onBack: () -> Unit,
    onPlay: (Song, List<Song>) -> Unit,
) {
    val app = LocalAppModel.current
    val scope = rememberCoroutineScope()
    var playlist by remember { mutableStateOf<Playlist?>(null) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(playlistId) {
        loading = true
        runCatching { app.api.playlist(playlistId) }
            .onSuccess { playlist = it }
            .onFailure { error = it.message }
        loading = false
    }

    Column(Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
            }
            Column(Modifier.weight(1f)) {
                Text(playlist?.name ?: fallbackName, style = MaterialTheme.typography.titleLarge)
                Text(
                    "${playlist?.count ?: 0} 首",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        when {
            loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator()
            }

            error != null -> Text(error.orEmpty(), color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(16.dp))

            else -> LazyColumn(Modifier.fillMaxSize()) {
                val songs = playlist?.items.orEmpty()
                items(songs, key = { it.id }) { song ->
                    SongRow(
                        song = song,
                        liked = app.isLiked(song.id),
                        onPlay = { onPlay(song, songs) },
                        onToggleLike = { app.toggle(LibraryKind.LIKE, song.id) },
                    )
                }
            }
        }
    }
}
