package com.tonicuisc.app.ui.search

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AssistChip
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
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
import com.tonicuisc.app.data.model.Song
import com.tonicuisc.app.data.model.withCover
import com.tonicuisc.app.ui.LocalAppModel
import com.tonicuisc.app.ui.components.SongRow
import kotlinx.coroutines.launch

/**
 * 搜索页（对标 iOS `SearchView`）：关键字搜索 + 最近搜索 + 封面补齐 + 分页「加载更多」。
 */
@Composable
fun SearchScreen(onPlay: (Song, List<Song>) -> Unit) {
    val app = LocalAppModel.current
    val scope = rememberCoroutineScope()

    var keyword by remember { mutableStateOf("") }
    var items by remember { mutableStateOf<List<Song>>(emptyList()) }
    var total by remember { mutableIntStateOf(0) }
    var hasMore by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var searched by remember { mutableStateOf(false) }

    fun load(nextOffset: Int, append: Boolean) {
        val query = keyword.trim()
        if (query.isEmpty() || loading) return
        loading = true
        error = null
        scope.launch {
            runCatching { app.api.search(keyword = query, offset = nextOffset) }
                .onSuccess { page ->
                    searched = true
                    total = page.total
                    hasMore = page.hasMore
                    items = if (append) items + page.items else page.items
                    app.rememberSearch(query)
                    runCatching { app.api.covers(page.items.map { it.id }.take(30)) }
                        .onSuccess { covers ->
                            if (covers.isNotEmpty()) items = items.map { it.withCover(covers[it.id]) }
                        }
                }
                .onFailure { error = it.message ?: "搜索失败" }
            loading = false
        }
    }

    Column(Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            OutlinedTextField(
                value = keyword,
                onValueChange = { keyword = it },
                modifier = Modifier.weight(1f),
                singleLine = true,
                placeholder = { Text("搜歌名 / 歌手 / 专辑") },
            )
            IconButton(onClick = { load(0, append = false) }) {
                Icon(Icons.Filled.Search, contentDescription = "搜索")
            }
        }

        when {
            error != null -> Text(
                error.orEmpty(),
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(16.dp),
            )

            !searched -> {
                if (app.recentSearches.isNotEmpty()) {
                    Row(
                        modifier = Modifier
                            .horizontalScroll(rememberScrollState())
                            .padding(horizontal = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "最近",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        app.recentSearches.forEach { recent ->
                            AssistChip(
                                onClick = {
                                    keyword = recent
                                    load(0, append = false)
                                },
                                label = { Text(recent) },
                            )
                        }
                        TextButton(onClick = { app.clearSearches() }) { Text("清空") }
                    }
                }
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(
                        "输入关键字开始搜索",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            loading && items.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator()
            }

            else -> LazyColumn(Modifier.fillMaxSize()) {
                item {
                    Text(
                        "共 $total 首",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                    )
                }
                items(items, key = { it.id }) { song ->
                    SongRow(
                        song = song,
                        liked = app.isLiked(song.id),
                        onPlay = { onPlay(song, items) },
                        onToggleLike = { app.toggle(LibraryKind.LIKE, song.id) },
                    )
                }
                if (hasMore) {
                    item {
                        Box(Modifier.fillMaxWidth().padding(12.dp), contentAlignment = Alignment.Center) {
                            TextButton(onClick = { load(items.size, append = true) }) {
                                Text(if (loading) "加载中…" else "加载更多")
                            }
                        }
                    }
                }
            }
        }
    }
}
