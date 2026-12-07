package com.tonicuisc.app.data.net

import com.tonicuisc.app.data.model.AccountProfile
import com.tonicuisc.app.data.model.DeviceAuthResult
import com.tonicuisc.app.data.model.DeviceChallenge
import com.tonicuisc.app.data.model.DeviceChallengePayload
import com.tonicuisc.app.data.model.DeviceInfo
import com.tonicuisc.app.data.model.DeviceListPayload
import com.tonicuisc.app.data.model.EnhancedLyrics
import com.tonicuisc.app.data.model.LibraryKind
import com.tonicuisc.app.data.model.LibraryPage
import com.tonicuisc.app.data.model.LibrarySummary
import com.tonicuisc.app.data.model.LibrarySummaryPayload
import com.tonicuisc.app.data.model.ListenHeatmap
import com.tonicuisc.app.data.model.Playlist
import com.tonicuisc.app.data.model.PlaylistListPayload
import com.tonicuisc.app.data.model.RecommendPage
import com.tonicuisc.app.data.model.SearchPage
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject

/** App 发起设备码登录时提交给 `/api/device/start` 的内容。 */
data class DeviceHandshake(
    val userCode: String,
    val pollSecret: String,
    val name: String,
    /** 重新配对时带上本机已有设备 id，服务端会就地复用记录。 */
    val deviceId: String? = null,
)

/**
 * 后端 API 的类型化门面：所有裸路径只出现在这个文件里。
 *
 * 对标 iOS 的 `TonicAPI`：UI / 播放器 / 歌词都只调这里的方法。
 */
class TonicApi(baseUrl: String, apiKey: String? = null) {
    val client = ApiClient(baseUrl, apiKey)

    val baseUrl: String get() = client.baseUrl
    val apiKey: String? get() = client.apiKey

    // ------------------------------------------------------------ 搜索

    suspend fun search(keyword: String, offset: Int = 0, limit: Int? = null, refresh: Boolean = false): SearchPage {
        val query = mutableMapOf(
            "keyword" to keyword,
            "offset" to offset.toString(),
        )
        limit?.let { query["limit"] = it.toString() }
        if (refresh) query["refresh"] = "true"
        return client.get("/api/search", query)
    }

    /** 补齐 QQ 封面：返回 `id -> 封面地址`，没出现的 id 表示服务端还在查。 */
    suspend fun covers(ids: List<String>): Map<String, String> {
        if (ids.isEmpty()) return emptyMap()
        val body = buildJsonObject {
            put("ids", JsonArray(ids.map { JsonPrimitive(it) }))
        }.toString()
        val payload: JsonObject = client.post("/api/covers", body)
        return payload["covers"]?.let { element ->
            runCatching {
                client.json.decodeFromString<Map<String, String>>(element.toString())
            }.getOrDefault(emptyMap())
        } ?: emptyMap()
    }

    // ------------------------------------------------------------ 播放

    suspend fun playbackSource(songId: String): PlaybackSource =
        client.get("/api/url/$songId")

    /** 服务端中转地址（必须带 relay=1，否则会 302 回已经播不了的音源 CDN）。 */
    fun streamUrl(songId: String): String = client.url("/api/stream/$songId", mapOf("relay" to "1"))

    /** 服务端缓存地址；命中时直接播，支持 Range 拖动。 */
    fun cachedStreamUrl(songId: String): String = client.url("/api/cache/$songId")

    suspend fun isServerCached(songId: String): Boolean =
        client.headStatus("/api/cache/$songId") == 200

    /** 让服务端顺手存一份；任何状态码都不影响播放。 */
    suspend fun warmServerCache(songId: String) {
        runCatching { client.postText("/api/cache/$songId") }
    }

    /** 增强歌词（逐字 + 翻译 + 罗马音）；`ready == false` 表示服务端还在抓。 */
    suspend fun lyrics(songId: String): EnhancedLyrics =
        client.get("/api/lyric/$songId", mapOf("format" to "enhanced"))

    /** 上报收听秒数；失败就算了，不打扰用户。 */
    suspend fun reportListen(songId: String, seconds: Int) {
        if (seconds <= 0) return
        val body = buildJsonObject {
            put("song_id", JsonPrimitive(songId))
            put("seconds", JsonPrimitive(seconds.coerceAtMost(6 * 3600)))
        }.toString()
        runCatching { client.postText("/api/listen", body) }
    }

    // ------------------------------------------------------------ 个人列表

