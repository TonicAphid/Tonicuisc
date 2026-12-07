package com.tonicuisc.app.playback

/**
 * 四种播放模式，与 iOS 端 `PlaybackMode`、Flutter 客户端 / 网页播放器保持一致。
 *
 * `symbol` 存的是 Material 图标名（Compose 的 `Icons.Filled.*` 语义名），
 * 这样 UI 层可以自己决定用哪个图标集，播放层不依赖 Compose。
 */
enum class PlaybackMode(
    /** 中文标题，用于菜单 / 提示。 */
    val title: String,
    /** Material 图标名。 */
    val symbol: String,
) {
    /** 顺序播放：放到底就停。 */
    SEQUENTIAL("顺序播放", "arrow_right_alt"),

    /** 列表循环。 */
    REPEAT_ALL("列表循环", "repeat"),

    /** 单曲循环。 */
    REPEAT_ONE("单曲循环", "repeat_one"),

    /** 随机播放：顺序随机后循环，保证一轮之内不重复。 */
    SHUFFLE("随机播放", "shuffle"),
    ;

    /** 按「顺序 → 列表循环 → 单曲循环 → 随机」轮换，对应播放器上那个循环按钮。 */
    fun cycle(): PlaybackMode = entries[(ordinal + 1) % entries.size]

    companion object {
        val DEFAULT = SEQUENTIAL

        /**
         * 从偏好里存的字符串还原。
         *
         * 偏好里存的是 `name`（如 `REPEAT_ALL`）；也接受中文标题，兼容手写配置。
         * 认不出来就退回顺序播放，不因为一个脏值把播放搞崩。
         */
        fun fromRaw(raw: String?): PlaybackMode {
            if (raw.isNullOrBlank()) return DEFAULT
            val trimmed = raw.trim()
            return entries.firstOrNull { it.name.equals(trimmed, ignoreCase = true) }
                ?: entries.firstOrNull { it.title == trimmed }
                ?: DEFAULT
        }
    }
}
