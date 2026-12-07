package com.tonicuisc.app.session

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.tonicuisc.app.data.model.AccountProfile
import com.tonicuisc.app.data.model.DeviceCredentials
import com.tonicuisc.app.data.model.DeviceInfo
import com.tonicuisc.app.data.model.LibraryKind
import com.tonicuisc.app.data.model.LibrarySummary
import com.tonicuisc.app.data.net.ApiException
import com.tonicuisc.app.data.net.TonicApi
import com.tonicuisc.app.data.store.CredentialStore
import com.tonicuisc.app.data.store.PreferencesStore
import com.tonicuisc.app.data.store.ServerAddress
import com.tonicuisc.app.playback.AudioPlayer
import com.tonicuisc.app.playback.PlaybackMode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

enum class ServerStatus { UNKNOWN, CHECKING, ONLINE, OFFLINE }

/**
 * 应用级会话（对标 iOS `AppSession` 里「组合根」的那部分）。
 *
 * 只有一份：`TonicApplication.appModel` 里创建，Compose 通过 `LocalAppModel` 取。
 * 播放器、歌词、各个页面的临时状态都归它们自己的状态类管，这里只放跨页面共享的东西：
 * 服务器地址、凭证、资料库摘要、错误提示。
 */
class AppModel(context: Context) {
    private val appContext = context.applicationContext

    val preferences = PreferencesStore(appContext)
    private val credentialStore = CredentialStore(appContext)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** 当前服务器地址与 API 门面；地址一换就原地重建。 */
    var api: TonicApi by mutableStateOf(TonicApi(preferences.serverAddress))
        private set

    var serverAddress: String by mutableStateOf(preferences.serverAddress)
        private set

    var credentials: DeviceCredentials? by mutableStateOf(credentialStore.load())
        private set

    /**
     * 进程内唯一的播放器（ExoPlayer 由 media3 的 MediaSessionService 复用同一份）。
     * AppModel 建好就把 API 和偏好注入进去，切服务器 / 登录后重新注入。
     */
    val player: AudioPlayer = AudioPlayer.get(appContext, api).also { player ->
        player.setCacheEnabled(preferences.audioCacheEnabled)
        player.setCacheLimitMb(preferences.audioCacheLimitMb)
        player.setMode(PlaybackMode.fromRaw(preferences.playbackMode))
    }

    var serverStatus: ServerStatus by mutableStateOf(ServerStatus.UNKNOWN)
        private set

    var librarySummary: LibrarySummary? by mutableStateOf(null)
        private set

    /** `/api/me`：当前账户与本设备信息（头像首字母、设备名、加入日期用）。 */
    var account: AccountProfile? by mutableStateOf(null)
        private set

    /** `/api/devices`：账户下的所有设备（设置页的管理列表用）。 */
    var devices: List<DeviceInfo> by mutableStateOf(emptyList())
        private set

    /** 最近搜索：从偏好里读一份到 Compose 状态里，改完立刻能重组。 */
    var recentSearches: List<String> by mutableStateOf(preferences.recentSearches)
        private set

    var lastError: String? by mutableStateOf(null)
        private set

    val isAuthenticated: Boolean get() = credentials != null

    init {
        scope.launch { refreshServerStatus() }
        if (isAuthenticated) scope.launch { refreshAccount() }
    }

    // ------------------------------------------------------------ 服务器

    /** 应用一个新的服务器地址（原始输入）；非法返回 false。 */
    fun applyServerAddress(raw: String): Boolean {
        val normalized = ServerAddress.normalize(raw) ?: return false
        serverAddress = normalized
        preferences.serverAddress = normalized
        api = TonicApi(normalized, credentials?.apiKey)
        player.attachApi(api)
        serverStatus = ServerStatus.UNKNOWN
        librarySummary = null
        account = null
        devices = emptyList()
        scope.launch { refreshServerStatus() }
        if (isAuthenticated) scope.launch { refreshAccount() }
        return true
    }

    fun refreshServerStatus() {
        scope.launch {
            serverStatus = ServerStatus.CHECKING
            serverStatus = if (api.ping()) ServerStatus.ONLINE else ServerStatus.OFFLINE
        }
    }

    // ------------------------------------------------------------ 登录