    suspend fun librarySummary(): LibrarySummary {
        val payload: LibrarySummaryPayload = client.get("/api/library/summary")
        return LibrarySummary(
            counts = payload.counts,
            likeIds = payload.likeIds.toSet(),
            favoriteIds = payload.favoriteIds.toSet(),
        )
    }

    suspend fun libraryItems(kind: LibraryKind, limit: Int = 200): LibraryPage =
        client.get(
            "/api/library/${kind.rawValue}",
            mapOf("limit" to limit.toString()),
        )

    suspend fun addToLibrary(kind: LibraryKind, songId: String) {
        val body = buildJsonObject { put("song_id", JsonPrimitive(songId)) }.toString()
        client.postText("/api/library/${kind.rawValue}", body)
    }

    suspend fun removeFromLibrary(kind: LibraryKind, songId: String) {
        client.deleteText("/api/library/${kind.rawValue}/$songId")
    }

    suspend fun clearLibrary(kind: LibraryKind) {
        client.deleteText("/api/library/${kind.rawValue}")
    }

    // ------------------------------------------------------------ 歌单

    suspend fun myPlaylists(): List<Playlist> {
        val payload: PlaylistListPayload = client.get("/api/playlists")
        return payload.items
    }

    suspend fun playlist(id: String, withItems: Boolean = true): Playlist =
        client.get("/api/playlists/$id", mapOf("with_items" to withItems.toString()))

    suspend fun createPlaylist(name: String, description: String = "", isPublic: Boolean = false): Playlist {
        val body = buildJsonObject {
            put("name", JsonPrimitive(name))
            put("description", JsonPrimitive(description))
            put("public", JsonPrimitive(isPublic))
        }.toString()
        return client.post("/api/playlists", body)
    }

    /** 往歌单里加一首歌（服务端会从自己的库里取快照，不信客户端传的内容）。 */
    suspend fun addPlaylistItem(playlistId: String, songId: String): Playlist {
        val body = buildJsonObject { put("song_id", JsonPrimitive(songId)) }.toString()
        return client.post("/api/playlists/$playlistId/items", body)
    }

    suspend fun removePlaylistItem(playlistId: String, songId: String) {
        client.deleteText("/api/playlists/$playlistId/items/$songId")
    }

    suspend fun deletePlaylist(playlistId: String) {
        client.deleteText("/api/playlists/$playlistId")
    }

    // ------------------------------------------------------------ 推荐与统计

    /** 推荐：服务端按全局收听热度随机打散，不需要登录。 */
    suspend fun recommendations(limit: Int = 30, seed: Int? = null): RecommendPage {
        val query = mutableMapOf("limit" to limit.toString())
        seed?.let { query["seed"] = it.toString() }
        return client.get("/api/recommend", query)
    }

    suspend fun listenHeatmap(days: Int = 200): ListenHeatmap =
        client.get("/api/stats/heatmap", mapOf("days" to days.toString()))

    // ------------------------------------------------------------ 账户与设备

    suspend fun profile(): AccountProfile = client.get("/api/me")

    suspend fun devices(): List<DeviceInfo> {
        val payload: DeviceListPayload = client.get("/api/devices")
        return payload.items
    }

    suspend fun revokeDevice(deviceId: String) {
        client.deleteText("/api/devices/$deviceId")
    }

    // ------------------------------------------------------------ 设备码登录

    suspend fun startDeviceHandshake(handshake: DeviceHandshake): DeviceChallenge {
        val body = buildJsonObject {
            put("user_code", JsonPrimitive(handshake.userCode))
            put("poll_secret", JsonPrimitive(handshake.pollSecret))
            put("name", JsonPrimitive(handshake.name))
            put("device_id", JsonPrimitive(handshake.deviceId ?: ""))
        }.toString()
        val payload: DeviceChallengePayload = client.post("/api/device/start", body)
        return DeviceChallenge(
            userCode = payload.userCode,
            pollSecret = handshake.pollSecret,
            expiresIn = payload.expiresIn,
            loginPath = payload.loginPath,
        )
    }

    suspend fun pollDevice(challenge: DeviceChallenge): DeviceAuthResult {
        val body = buildJsonObject {
            put("user_code", JsonPrimitive(challenge.userCode))
            put("poll_secret", JsonPrimitive(challenge.pollSecret))
        }.toString()
        return client.post("/api/device/status", body)
    }

    // ------------------------------------------------------------ 健康检查

    /** 地址填得对不对，一次 GET 就知道。 */
    suspend fun ping(): Boolean = runCatching { client.getText("/api/health") }.isSuccess
}
