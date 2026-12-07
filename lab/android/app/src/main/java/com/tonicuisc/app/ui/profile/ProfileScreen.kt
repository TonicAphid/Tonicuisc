package com.tonicuisc.app.ui.profile

import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Logout
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Smartphone
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.tonicuisc.app.data.model.ListenHeatmap
import com.tonicuisc.app.ui.LocalAppModel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private const val HEATMAP_DAYS = 200

/**
 * 「我的」（对标 iOS `ProfileView`）：只放账号与听歌数据。
 *
 * 服务器、播放模式、设备、关于全部挪到 [SettingsScreen]（右上角齿轮进入）。
 */
@Composable
fun ProfileScreen(onOpenSettings: () -> Unit) {
    val app = LocalAppModel.current
    val playerState by app.player.state.collectAsState()
    val scope = rememberCoroutineScope()
    var showLogin by remember { mutableStateOf(false) }
    var heatmap by remember { mutableStateOf<ListenHeatmap?>(null) }
    var heatmapError by remember { mutableStateOf<String?>(null) }
    var heatmapLoading by remember { mutableStateOf(false) }

    suspend fun loadHeatmap(silent: Boolean = false) {
        if (!app.isAuthenticated) {
            heatmap = null
            heatmapError = null
            return
        }
        if (!silent || heatmap == null) heatmapLoading = true
        runCatching { app.api.listenHeatmap(HEATMAP_DAYS) }
            .onSuccess {
                heatmap = it
                heatmapError = null
            }
            .onFailure { error ->
                // 轮询失败不把已有数据换成错误页
                if (!silent || heatmap == null) {
                    heatmapError = error.message ?: "加载失败"
                }
            }
        heatmapLoading = false
    }

    LaunchedEffect(app.isAuthenticated) {
        if (app.isAuthenticated) {
            app.refreshAccount()
            loadHeatmap()
        } else {
            heatmap = null
            heatmapError = null
        }
    }

    // 播放中每 10 秒静默刷一次：播放端每 20 秒上报，看着接近实时。
    LaunchedEffect(app.isAuthenticated, playerState.isPlaying) {
        if (!app.isAuthenticated || !playerState.isPlaying) return@LaunchedEffect
        while (true) {
            delay(10_000)
            loadHeatmap(silent = true)
        }
    }

    if (showLogin) {
        DeviceLoginDialog(onDismiss = { showLogin = false })
    }

    Column(
        Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Box(Modifier.fillMaxWidth()) {
            Text(
                "我的",
                style = MaterialTheme.typography.titleLarge,
                modifier = Modifier.align(Alignment.Center),
            )
            IconButton(
                onClick = onOpenSettings,
                modifier = Modifier.align(Alignment.CenterEnd),
            ) {
                Icon(Icons.Filled.Settings, contentDescription = "设置")
            }
        }

        AccountCard(onLogin = { showLogin = true })

        HeatmapCard(
            heatmap = heatmap,
            error = heatmapError,
            loading = heatmapLoading,
            authenticated = app.isAuthenticated,
            onRetry = { scope.launch { loadHeatmap() } },
        )
    }
}

