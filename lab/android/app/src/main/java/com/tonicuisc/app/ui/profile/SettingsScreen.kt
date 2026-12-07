package com.tonicuisc.app.ui.profile

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Button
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
import com.tonicuisc.app.data.store.ServerAddress
import com.tonicuisc.app.session.ServerStatus
import com.tonicuisc.app.ui.LocalAppModel
import kotlinx.coroutines.launch

/**
 * 设置（对标 iOS `SettingsView`）：服务器、播放、缓存、设备、关于。
 *
 * 从「我的」右上角齿轮进入；账号与听歌数据留在「我的」。
 */
@Composable
fun SettingsScreen(onBack: () -> Unit) {
    val app = LocalAppModel.current
    val scope = rememberCoroutineScope()
    var addressDraft by remember { mutableStateOf(ServerAddress.display(app.serverAddress)) }
    var addressError by remember { mutableStateOf<String?>(null) }
    var cacheText by remember { mutableStateOf("统计中…") }
    val playbackMode by app.player.state.collectAsState()

    LaunchedEffect(app.serverAddress) {
        addressDraft = ServerAddress.display(app.serverAddress)
    }

    LaunchedEffect(Unit) {
        val (count, bytes) = app.player.cacheStats()
        cacheText = "${count} 首 · ${bytes / 1024 / 1024} MB"
    }

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState()),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
            }
            Text("设置", style = MaterialTheme.typography.titleLarge)
        }

        Column(
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(24.dp),
        ) {
            // ---------------------------------------------------------- 服务器
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SectionTitle("服务器")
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
                Text(
                    "指向你自己运行的 Tonicuisc 服务端。手机调试时填电脑的局域网 IP，别用 127.0.0.1。",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            HorizontalDivider()

            // ---------------------------------------------------------- 播放
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SectionTitle("播放")
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("播放模式", style = MaterialTheme.typography.bodyLarge)
                        Text(
                            playbackMode.mode.title,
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
                SettingSwitch(
                    title = "忽略系统「减弱动态效果」",
                    subtitle = "歌词波浪、逐字扫光靠动效实现；开着这一项时按 App 自己的设置走。",
                    checked = app.preferences.ignoreSystemReduceMotion,
                    onCheckedChange = { app.setIgnoreSystemReduceMotion(it) },
                )
            }

            HorizontalDivider()

            // ---------------------------------------------------------- 缓存
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SectionTitle("缓存")
                SettingSwitch(
                    title = "边听边存",
                    subtitle = "本机存一份，断网也能听；同时让服务端也缓存一份。",
                    checked = app.preferences.audioCacheEnabled,
                    onCheckedChange = { app.setCacheEnabled(it) },
                )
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

            if (app.isAuthenticated) {
                HorizontalDivider()

                // ---------------------------------------------------------- 设备
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    SectionTitle("设备")
                    if (app.devices.isEmpty()) {
                        Text(
                            "没有其它设备",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    } else {
                        app.devices.forEach { device ->
                            DeviceRow(
                                device = device,
                                onRevoke = {
                                    scope.launch {
                                        runCatching { app.api.revokeDevice(device.id) }
                                        if (device.current) app.signOut() else app.refreshAccount()
                                    }
                                },
                            )
                        }
                    }
                }
            }

            HorizontalDivider()

            // ---------------------------------------------------------- 关于
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SectionTitle("关于")
                AboutRow("版本", "${BuildConfig.VERSION_NAME}（Android）")
                AboutRow("服务器", ServerAddress.display(app.serverAddress))
            }
        }
    }
}

/** Unix 秒 → 本地时间（`2026-01-31 08:30`）。 */
private fun formatEpochDateTime(seconds: Double): String =
    java.time.Instant.ofEpochSecond(seconds.toLong())
        .atZone(java.time.ZoneId.systemDefault())
        .format(java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm"))

@Composable
private fun SectionTitle(text: String) {    Text(
        text,
        style = MaterialTheme.typography.titleMedium,
        color = MaterialTheme.colorScheme.primary,
    )
}

@Composable
private fun AboutRow(title: String, value: String) {
    Row(Modifier.fillMaxWidth()) {
        Text(title, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
        Text(
            value,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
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
                    append(device.lastSeen?.takeIf { it > 0 }?.let { "最近活跃 " + formatEpochDateTime(it) } ?: "从未活跃")
                    if (device.current) append(" · 本机")
                    if (device.blocked) append(" · 未绑定账户")
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (device.current) {
            Text(
                "本机",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.primary,
            )
        } else {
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