    fun updateCredentials(newCredentials: DeviceCredentials?) {
        credentials = newCredentials
        api = TonicApi(serverAddress, newCredentials?.apiKey)
        player.attachApi(api)
        if (newCredentials == null) {
            credentialStore.clear()
            librarySummary = null
            account = null
            devices = emptyList()
        } else {
            credentialStore.save(newCredentials)
            scope.launch { refreshLibrary() }
            scope.launch { refreshAccount() }
        }
    }

    fun signOut() = updateCredentials(null)

    /**
     * 拉当前账户 + 设备列表，并顺手刷新资料库摘要。
     *
     * 401/403 说明本机密钥已经被吊销（服务端换库、在别处退出）：直接清凭证，
     * 免得每个页面都卡在「设备未授权」。
     */
    suspend fun refreshAccount() {
        if (!isAuthenticated) {
            account = null
            devices = emptyList()
            return
        }
        try {
            account = api.profile()
            devices = api.devices()
            runCatching { api.librarySummary() }.onSuccess { librarySummary = it }
        } catch (error: ApiException) {
            if (error.isUnauthorized) {
                signOut()
            } else {
                lastError = error.message
            }
        } catch (error: Exception) {
            lastError = error.message
        }
    }

    // ------------------------------------------------------------ 资料库

    fun refreshLibrary() {
        if (!isAuthenticated) return
        scope.launch {
            runCatching { api.librarySummary() }
                .onSuccess { librarySummary = it }
                .onFailure { lastError = it.message }
        }
    }

    fun isLiked(songId: String): Boolean = librarySummary?.likeIds?.contains(songId) == true

    fun isFavorite(songId: String): Boolean = librarySummary?.favoriteIds?.contains(songId) == true

    /** 点红心：先本地翻转（立即有反馈），失败再翻回来。 */
    fun toggle(kind: LibraryKind, songId: String) {
        if (!isAuthenticated) {
            lastError = "请先登录（我的 → 设备码登录）"
            return
        }
        val current = librarySummary ?: return
        val liked = when (kind) {
            LibraryKind.LIKE -> current.likeIds.contains(songId)
            LibraryKind.FAVORITE -> current.favoriteIds.contains(songId)
            LibraryKind.HISTORY -> return
        }
        librarySummary = current.toggled(kind, songId, !liked)
        scope.launch {
            val result = runCatching {
                if (liked) api.removeFromLibrary(kind, songId) else api.addToLibrary(kind, songId)
            }
            if (result.isFailure) {
                librarySummary = current
                lastError = result.exceptionOrNull()?.message
            } else {
                runCatching { api.librarySummary() }.onSuccess { librarySummary = it }
            }
        }
    }

    fun clearLibrary(kind: LibraryKind) {
        if (!isAuthenticated) return
        scope.launch {
            runCatching { api.clearLibrary(kind) }
                .onSuccess { refreshLibrary() }
                .onFailure { lastError = it.message }
        }
    }

    // ------------------------------------------------------------ 偏好

    fun setCacheEnabled(enabled: Boolean) {
        preferences.audioCacheEnabled = enabled
        player.setCacheEnabled(enabled)
    }

    fun setCacheLimitMb(megabytes: Int) {
        preferences.audioCacheLimitMb = megabytes
        player.setCacheLimitMb(megabytes)
    }

    fun setPlaybackMode(raw: String) {
        preferences.playbackMode = raw
        player.setMode(PlaybackMode.fromRaw(raw))
    }

    fun setIgnoreSystemReduceMotion(ignored: Boolean) {
        preferences.ignoreSystemReduceMotion = ignored
    }

    fun rememberSearch(keyword: String) {
        preferences.rememberSearch(keyword)
        recentSearches = preferences.recentSearches
    }

    fun clearSearches() {
        preferences.clearSearches()
        recentSearches = emptyList()
    }

    fun dismissError() {
        lastError = null
    }

    /** 后台线程跑一段挂起逻辑（页面里不方便拿 scope 时用）。 */
    fun launch(block: suspend () -> Unit) {
        scope.launch { withContext(Dispatchers.IO) { block() } }
    }
}

private fun LibrarySummary.toggled(kind: LibraryKind, songId: String, add: Boolean): LibrarySummary {
    fun Set<String>.plusOrMinus(): Set<String> = if (add) this + songId else this - songId
    return when (kind) {
        LibraryKind.LIKE -> copy(likeIds = likeIds.plusOrMinus())
        LibraryKind.FAVORITE -> copy(favoriteIds = favoriteIds.plusOrMinus())
        LibraryKind.HISTORY -> this
    }
}
