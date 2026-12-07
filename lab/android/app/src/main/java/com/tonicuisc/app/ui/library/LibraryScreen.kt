package com.tonicuisc.app.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PlaylistPlay
import androidx.compose.material.icons.filled.RemoveCircleOutline
import androidx.compose.material.icons.filled.Star
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tonicuisc.app.data.model.LibraryKind
import com.tonicuisc.app.data.model.Playlist
import com.tonicuisc.app.data.model.Song
import com.tonicuisc.app.ui.LocalAppModel
import com.tonicuisc.app.ui.components.SongRow
import kotlinx.coroutines.launch

/**
 * 资料库（对标 iOS `LibraryView` + `LibraryKindView` + `PlaylistDetailView`）：
 * 上面三个方块（喜欢 / 收藏 / 最近），下面是我创建的歌单。
 *
 * 点方块进入完整歌曲列表；点歌单进入歌单详情。新建 / 删除歌单、清空列表、移除单曲都保留。
 */
@Composable
fun LibraryScreen(onPlay: (Song, List<Song>) -> Unit) {
    val app = LocalAppModel.current
    val playerState by app.player.state.collectAsState()

    var selectedKind by remember { mutableStateOf<LibraryKind?>(null) }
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

    val kind = selectedKind
    if (kind != null) {
        LibraryKindScreen(
            kind = kind,
            playerState = playerState,
            onBack = { selectedKind = null },
            onPlay = onPlay,
        )
        return
    }

    LibraryHome(
        onOpenKind = { selectedKind = it },
        onOpenPlaylist = { selectedPlaylist = it },
    )
}

@Composable
private fun LibraryHome(
    onOpenKind: (LibraryKind) -> Unit,
    onOpenPlaylist: (Playlist) -> Unit,
) {
    val app = LocalAppModel.current
    val scope = rememberCoroutineScope()

    var playlists by remember { mutableStateOf<List<Playlist>>(emptyList()) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var showCreate by remember { mutableStateOf(false) }

    LaunchedEffect(app.isAuthenticated, reload) {
        if (!app.isAuthenticated) {
            playlists = emptyList()
            error = null
            return@LaunchedEffect
        }
        loading = true
        error = null
        app.refreshLibrary()
        runCatching { app.api.myPlaylists() }
            .onSuccess { playlists = it }
            .onFailure { error = it.message }
        loading = false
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

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("资料库", style = MaterialTheme.typography.headlineMedium, modifier = Modifier.weight(1f))
            if (app.isAuthenticated) {
                IconButton(onClick = { showCreate = true }) {
                    Icon(Icons.Filled.Add, contentDescription = "新建歌单")
                }
            }
        }

        if (!app.isAuthenticated) {
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(MaterialTheme.colorScheme.surface)
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text("登录后显示你的资料库", style = MaterialTheme.typography.titleSmall)
                Text(
                    "「喜欢」「收藏」「播放历史」和歌单都按账户存在服务端，去「我的」配对设备后就能同步。",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        } else {
            // ---------------------------------------------------------- 三个方块
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val counts = app.librarySummary?.counts
                LibraryKind.entries.forEach { kind ->
                    LibraryTile(
                        kind = kind,
                        count = when (kind) {
                            LibraryKind.LIKE -> counts?.like
                            LibraryKind.FAVORITE -> counts?.favorite
                            LibraryKind.HISTORY -> counts?.history
                        },
                        modifier = Modifier.weight(1f),
                        onClick = { onOpenKind(kind) },
                    )
                }
            }

            // ---------------------------------------------------------- 我的歌单
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("我的歌单", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
                    if (loading) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                        )
                    }
                    Text(
                        "${playlists.size} 个",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }

                if (error != null && playlists.isEmpty()) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            error.orEmpty(),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(onClick = { reload++ }) { Text("重试") }
                    }
                } else if (playlists.isEmpty() && !loading) {
                    Text(
                        "还没有创建歌单，点右上角的「+」建一个。",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    playlists.forEach { playlist ->
                        PlaylistRow(playlist = playlist, onClick = { onOpenPlaylist(playlist) })
                    }
                }
            }
        }
    }
}