@Composable
private fun AccountCard(onLogin: () -> Unit) {
    val app = LocalAppModel.current
    val authenticated = app.isAuthenticated
    val displayName = when {
        !authenticated -> "未登录"
        else -> listOfNotNull(app.account?.username, app.credentials?.username)
            .map { it.trim() }
            .firstOrNull { it.isNotEmpty() }
            ?: "Tonicuisc 用户"
    }
    val deviceName = app.account?.deviceName?.takeIf { it.isNotBlank() }
        ?: "${Build.MODEL}（Android）"

    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(
                0.5.dp,
                MaterialTheme.colorScheme.outline.copy(alpha = 0.35f),
                RoundedCornerShape(18.dp),
            )
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier
                    .size(62.dp)
                    .clip(CircleShape)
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
                if (authenticated) {
                    Text(
                        displayName.take(1).uppercase(),
                        style = MaterialTheme.typography.headlineSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = Color.White,
                    )
                } else {
                    Icon(
                        Icons.Filled.Person,
                        contentDescription = null,
                        tint = Color.White,
                        modifier = Modifier.size(30.dp),
                    )
                }
            }
            Column(
                Modifier
                    .weight(1f)
                    .padding(start = 14.dp),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                Text(
                    displayName,
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    if (authenticated) "已同步喜欢、收藏和播放历史" else "登录后同步喜欢、收藏和播放历史",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        HorizontalDivider(color = MaterialTheme.colorScheme.outline.copy(alpha = 0.4f))

        if (authenticated) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                InfoPill(Icons.Filled.Smartphone, deviceName)
                app.account?.createdAt?.takeIf { it > 0 }?.let {
                    InfoPill(Icons.Filled.DateRange, "加入于 ${formatEpochDate(it)}")
                }
            }
            OutlinedButton(
                onClick = { app.signOut() },
                modifier = Modifier.fillMaxWidth(),
                colors = ButtonDefaults.outlinedButtonColors(
                    contentColor = MaterialTheme.colorScheme.error,
                ),
            ) {
                Icon(
                    Icons.Filled.Logout,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(Modifier.width(8.dp))
                Text("退出登录")
            }
        } else {
            Text(
                "配对设备后，「我喜欢」「收藏」和播放历史都会同步到你的账户。",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Button(
                onClick = onLogin,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Icon(
                    Icons.Filled.QrCodeScanner,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(Modifier.width(8.dp))
                Text("设备码登录")
            }
        }
    }
}

@Composable
private fun InfoPill(icon: ImageVector, text: String) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .clip(CircleShape)
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .padding(horizontal = 10.dp, vertical = 5.dp),
    ) {
        Icon(
            icon,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(12.dp),
        )
        Spacer(Modifier.width(4.dp))
        Text(
            text,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun HeatmapCard(
    heatmap: ListenHeatmap?,
    error: String?,
    loading: Boolean,
    authenticated: Boolean,
    onRetry: () -> Unit,
) {
    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(
                0.5.dp,
                MaterialTheme.colorScheme.outline.copy(alpha = 0.35f),
                RoundedCornerShape(18.dp),
            )
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text("听歌热力图", style = MaterialTheme.typography.titleMedium)
                Text(
                    heatmapSubtitle(heatmap, authenticated, error),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (loading) {
                CircularProgressIndicator(
                    modifier = Modifier.size(18.dp),
                    strokeWidth = 2.dp,
                )
            }
        }

        when {
            !authenticated -> Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant)
                    .padding(12.dp),
            ) {
                Icon(
                    Icons.Filled.Lock,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(14.dp),
                )
                Spacer(Modifier.width(10.dp))
                Text(
                    "配对设备后，这里会显示你每天的听歌时长。",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            heatmap != null -> {
                StatsRow(heatmap)
                ListeningHeatmapView(heatmap)
                Text(
                    "累计按账户统计，包含其他已登录客户端；播放中约每 20 秒同步一次。",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            error != null -> Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant)
                    .padding(12.dp),
            ) {
                Text(
                    error,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
                TextButton(onClick = onRetry) { Text("重试") }
            }

            else -> Box(
                Modifier
                    .fillMaxWidth()
                    .height(96.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator(
                    modifier = Modifier.size(22.dp),
                    strokeWidth = 2.dp,
                )
            }
        }
    }
}

@Composable
private fun StatsRow(heatmap: ListenHeatmap) {
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        StatTile("总时长", formatDuration(heatmap.totalSeconds), Modifier.weight(1f))
        StatTile("今天", formatDuration(todaySeconds(heatmap)), Modifier.weight(1f))
        StatTile("连续", "${heatmap.streakDays} 天", Modifier.weight(1f))
        StatTile("单日最多", formatDuration(heatmap.peakSeconds), Modifier.weight(1f))
    }
}

@Composable
private fun StatTile(title: String, value: String, modifier: Modifier = Modifier) {
    Column(
        modifier
            .clip(RoundedCornerShape(10.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text(
            title,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            value,
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = FontWeight.SemiBold,
        )
    }
}

private fun heatmapSubtitle(heatmap: ListenHeatmap?, authenticated: Boolean, error: String?): String {
    if (!authenticated) return "登录后开始记录"
    if (heatmap != null) {
        val listenedDays = heatmap.items.count { it.seconds > 0 }
        return "$listenedDays 天有记录 · 单日最多 ${formatDuration(heatmap.peakSeconds)}"
    }
    if (error != null) return "加载失败"
    return "正在加载…"
}

/** 今天已经听了多久：用本机日期去对服务端的 `yyyyMMdd`。 */
private fun todaySeconds(heatmap: ListenHeatmap): Int {
    val today = java.time.LocalDate.now()
    val key = "%04d%02d%02d".format(today.year, today.monthValue, today.dayOfMonth)
    return heatmap.items.firstOrNull { it.date == key }?.seconds ?: 0
}

/** Unix 秒 → 本地日期（`2026-01-31`）。 */
private fun formatEpochDate(seconds: Double): String =
    java.time.Instant.ofEpochSecond(seconds.toLong())
        .atZone(java.time.ZoneId.systemDefault())
        .toLocalDate()
        .toString()

private fun formatDuration(seconds: Int): String {
    if (seconds <= 0) return "0"
    if (seconds >= 3600) {
        val hours = seconds / 3600.0
        return if (hours >= 10) "%.0f 小时".format(hours) else "%.1f 小时".format(hours)
    }
    return "${maxOf(1, seconds / 60)} 分钟"
}
