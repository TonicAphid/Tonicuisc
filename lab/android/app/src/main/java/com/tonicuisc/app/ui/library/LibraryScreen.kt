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
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.PlaylistPlay
import androidx.compose.material.icons.filled.RemoveCircleOutline
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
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
 * 喜欢 / 收藏 / 最近 三个列表 + 我创建的歌单；支持新建/删除歌单、清空列表、歌单内移除单曲。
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
    var reload by remember { mutableIntStateOf(0) }
    var showCreate by remember { mutableStateOf(false) }
    var confirmClear by remember { mutableStateOf(false) }

    LaunchedEffect(kind, app.isAuthenticated, reload) {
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

    LaunchedEffect(app.isAuthenticated, reload) {
        playlists = if (app.isAuthenticated) {
            runCatching { app.api.myPlaylists() }.getOrDefault(emptyList())
        } else {
            emptyList()
        }
    }

    if (showCreate) {
        CreatePlaylistDialog(
            onDismiss = { showCreate = false },
            onCreate = { name, description, isPublic ->
                scope.launch {
                    runCatching { app.api.createPlaylist(name, description, isPublic) }
                        .onSuccess { reload++ }
                        .onFailure { error = it.message }
                    showCreate = false
                }
            },
        )
    }

    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            title = { Text("清空「${kind.title}」？") },
            text = { Text("只会清空服务端这个列表，不会删除歌本身。") },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmClear = false
                        scope.launch {
                            runCatching { app.api.clearLibrary(kind) }
                                .onSuccess {
                                    items = emptyList()
                                    app.refreshLibrary()
                                    reload++
                                }
                                .onFailure { error = it.message }
                        }
                    },
                ) { Text("清空") }
            },
            dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("取消") } },
        )
    }

    Column(Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 8.dp, top = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("资料库", style = MaterialTheme.typography.headlineMedium, modifier = Modifier.weight(1f))
            if (app.isAuthenticated) {
                TextButton(onClick = { showCreate = true }) {
                    Icon(Icons.Filled.Add, contentDescription = null)
                    Text("新建歌单")
                }
            }
        }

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

        val counts = app.librarySummary?.counts
        TabRow(selectedTabIndex = tab) {
            kinds.forEachIndexed { index, item ->
                val count = when (item) {
                    LibraryKind.LIKE -> counts?.like
                    LibraryKind.FAVORITE -> counts?.favorite
                    LibraryKind.HISTORY -> counts?.history
                }
                Tab(
                    selected = tab == index,
                    onClick = { tab = index },
                    text = { Text(if (count != null) "${item.title} $count" else item.title) },
                )
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.End,
        ) {
            TextButton(onClick = { reload++ }) { Text("刷新") }
            TextButton(onClick = { confirmClear = true }) { Text("清空") }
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
                            Text("这里还空着", color = MaterialTheme.colorScheme.onSurfaceVariant)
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

@Composable
private fun CreatePlaylistDialog(
    onDismiss: () -> Unit,
    onCreate: (name: String, description: String, isPublic: Boolean) -> Unit,
) {
    var name by remember { mutableStateOf("") }
    var description by remember { mutableStateOf("") }
    var isPublic by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("新建歌单") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text("名称") },
                    singleLine = true,
                )
                OutlinedTextField(
                    value = description,
                    onValueChange = { description = it },
                    label = { Text("描述（可选）") },
                )
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("公开", Modifier.weight(1f))
                    Switch(checked = isPublic, onCheckedChange = { isPublic = it })
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = { onCreate(name.trim(), description.trim(), isPublic) },
                enabled = name.isNotBlank(),
            ) { Text("创建") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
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
    var confirmDelete by remember { mutableStateOf(false) }

    fun reload() {
        scope.launch {
            loading = true
            runCatching { app.api.playlist(playlistId) }
                .onSuccess { playlist = it }
                .onFailure { error = it.message }
            loading = false
        }
    }

    LaunchedEffect(playlistId) { reload() }

    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text("删除这个歌单？") },
            text = { Text("删除后不可恢复（歌本身不会删）。") },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmDelete = false
                        scope.launch {
                            runCatching { app.api.deletePlaylist(playlistId) }
                                .onSuccess { onBack() }
                                .onFailure { error = it.message }
                        }
                    },
                ) { Text("删除") }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("取消") } },
        )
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
                    "${playlist?.count ?: 0} 首${if (playlist?.isMine == true) "" else " · 只读"}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (playlist?.isMine == true) {
                IconButton(onClick = { confirmDelete = true }) {
                    Icon(Icons.Filled.DeleteOutline, contentDescription = "删除歌单")
                }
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

            else -> {
                val songs = playlist?.items.orEmpty()
                LazyColumn(Modifier.fillMaxSize()) {
                    items(songs, key = { it.id }) { song ->
                        SongRow(
                            song = song,
                            liked = app.isLiked(song.id),
                            onPlay = { onPlay(song, songs) },
                            onToggleLike = { app.toggle(LibraryKind.LIKE, song.id) },
                            trailing = {
                                if (playlist?.isMine == true) {
                                    IconButton(
                                        onClick = {
                                            scope.launch {
                                                runCatching { app.api.removePlaylistItem(playlistId, song.id) }
                                                    .onSuccess { reload() }
                                                    .onFailure { error = it.message }
                                            }
                                        },
                                    ) {
                                        Icon(Icons.Filled.RemoveCircleOutline, contentDescription = "从歌单移除")
                                    }
                                }
                            },
                        )
                    }
                }
            }
        }
    }
}