@Composable
private fun LibraryTile(
    kind: LibraryKind,
    count: Int?,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val (icon, tint) = when (kind) {
        LibraryKind.LIKE -> Icons.Filled.Favorite to Color(0xFFFF5C7A)
        LibraryKind.FAVORITE -> Icons.Filled.Star to Color(0xFFFFB020)
        LibraryKind.HISTORY -> Icons.Filled.History to MaterialTheme.colorScheme.primary
    }
    val shape = RoundedCornerShape(16.dp)

    Column(
        modifier
            .aspectRatio(1f)
            .clip(shape)
            .background(MaterialTheme.colorScheme.surface)
            .border(0.5.dp, MaterialTheme.colorScheme.outline.copy(alpha = 0.5f), shape)
            .clickable(onClick = onClick)
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Box(
            Modifier
                .size(34.dp)
                .clip(CircleShape)
                .background(tint.copy(alpha = 0.14f)),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(18.dp))
        }
        Text(
            kind.title,
            style = MaterialTheme.typography.titleSmall,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Text(
            if (count != null) "$count 首" else "—",
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun PlaylistRow(playlist: Playlist, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .size(46.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(
                    Brush.linearGradient(
                        listOf(
                            MaterialTheme.colorScheme.primary,
                            MaterialTheme.colorScheme.primary.copy(alpha = 0.55f),
                        ),
                    ),
                ),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Filled.PlaylistPlay,
                contentDescription = null,
                tint = Color.White,
                modifier = Modifier.size(20.dp),
            )
        }
        Column(
            Modifier
                .weight(1f)
                .padding(start = 12.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                playlist.name.ifBlank { "未命名歌单" },
                style = MaterialTheme.typography.bodyLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                "${playlist.count} 首 · ${if (playlist.isPublic) "公开" else "私密"}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Icon(
            Icons.Filled.ChevronRight,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** 单个列表的歌曲页：我喜欢 / 收藏 / 历史播放。 */
@Composable
private fun LibraryKindScreen(
    kind: LibraryKind,
    playerState: com.tonicuisc.app.playback.PlaybackState,
    onBack: () -> Unit,
    onPlay: (Song, List<Song>) -> Unit,
) {
    val app = LocalAppModel.current
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<Song>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var confirmClear by remember { mutableStateOf(false) }

    LaunchedEffect(kind, app.isAuthenticated, reload) {
        loading = true
        error = null
        runCatching { app.api.libraryItems(kind) }
            .onSuccess { items = it.items }
            .onFailure { error = it.message }
        loading = false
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
                .padding(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
            }
            Text(kind.title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
            TextButton(onClick = { reload++ }) { Text("刷新") }
            if (items.isNotEmpty()) {
                TextButton(onClick = { confirmClear = true }) { Text("清空") }
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                "${items.size} 首",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.weight(1f),
            )
            if (items.isNotEmpty()) {
                TextButton(onClick = { onPlay(items.first(), items) }) {
                    Icon(Icons.Filled.PlayArrow, contentDescription = null)
                    Text("播放全部")
                }
            }
        }

        when {
            loading && items.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator()
            }

            error != null && items.isEmpty() -> Text(
                error.orEmpty(),
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(16.dp),
            )

            items.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    if (kind == LibraryKind.HISTORY) "听过的歌会自动出现在这里" else "在歌曲上点一下红心，就会收进来",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            else -> LazyColumn(Modifier.fillMaxSize()) {
                items(items, key = { it.id }) { song ->
                    SongRow(
                        song = song,
                        liked = app.isLiked(song.id),
                        isCurrent = playerState.current?.id == song.id,
                        isPlaying = playerState.isPlaying,
                        onPlay = { onPlay(song, items) },
                        onToggleLike = { app.toggle(LibraryKind.LIKE, song.id) },
                    )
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
    val playerState by app.player.state.collectAsState()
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

        val songs = playlist?.items.orEmpty()
        if (songs.isNotEmpty()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "${songs.size} 首",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
                TextButton(onClick = { onPlay(songs.first(), songs) }) {
                    Icon(Icons.Filled.PlayArrow, contentDescription = null)
                    Text("播放全部")
                }
            }
        }

        when {
            loading && songs.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator()
            }

            error != null && songs.isEmpty() -> Text(
                error.orEmpty(),
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(16.dp),
            )

            songs.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text("歌单还是空的", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }

            else -> LazyColumn(Modifier.fillMaxSize()) {
                items(songs, key = { it.id }) { song ->
                    SongRow(
                        song = song,
                        liked = app.isLiked(song.id),
                        isCurrent = playerState.current?.id == song.id,
                        isPlaying = playerState.isPlaying,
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
