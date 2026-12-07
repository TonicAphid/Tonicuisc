package com.tonicuisc.app.ui.profile

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.tonicuisc.app.BuildConfig
import com.tonicuisc.app.data.model.DeviceInfo
import com.tonicuisc.app.data.model.ListenHeatmap
import com.tonicuisc.app.data.store.ServerAddress
import com.tonicuisc.app.session.ServerStatus
import com.tonicuisc.app.ui.LocalAppModel
import kotlinx.coroutines.launch

/**
 * 「我的」（对标 iOS `ProfileView` + `SettingsView` 的基础部分）。
 *
 * 第一版包含：服务器地址与连接状态、设备码登录 / 退出、缓存设置、动效覆盖开关、版本信息。
 * 听歌热力图、设备列表随后接入。
 */
@Composable
fun ProfileScreen() {
    val app = LocalAppModel.current
    val scope = rememberCoroutineScope()
    var addressDraft by remember { mutableStateOf(ServerAddress.display(app.serverAddress)) }
    var addressError by remember { mutableStateOf<String?>(null) }
    var showLogin by remember { mutableStateOf(false) }
    var heatmap by remember { mutableStateOf<ListenHeatmap?>(null) }
    var devices by remember { mutableStateOf<List<DeviceInfo>>(emptyList()) }
    var cacheText by remember { mutableStateOf("统计中…") }

    LaunchedEffect(app.serverAddress) {
        addressDraft = ServerAddress.display(app.serverAddress)
    }

    // 登录后拉「听歌热力图 + 设备列表」；退出登录清空
    LaunchedEffect(app.isAuthenticated, app.serverAddress) {
        if (app.isAuthenticated) {
            heatmap = runCatching { app.api.listenHeatmap(180) }.getOrNull()
            devices = runCatching { app.api.devices() }.getOrDefault(emptyList())
        } else {
            heatmap = null
            devices = emptyList()
        }
    }

    // 本机缓存统计（异步，首帧先显示省略号）
    LaunchedEffect(Unit) {
        val (count, bytes) = app.player.cacheStats()
        cacheText = "${count} 首 · ${bytes / 1024 / 1024} MB"
    }

    if (showLogin) {
        DeviceLoginDialog(onDismiss = { showLogin = false })
    }

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        Text("我的", style = MaterialTheme.typography.headlineMedium)

        // ---------------------------------------------------------- 服务器
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("服务器", style = MaterialTheme.typography.titleMedium)
            OutlinedTextField(
                value = addressDraft,
                onValueChange = {
                    addressDraft = it
                    addressError = null
                },
                label = { Text("地址（如 192.168.1.10:8000）") },
                singleLine = true,
                isError = addressError != null,
                modifier = Modifier.fillMaxWidth(),
            )
            addressError?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Button(
                    onClick = {
                        if (app.applyServerAddress(addressDraft)) {
                            addressError = null
                            addressDraft = ServerAddress.display(app.serverAddress)
                        } else {
                            addressError = "地址格式不对，示例：192.168.1.10:8000"
                        }
                    },
                ) { Text("应用") }
                TextButton(onClick = { app.refreshServerStatus() }) { Text("测试连接") }
                Text(
                    text = when (app.serverStatus) {
                        ServerStatus.ONLINE -> "已连接"
                        ServerStatus.OFFLINE -> "连不上"
                        ServerStatus.CHECKING -> "正在连接…"
                        ServerStatus.UNKNOWN -> "未检测"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = when (app.serverStatus) {
                        ServerStatus.ONLINE -> MaterialTheme.colorScheme.primary
                        ServerStatus.OFFLINE -> MaterialTheme.colorScheme.error
                        else -> MaterialTheme.colorScheme.onSurfaceVariant
                    },
                )
            }
        }

        HorizontalDivider()

        // ---------------------------------------------------------- 账号
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("账号", style = MaterialTheme.typography.titleMedium)
            if (app.isAuthenticated) {
                Text(app.credentials?.username ?: "已登录设备")
                Text(
                    "设备 ID：${app.credentials?.deviceId.orEmpty().take(12)}…",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                TextButton(onClick = { app.signOut() }) { Text("退出登录") }
            } else {
                Text(
                    "登录后可以同步喜欢 / 收藏 / 播放历史。",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Button(onClick = { showLogin = true }) { Text("设备码登录") }
            }
        }

        HorizontalDivider()

        // ---------------------------------------------------------- 设置
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("设置", style = MaterialTheme.typography.titleMedium)
            SettingSwitch(
                title = "边听边存",
                subtitle = "本机存一份，断网也能听；同时让服务端也缓存一份。",
                checked = app.preferences.audioCacheEnabled,
                onCheckedChange = { app.setCacheEnabled(it) },
            )
            SettingSwitch(
                title = "忽略系统「减弱动态效果」",
                subtitle = "歌词波浪、逐字扫光靠动效实现；开着这一项时按 App 自己的设置走。",
                checked = app.preferences.ignoreSystemReduceMotion,
                onCheckedChange = { app.setIgnoreSystemReduceMotion(it) },
            )
            // 播放模式：和 iOS 一样按「顺序 → 列表循环 → 单曲循环 → 随机」轮换
            val playbackMode = app.player.state.collectAsState().value.mode
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("播放模式", style = MaterialTheme.typography.bodyLarge)
                    Text(
                        playbackMode.title,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                TextButton(
                    onClick = {
                        app.player.cycleMode()
                        app.setPlaybackMode(app.player.state.value.mode.name)
                    },
                ) { Text("切换") }
            }

            // 缓存上限：和 iOS 的 4 个档位一致
            Text("缓存上限", style = MaterialTheme.typography.bodyLarge)
            Row(
                modifier = Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                listOf(256, 512, 1024, 2048).forEach { megabytes ->
                    FilterChip(
                        selected = app.preferences.audioCacheLimitMb == megabytes,
                        onClick = { app.setCacheLimitMb(megabytes) },
                        label = { Text("$megabytes MB") },
                    )
                }
            }
            Text(
                "版本 ${BuildConfig.VERSION_NAME}（Android）",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }

        if (app.isAuthenticated) {
            HorizontalDivider()

            // ---------------------------------------------------------- 听歌统计
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("听歌统计", style = MaterialTheme.typography.titleMedium)
                val stats = heatmap
                if (stats == null) {
                    Text(
                        "正在加载…",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    ListeningHeatmapView(stats)
                }
            }

            HorizontalDivider()

            // ---------------------------------------------------------- 设备
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("设备", style = MaterialTheme.typography.titleMedium)
                if (devices.isEmpty()) {
                    Text(
                        "没有其它设备",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    devices.forEach { device ->
                        DeviceRow(
                            device = device,
                            onRevoke = {
                                scope.launch {
                                    runCatching { app.api.revokeDevice(device.id) }
                                    devices = runCatching { app.api.devices() }.getOrDefault(devices)
                                }
                            },
                        )
                    }
                }
            }
        }

        HorizontalDivider()

        // ---------------------------------------------------------- 缓存
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("缓存", style = MaterialTheme.typography.titleMedium)
            Text(
                "本机已缓存 $cacheText",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(
                    onClick = {
                        scope.launch {
                            val (count, bytes) = app.player.cacheStats()
                            cacheText = "${count} 首 · ${bytes / 1024 / 1024} MB"
                        }
                    },
                ) { Text("刷新") }
                TextButton(
                    onClick = {
                        scope.launch {
                            app.player.clearCache()
                            cacheText = "0 首 · 0 MB"
                        }
                    },
                ) { Text("清除缓存") }
            }
        }
    }
}

@Composable
private fun DeviceRow(device: DeviceInfo, onRevoke: () -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(device.name.ifBlank { device.id.take(12) }, style = MaterialTheme.typography.bodyLarge)
            Text(
                buildString {
                    append(device.lastSeen ?: "从未活跃")
                    if (device.current) append(" · 本机")
                    if (device.blocked) append(" · 未绑定账户")
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (!device.current) {
            TextButton(onClick = onRevoke) { Text("吊销") }
        }
    }
}

@Composable
private fun SettingSwitch(
    title: String,
    subtitle: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(
                subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}
