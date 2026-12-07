package com.tonicuisc.app.data.net

import kotlinx.serialization.Serializable

/**
 * 一个可以直接播的地址（对标 iOS `PlaybackSource`）。
 *
 * 直链来自音源 CDN，很多都要带 `Referer` / `Cookie`——`headers` 就是给播放器用的。
 * 服务端只会给 http(s) 地址；这里保留默认值是为了容错（字段缺失时退化成空地址，
 * 播放器会走下一级来源）。
 */
@Serializable
data class PlaybackSource(
    val url: String = "",
    val headers: Map<String, String> = emptyMap(),
    val ext: String = "",
)
