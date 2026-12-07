package com.tonicuisc.app.data.store

import android.content.Context
import com.tonicuisc.app.data.store.ServerAddress.DEFAULT

/**
 * 本地偏好（对标 iOS `Preferences` + `PreferencesStorage`）。
 *
 * 用普通 SharedPreferences：这里全是非敏感项（地址、播放模式、缓存设置、动效覆盖开关）。
 * 设备凭证在 [CredentialStore] 里单独加密存。
 */
class PreferencesStore(context: Context) {
    private val prefs = context.getSharedPreferences("tonic.preferences", Context.MODE_PRIVATE)

    var serverAddress: String
        get() = prefs.getString(KEY_SERVER, null) ?: DEFAULT
        set(value) = prefs.edit().putString(KEY_SERVER, value).apply()

    var playbackMode: String
        get() = prefs.getString(KEY_MODE, null) ?: "SEQUENTIAL"
        set(value) = prefs.edit().putString(KEY_MODE, value).apply()

    var recentSearches: List<String>
        get() = prefs.getString(KEY_SEARCHES, null)?.split('\u0001')?.filter { it.isNotBlank() } ?: emptyList()
        set(value) = prefs.edit().putString(KEY_SEARCHES, value.joinToString("\u0001")).apply()

    var audioCacheEnabled: Boolean
        get() = prefs.getBoolean(KEY_CACHE_ON, true)
        set(value) = prefs.edit().putBoolean(KEY_CACHE_ON, value).apply()

    var audioCacheLimitMb: Int
        get() = prefs.getInt(KEY_CACHE_LIMIT, 512)
        set(value) = prefs.edit().putInt(KEY_CACHE_LIMIT, value).apply()

    /** App 内「忽略系统减弱动态效果」开关（默认开，和 iOS 一样）。 */
    var ignoreSystemReduceMotion: Boolean
        get() = prefs.getBoolean(KEY_IGNORE_REDUCE_MOTION, true)
        set(value) = prefs.edit().putBoolean(KEY_IGNORE_REDUCE_MOTION, value).apply()

    /** 最近搜索：去重、限长 10，和 iOS `Preferences.remember` 一致。 */
    fun rememberSearch(keyword: String) {
        val trimmed = keyword.trim()
        if (trimmed.isEmpty()) return
        val next = (listOf(trimmed) + recentSearches.filter { !it.equals(trimmed, ignoreCase = true) }).take(MAX_SEARCHES)
        recentSearches = next
    }

    fun clearSearches() {
        recentSearches = emptyList()
    }

    private companion object {
        const val KEY_SERVER = "serverAddress"
        const val KEY_MODE = "playbackMode"
        const val KEY_SEARCHES = "recentSearches"
        const val KEY_CACHE_ON = "cacheEnabled"
        const val KEY_CACHE_LIMIT = "cacheLimitMb"
        const val KEY_IGNORE_REDUCE_MOTION = "ignoreSystemReduceMotion"
        const val MAX_SEARCHES = 10
    }
}
