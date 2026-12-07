package com.tonicuisc.app.data.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * 后端 API 返回的领域模型。
 *
 * 字段与 iOS 端 TonicCore/Models 一一对应：iOS 的 `CodingKeys` 就是这里的 `@SerialName`。
 * 服务端偶尔会把数字写成字符串、或者把布尔写成 0/1，所以所有字段都给了默认值，
 * 解析时用 `Json { ignoreUnknownKeys = true; coerceInputValues = true }` 兜底。
 */

@Serializable
data class Song(
    val id: String = "",
    val source: String = "",
    @SerialName("source_label") val sourceLabel: String = "",
    @SerialName("root_source") val rootSource: String = "",
    val name: String = "",
    val singers: String = "",
    val album: String = "",
    val ext: String = "",
    val duration: String = "",
    @SerialName("duration_s") val durationSeconds: Int = 0,
    @SerialName("file_size") val fileSize: String = "",
    @SerialName("cover_url") val coverUrl: String? = null,
    @SerialName("has_lyric") val hasLyric: Boolean = false,
) {
    /** 副标题：`歌手 · 专辑 · 时长`，空字段自动跳过（和 iOS `subtitle` 一致）。 */
    val subtitle: String
        get() = listOf(singers, album, duration).filter { it.isNotEmpty() }.joinToString(" · ")

    val artistLine: String
        get() = listOf(singers, album).filter { it.isNotEmpty() }.joinToString(" · ")

    /** 播放/通知里显示的名字：`歌名 - 歌手`。 */
    val displayTitle: String
        get() = if (singers.isEmpty()) name else "$name - $singers"
}

@Serializable
data class SearchPage(
    val keyword: String = "",
    val total: Int = 0,
    val offset: Int = 0,
    @SerialName("has_more") val hasMore: Boolean = false,
    val elapsed: Double = 0.0,
    val items: List<Song> = emptyList(),
)

@Serializable
data class RecommendPage(
    val items: List<Song> = emptyList(),
    val source: String = "",
    val pool: Int = 0,
)

@Serializable
data class LibraryCounts(
    val like: Int = 0,
    val favorite: Int = 0,
    val history: Int = 0,
)

@Serializable
data class LibrarySummaryPayload(
    val counts: LibraryCounts = LibraryCounts(),
    @SerialName("like_ids") val likeIds: List<String> = emptyList(),
    @SerialName("favorite_ids") val favoriteIds: List<String> = emptyList(),
)

/** 个人列表摘要：数量 + 喜欢/收藏的歌曲 id 集合（列表页画红心用）。 */
data class LibrarySummary(
    val counts: LibraryCounts = LibraryCounts(),
    val likeIds: Set<String> = emptySet(),
    val favoriteIds: Set<String> = emptySet(),
)

enum class LibraryKind(val rawValue: String, val title: String) {
    LIKE("like", "喜欢"),
    FAVORITE("favorite", "收藏"),
    HISTORY("history", "最近"),
}

@Serializable
data class LibraryPage(
    val kind: String = "",
    val total: Int = 0,
    val items: List<Song> = emptyList(),
)

@Serializable
data class Playlist(
    val id: String = "",
    val name: String = "",
    val description: String = "",
    val owner: String = "",
    @SerialName("public") val isPublic: Boolean = false,
    @SerialName("mine") val isMine: Boolean = false,
    val count: Int = 0,
    /** Unix 时间戳（秒，浮点），服务端存的是 `time.time()`。 */
    @SerialName("created_at") val createdAt: Double? = null,
    @SerialName("updated_at") val updatedAt: Double? = null,
    val items: List<Song> = emptyList(),
)

@Serializable
data class PlaylistListPayload(
    val total: Int = 0,
    val items: List<Playlist> = emptyList(),
)

@Serializable
data class AccountProfile(
    @SerialName("device_id") val deviceId: String? = null,
    @SerialName("device_name") val deviceName: String? = null,
    val username: String? = null,
    @SerialName("user_id") val userId: String? = null,
    /** Unix 时间戳（秒，浮点）——服务端存的是 `time.time()`，不是 ISO 字符串。 */
    @SerialName("created_at") val createdAt: Double? = null,
    @SerialName("last_seen") val lastSeen: Double? = null,
)

