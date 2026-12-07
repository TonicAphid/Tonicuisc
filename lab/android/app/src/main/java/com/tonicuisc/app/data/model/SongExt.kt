package com.tonicuisc.app.data.model

/** 服务端后台把 QQ 封面查好之后，原地替换封面（值类型不可变，只能整只拷贝）。 */
fun Song.withCover(url: String?): Song =
    if (url.isNullOrBlank() || url == coverUrl) this else copy(coverUrl = url)
