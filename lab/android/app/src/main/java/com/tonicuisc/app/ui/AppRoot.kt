package com.tonicuisc.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Person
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
import com.tonicuisc.app.ui.profile.SettingsScreen
import com.tonicuisc.app.ui.search.SearchScreen

/**
 * App 外壳（对标 iOS `AppShell`）：底部三个标签 + 迷你播放条 + 全屏播放页 + 全局错误提示。
 *
 * 搜索不再占一个 tab：从发现页右上角打开，以全屏覆盖层的形式呈现。
 * 全屏播放页 / 搜索 / 设置都用状态覆盖（不做导航栈），系统返回键逐层关闭。
 */
@Composable
fun AppRoot() {
    val app = LocalAppModel.current
    val playerState by app.player.state.collectAsState()
    var tab by rememberSaveable { mutableIntStateOf(0) }
    var showNowPlaying by rememberSaveable { mutableStateOf(false) }
    var showSearch by rememberSaveable { mutableStateOf(false) }
    var showSettings by rememberSaveable { mutableStateOf(false) }
    val snackbar = remember { SnackbarHostState() }

    LaunchedEffect(app.lastError) {
        val message = app.lastError
        if (message != null) {
            snackbar.showSnackbar(message)
            app.dismissError()
        }
    }

    BackHandler(enabled = showNowPlaying || showSearch || showSettings) {
        when {
            showNowPlaying -> showNowPlaying = false
            showSearch -> showSearch = false
            showSettings -> showSettings = false
        }
    }

    if (showNowPlaying) {
        NowPlayingScreen(onClose = { showNowPlaying = false })
        return
    }

    if (showSearch) {
        Box(
            Modifier
                .fillMaxSize()
                .background(MaterialTheme.colorScheme.background),
        ) {
            SearchScreen(
                onPlay = { song, songs -> app.player.playSong(song, songs) },
                onClose = { showSearch = false },
            )
        }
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
                    onPrevious = { app.player.previous() },
                )
                NavigationBar(containerColor = MaterialTheme.colorScheme.surface) {
                    NavigationBarItem(
                        selected = tab == 0,
                        onClick = { tab = 0; showSettings = false },
                        icon = { Icon(Icons.Filled.Home, contentDescription = null) },
                        label = { Text("发现") },
                    )
                    NavigationBarItem(
                        selected = tab == 1,
                        onClick = { tab = 1; showSettings = false },
                        icon = { Icon(Icons.Filled.LibraryMusic, contentDescription = null) },
                        label = { Text("资料库") },
                    )
                    NavigationBarItem(
                        selected = tab == 2,
                        onClick = { tab = 2; showSettings = false },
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
            when {
                showSettings -> SettingsScreen(onBack = { showSettings = false })
                tab == 0 -> DiscoverScreen(
                    onPlay = { song, songs -> app.player.playSong(song, songs) },
                    onOpenSearch = { showSearch = true },
                )
                tab == 1 -> LibraryScreen(onPlay = { song, songs -> app.player.playSong(song, songs) })
                else -> ProfileScreen(onOpenSettings = { showSettings = true })
            }
        }
    }
}