@Serializable
data class DeviceInfo(
    val id: String = "",
    val name: String = "",
    val username: String? = null,
    /** Unix 时间戳（秒，浮点），和 iOS 的 `tonicDate` 一样兼容数字形式。 */
    @SerialName("created_at") val createdAt: Double? = null,
    @SerialName("last_seen") val lastSeen: Double? = null,
    val revoked: Boolean = false,
    val current: Boolean = false,
    val blocked: Boolean = false,
)

@Serializable
data class DeviceListPayload(
    val total: Int = 0,
    val items: List<DeviceInfo> = emptyList(),
)

@Serializable
data class ListenHeatmapDay(
    val date: String = "",
    val seconds: Int = 0,
)

@Serializable
data class ListenHeatmap(
    val days: Int = 0,
    @SerialName("total_seconds") val totalSeconds: Int = 0,
    @SerialName("peak_seconds") val peakSeconds: Int = 0,
    @SerialName("streak_days") val streakDays: Int = 0,
    val items: List<ListenHeatmapDay> = emptyList(),
)

// ---------------------------------------------------------------- 设备码登录

enum class DeviceFlowStatus {
    PENDING, APPROVED, DENIED, EXPIRED, CLAIMED, UNKNOWN;

    companion object {
        fun from(raw: String): DeviceFlowStatus = when (raw.lowercase()) {
            "pending" -> PENDING
            "approved" -> APPROVED
            "denied" -> DENIED
            "expired" -> EXPIRED
            "claimed" -> CLAIMED
            else -> UNKNOWN
        }
    }
}

/** `/api/device/status` 的返回。`apiKey` 只在 approved 那一次给，且只给一次。 */
@Serializable
data class DeviceAuthResult(
    val status: String = "",
    @SerialName("api_key") val apiKey: String? = null,
    @SerialName("device_id") val deviceId: String? = null,
    val username: String? = null,
)

/** `/api/device/start` 的原始返回。 */
@Serializable
data class DeviceChallengePayload(
    @SerialName("user_code") val userCode: String = "",
    @SerialName("expires_in") val expiresIn: Int = 0,
    @SerialName("login_path") val loginPath: String = "/login",
)

/** App 手里的设备码状态：给用户看的码 + 轮询密钥 + 有效期。 */
data class DeviceChallenge(
    val userCode: String,
    val pollSecret: String,
    val expiresIn: Int,
    val loginPath: String = "/login",
) {
    val displayCode: String get() = userCode.replace("-", " ")

    fun loginUrl(baseUrl: String): String =
        baseUrl.trimEnd('/') + "/" + loginPath.trimStart('/')
}

/** 落盘的凭证（Android 放 EncryptedSharedPreferences，对标 iOS 的 Keychain）。 */
data class DeviceCredentials(
    val apiKey: String,
    val deviceId: String,
    val username: String?,
)

// ---------------------------------------------------------------- 歌词

@Serializable
data class LyricWord(
    @SerialName("s") val startMs: Int = 0,
    @SerialName("e") val endMs: Int = 0,
    @SerialName("t") val text: String = "",
    @SerialName("r") val roman: String = "",
) {
    val startTime: Double get() = startMs / 1000.0
    val endTime: Double get() = endMs / 1000.0
}

@Serializable
data class LyricLine(
    val start: Int = 0,
    val end: Int = 0,
    val text: String = "",
    val words: List<LyricWord> = emptyList(),
    val translation: String = "",
    val roman: String = "",
) {
    val startTime: Double get() = start / 1000.0
    val endTime: Double get() = end / 1000.0
}

@Serializable
data class EnhancedLyrics(
    val format: String = "enhanced",
    val ready: Boolean = false,
    val provider: String = "",
    @SerialName("offset_ms") val offsetMs: Int = 0,
    val lines: List<LyricLine> = emptyList(),
) {
    val offsetSeconds: Double get() = offsetMs / 1000.0
}
