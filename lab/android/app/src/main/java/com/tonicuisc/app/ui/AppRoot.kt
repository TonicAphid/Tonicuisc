package com.tonicuisc.app.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import com.tonicuisc.app.ui.discover.DiscoverScreen
import com.tonicuisc.app.ui.library.LibraryScreen
import com.tonicuisc.app.ui.player.MiniPlayerBar
import com.tonicuisc.app.ui.player.NowPlayingScreen
import com.tonicuisc.app.ui.profile.ProfileScreen
import com.tonicuisc.app.ui.search.SearchScreen

/**
 * App 外壳（对标 iOS `AppShell`）：底部四个标签 + 迷你播放条 + 全屏播放页 + 全局错误提示。
 *
 * 全屏播放页暂时用状态覆盖（不做导航栈）：iOS 端也是一个全屏弹层，Android 上
 * 等页面多了再换成 Navigation 的模态路由。
 */
@Composable
fun AppRoot() {
    val app = LocalAppModel.current
    val playerState by app.player.state.collectAsState()
    var tab by rememberSaveable { mutableIntStateOf(0) }
    var showNowPlaying by rememberSaveable { mutableStateOf(false) }
    val snackbar = remember { SnackbarHostState() }

    LaunchedEffect(app.lastError) {
        val message = app.lastError
        if (message != null) {
            snackbar.showSnackbar(message)
            app.dismissError()
        }
    }

    if (showNowPlaying) {
        NowPlayingScreen(onClose = { showNowPlaying = false })
        return
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            Column {
                MiniPlayerBar(
                    state = playerState,
                    onOpen = { showNowPlaying = true },
                    onToggle = { app.player.toggle() },
                    onNext = { app.player.next() },
                )
                NavigationBar(containerColor = MaterialTheme.colorScheme.surface) {
                    NavigationBarItem(
                        selected = tab == 0,
                        onClick = { tab = 0 },
                        icon = { Icon(Icons.Filled.Home, contentDescription = null) },
                        label = { Text("发现") },
                    )
                    NavigationBarItem(
                        selected = tab == 1,
                        onClick = { tab = 1 },
                        icon = { Icon(Icons.Filled.Search, contentDescription = null) },
                        label = { Text("搜索") },
                    )
                    NavigationBarItem(
                        selected = tab == 2,
                        onClick = { tab = 2 },
                        icon = { Icon(Icons.Filled.LibraryMusic, contentDescription = null) },
                        label = { Text("资料库") },
                    )
                    NavigationBarItem(
                        selected = tab == 3,
                        onClick = { tab = 3 },
                        icon = { Icon(Icons.Filled.Person, contentDescription = null) },
                        label = { Text("我的") },
                    )
                }
            }
        },
    ) { padding ->
        Box(
            Modifier
                .fillMaxSize()
                .padding(padding),
        ) {
            when (tab) {
                0 -> DiscoverScreen(onPlay = { song, songs -> app.player.playSong(song, songs) })
                1 -> SearchScreen(onPlay = { song, songs -> app.player.playSong(song, songs) })
                2 -> LibraryScreen(onPlay = { song, songs -> app.player.playSong(song, songs) })
                else -> ProfileScreen()
            }
        }
    }
}
