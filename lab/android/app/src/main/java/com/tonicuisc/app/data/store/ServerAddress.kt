package com.tonicuisc.app.data.store

import java.net.URI

/**
 * 服务器地址规范化（对标 iOS `ServerAddress`）。
 *
 * 用户会输入 `192.168.1.10:8000`、`http://nas:8000/`、甚至带路径的 `https://example.com/tonic`；
 * 这里统一成 `scheme://host[:port][/path]`，非法返回 null 让 UI 报错。
 */
object ServerAddress {
    const val DEFAULT: String = "http://127.0.0.1:8000"

    fun normalize(raw: String): String? {
        var text = raw.trim()
        if (text.isEmpty() || text.contains(" ")) return null

        val lowered = text.lowercase()
        if (!lowered.startsWith("http://") && !lowered.startsWith("https://")) {
            // 局域网 / 本机默认 http（自建服务最常见），公网域名默认 https，
            // 避免 API Key 在公网上明文传输。
            text = (if (isLocalHost(hostPart(text))) "http://" else "https://") + text
        }

        return runCatching {
            val uri = URI(text)
            val host = uri.host ?: return null
            if (host.isEmpty()) return null
            val scheme = uri.scheme?.lowercase() ?: "https"
            if (scheme != "http" && scheme != "https") return null
            val port = if (uri.port > 0) ":${uri.port}" else ""
            val path = uri.path.orEmpty().trimEnd('/')
            "$scheme://$host$port$path"
        }.getOrNull()
    }

    /** 给用户看的形式：去掉协议头。 */
    fun display(url: String): String {
        var text = url
        if (text.lowercase().startsWith("http://")) text = text.substring(7) else
            if (text.lowercase().startsWith("https://")) text = text.substring(8)
        return text.trimEnd('/')
    }

    private fun hostPart(text: String): String {
        var host = text
        val cut = host.indexOfAny(charArrayOf('/', '?', '#'))
        if (cut >= 0) host = host.substring(0, cut)
        if (host.startsWith("[")) {
            val close = host.indexOf(']')
            return if (close >= 0) host.substring(1, close) else host
        }
        val colon = host.indexOf(':')
        if (colon >= 0) host = host.substring(0, colon)
        return host.lowercase()
    }

    /** 本机 / 局域网主机：localhost、`.local`、无点的主机名、私有 IPv4、IPv6 回环 / ULA / 链路本地。 */
    fun isLocalHost(host: String): Boolean {
        if (host == "localhost" || host.endsWith(".local") || host.endsWith(".lan")) return true
        if (host.contains(":")) {
            return host == "::1" || host.startsWith("fc") || host.startsWith("fd") || host.startsWith("fe80")
        }
        val parts = host.split(".")
        if (parts.size == 4 && parts.all { it.toIntOrNull() != null }) {
            val a = parts[0].toInt()
            val b = parts[1].toInt()
            return a == 10 || a == 127 || (a == 192 && b == 168) ||
                (a == 172 && b in 16..31) || (a == 169 && b == 254)
        }
        return !host.contains(".")
    }
}
