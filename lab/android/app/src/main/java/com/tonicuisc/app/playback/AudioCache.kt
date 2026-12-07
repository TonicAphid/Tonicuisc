package com.tonicuisc.app.playback

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.util.concurrent.TimeUnit

/**
 * 本机音频缓存（整首下载 + LRU 淘汰）。
 *
 * 和 iOS 版的取舍一致：缓存只是「下一首之前先存一份」，播放走 ExoPlayer 自己的网络数据源，
 * 两者互不干扰——缓存写失败绝不会把正在播放的歌带崩。命中本机文件时播放器直接放文件，
 * 弱网 / 断网 / 来回拖进度都稳。
 *
 * 文件按 `songId + ext` 定位；songId 来自服务端 / 音源、不可信任，所以文件名要洗一遍。
 */
class AudioCache(
    private val directory: File,
    limitBytes: Long = DEFAULT_LIMIT_BYTES,
) {
    constructor(context: Context, limitBytes: Long = DEFAULT_LIMIT_BYTES) :
        this(File(context.applicationContext.cacheDir, DIRECTORY_NAME), limitBytes)

    /** 所有可变文件操作都在这把锁下做：命中检查、落盘、淘汰、统计。 */
    private val lock = Any()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var maxBytes: Long = limitBytes.coerceAtLeast(0L)

    /** 正在下载的歌，避免同一首被并发拉两遍（播放预取 + 主动缓存会撞车）。 */
    private val running = mutableSetOf<String>()

    private val client: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        // 整首 flac 在弱网下要拉很久，但也不能无限挂着
        .callTimeout(10, TimeUnit.MINUTES)
        .retryOnConnectionFailure(true)
        .build()

    init {
        // 系统在存储紧张时会清 Caches，目录可能已经没了：每次写入前还会再建一次。
        directory.mkdirs()
    }

    // ---------------------------------------------------------------- 查询

    /**
     * 命中就返回本地文件。
     *
     * 音源常见的扩展名都试一遍：存的时候用的是「当时拿到的地址 / Content-Type」，
     * 下次播放时 `Song.ext` 未必一样（有时为空）。
     * 顺手刷一下 mtime，淘汰时按「最久没用过」先删。
     */
    fun cachedFile(songId: String, ext: String): File? {
        if (songId.isBlank()) return null
        return synchronized(lock) { findCached(songId, ext) }
    }

    fun statsText(stats: Pair<Int, Long> = 0 to 0L): String {
        val (count, bytes) = stats
        val megabytes = bytes / 1024.0 / 1024.0
        val size = if (megabytes >= 100) {
            String.format("%.0f MB", megabytes)
        } else {
            String.format("%.1f MB", megabytes)
        }
        return "$count 首 · $size"
    }

    // ---------------------------------------------------------------- 写 / 删

    /**
     * 把整首下载到缓存。
     *
     * [headers] 是音源要求的请求头（Referer / UA 等）。已经存过就直接返回已有文件；
     * 同一首并发下载时后来的那个直接放弃（返回 null）。
     *
     * @return 缓存里的文件；失败返回 null。播放层只把它当「尽力而为」。
     */
    suspend fun download(
        url: String,
        headers: Map<String, String>,
        songId: String,
        ext: String,
    ): File? = withContext(Dispatchers.IO) {
        if (url.isBlank() || songId.isBlank()) return@withContext null
        cachedFile(songId, ext)?.let { return@withContext it }
        if (!beginDownload(songId)) return@withContext null
        try {
            performDownload(url, headers, songId, ext)
        } finally {
            endDownload(songId)
        }
    }

    /** 删掉这首歌在所有扩展名下的文件（本机文件损坏时播放器会调）。 */
    suspend fun remove(songId: String) {
        if (songId.isBlank()) return
        withContext(Dispatchers.IO) {
            synchronized(lock) {
                candidateExtensions("").forEach { ext ->
                    fileFor(songId, ext).delete()
                }
                // 顺手清掉同一首可能残留的临时文件（下载中途被杀 / 切歌）
                val partPrefix = "$TEMP_PREFIX${stableHash(songId)}-"
                directory.listFiles()?.forEach { file ->
                    if (file.isFile && file.name.startsWith(partPrefix)) file.delete()
                }
            }
        }
    }

    /** 清空缓存（设置页的「清除缓存」）。 */
    suspend fun clear() {
        withContext(Dispatchers.IO) {
            synchronized(lock) {
                directory.listFiles()?.forEach { it.delete() }
            }
        }
    }

    /** 返回 (文件数, 字节数)。 */
    suspend fun stats(): Pair<Int, Long> = withContext(Dispatchers.IO) {
        synchronized(lock) {
            val files = audioFiles()
            files.size to files.sumOf { it.length() }
        }
    }

    /**
     * 设置上限（字节；0 表示不限制，和 iOS 一致）。立刻按 LRU 淘汰一次。
     * 淘汰要扫盘，放到后台做，不阻塞调用方（设置页 / 启动时）。
     */
    fun setLimitBytes(bytes: Long) {
        maxBytes = bytes.coerceAtLeast(0L)
        scope.launch {
            synchronized(lock) { evictIfNeededLocked() }
        }
    }

    // ---------------------------------------------------------------- 内部

    private fun findCached(songId: String, ext: String): File? {
        for (candidate in candidateExtensions(ext)) {
            val file = fileFor(songId, candidate)
            if (!file.isFile) continue
            // 空文件 / 半截文件不能算命中：否则「命中」却放不出声，只能用户手动清缓存
            if (file.length() <= MIN_FILE_BYTES) {
                file.delete()
                continue
            }
            file.setLastModified(System.currentTimeMillis())
            return file
        }
        return null
    }

    private fun performDownload(
        url: String,
        headers: Map<String, String>,
        songId: String,
        ext: String,
    ): File? {
        var temp: File? = null
        return try {
            val builder = Request.Builder().url(url)
            headers.forEach { (key, value) -> builder.header(key, value) }
            client.newCall(builder.get().build()).execute().use { response ->
                if (!response.isSuccessful) return null
                val body = response.body ?: return null

                directory.mkdirs()
                // 临时文件名带上 songId 的稳定哈希，歌曲级的 remove() 能一并清掉
                val part = File.createTempFile("$TEMP_PREFIX${stableHash(songId)}-", ".$PART_EXTENSION", directory)
                temp = part
                body.byteStream().use { input ->
                    part.outputStream().use { output -> input.copyTo(output) }
                }

                val mime = response.header("Content-Type")?.substringBefore(';')?.trim()?.lowercase()
                // 响应带压缩编码时 Content-Length 对不上解压后的大小，这种情况不比
                val declared = if (response.header("Content-Encoding") == null) body.contentLength() else -1L
                commitLocked(part, songId, resolveExtension(ext, url), mime, declared)
            }
        } catch (_: Exception) {
            // 缓存失败不影响播放，静默丢掉
            null
        } finally {
            // 没被 commit 收走的临时文件一律清掉
            temp?.takeIf { it.exists() }?.delete()
        }
    }

    /**
     * 把下载好的临时文件校验后收进缓存。返回落盘后的文件，失败返回 null。
     *
     * 校验清单（对应 iOS `AudioCache.commit`）：
     * - Content-Type 明显不是音频（html / json）就别存——音源 200 返回错误页很常见；
     * - 文件开头是 `<` / `{` 的也当错误页处理；
     * - 声明的长度和实际不符 = 连接中途被掐断，存下来以后永远是半截歌；
     * - 太小的文件（< 64KB）直接扔。
     */
    private fun commitLocked(
        temp: File,
        songId: String,
        fallbackExt: String,
        mime: String?,
        expectedLength: Long,
    ): File? {
        synchronized(lock) {
            if (findCached(songId, fallbackExt) != null) {
                temp.delete()
                return null
            }
            if (mime != null && isNonAudio(mime)) {
                temp.delete()
                return null
            }
            if (looksLikeTextPayload(temp)) {
                temp.delete()
                return null
            }
            val received = temp.length()
            if (expectedLength > 0 && received != expectedLength) {
                temp.delete()
                return null
            }
            if (received <= MIN_FILE_BYTES) {
                temp.delete()
                return null
            }

            // 以响应里的 Content-Type 为准：服务端缓存地址（`/api/cache/{id}`）没有扩展名，
            // 只看 Song.ext 会把 flac 存成 .mp3。
            val resolvedExt = extFromMime(mime)
                ?: fallbackExt.takeIf { KNOWN_EXTENSIONS.contains(it.lowercase()) }?.lowercase()
                ?: DEFAULT_EXTENSION
            val target = fileFor(songId, resolvedExt)

            return try {
                directory.mkdirs()
                if (target.exists()) target.delete()
                if (!temp.renameTo(target)) {
                    temp.copyTo(target, overwrite = true)
                    temp.delete()
                }
                evictIfNeededLocked()
                target
            } catch (_: Exception) {
                temp.delete()
                null
            }
        }
    }

    private fun beginDownload(songId: String): Boolean = synchronized(lock) {
        running.add(songId)
    }

    private fun endDownload(songId: String) {
        synchronized(lock) { running.remove(songId) }
    }

    /** 按最后修改时间（= 最近使用时间）淘汰到配额以内。调用方需持有 [lock]。 */
    private fun evictIfNeededLocked() {
        val limit = maxBytes
        if (limit <= 0L) return // 0 = 不限制
        val files = audioFiles()
        var total = files.sumOf { it.length() }
        if (total <= limit) return
        files.sortedBy { it.lastModified() }.forEach { file ->
            if (total > limit) {
                val length = file.length()
                if (file.delete()) total -= length
            }
        }
    }

    private fun audioFiles(): List<File> =
        directory.listFiles()
            ?.filter { it.isFile && it.extension != PART_EXTENSION }
            ?: emptyList()

    /** 查缓存时要尝试的扩展名：先给定，再常见格式，最后无扩展名的旧文件。 */
    private fun candidateExtensions(ext: String): List<String> {
        val result = LinkedHashSet<String>()
        val normalized = ext.trim().lowercase().removePrefix(".")
        if (normalized.isNotEmpty()) result.add(normalized)
        result.addAll(KNOWN_EXTENSIONS)
        result.add("")
        return result.toList()
    }

    private fun fileFor(songId: String, ext: String): File {
        val safeExt = sanitizeExtension(ext)
        val name = if (safeExt.isEmpty()) safeName(songId) else "${safeName(songId)}.$safeExt"
        return File(directory, name)
    }

    /** 扩展名也只留字母数字：它来自服务端字段，`../` 之类不能带进文件名。 */
    private fun sanitizeExtension(ext: String): String =
        ext.trim().lowercase().removePrefix(".")
            .filter { it.isLetterOrDigit() }
            .take(MAX_EXTENSION_LENGTH)

    /**
     * songId 形如 `kuwo:1234`，冒号在文件系统里不安全，统一换成下划线。
     *
     * id 来自服务端 / 音源，不能信任：
     * - 其它非常规字符也换成下划线，但会让不同 id 撞名，所以这种情况追加 id 的稳定哈希；
     * - `.` 开头（`.`、`..`、隐藏文件）一律加 `_` 前缀，杜绝指向上级目录。
     */
    private fun safeName(songId: String): String {
        val colonFixed = songId.replace(':', '_')
        val sanitized = buildString {
            colonFixed.forEach { char ->
                append(
                    if (char.isLetterOrDigit() || char == '-' || char == '_' || char == '.') char else '_'
                )
            }
        }
        var safe = sanitized
        if (safe != colonFixed) safe += "-" + stableHash(songId)
        if (safe.isEmpty() || safe.startsWith(".")) safe = "_$safe"
        return safe
    }

    private fun looksLikeTextPayload(file: File): Boolean = try {
        file.inputStream().use { stream ->
            val first = stream.read()
            first == 0x3C || first == 0x7B
        }
    } catch (_: Exception) {
        true
    }

    /** 存盘用哪种扩展名：优先接口给的，其次看地址本身的结尾，都不认识就按 mp3。 */
    private fun resolveExtension(ext: String, url: String): String {
        val given = sanitizeExtension(ext)
        if (KNOWN_EXTENSIONS.contains(given)) return given
        val fromPath = sanitizeExtension(url.substringBefore('?').substringAfterLast('.', ""))
        if (KNOWN_EXTENSIONS.contains(fromPath)) return fromPath
        return DEFAULT_EXTENSION
    }

    companion object {
        /** 默认 512 MB，和 iOS / 设置页选项一致。 */
        const val DEFAULT_LIMIT_BYTES: Long = 512L * 1024 * 1024

        private const val DIRECTORY_NAME = "audio"
        private const val TEMP_PREFIX = "dl-"
        private const val PART_EXTENSION = "part"
        private const val DEFAULT_EXTENSION = "mp3"
        private const val MAX_EXTENSION_LENGTH = 5

        /** 小于这个大小的文件不认为完整（音源唱片头都可能比它大）。 */
        private const val MIN_FILE_BYTES = 64L * 1024

        val KNOWN_EXTENSIONS = listOf("mp3", "m4a", "flac", "aac", "wav", "ogg")

        private fun isNonAudio(mime: String): Boolean {
            val lower = mime.lowercase()
            return lower.startsWith("text/") ||
                lower.startsWith("image/") ||
                lower == "application/json" ||
                lower == "application/xml" ||
                lower == "application/xhtml+xml"
        }

        private fun extFromMime(mime: String?): String? = when (mime?.lowercase()) {
            "audio/mpeg", "audio/mp3" -> "mp3"
            "audio/mp4", "audio/m4a", "audio/x-m4a" -> "m4a"
            "audio/flac", "audio/x-flac" -> "flac"
            "audio/aac", "audio/x-aac", "audio/aacp" -> "aac"
            "audio/wav", "audio/x-wav" -> "wav"
            "audio/ogg" -> "ogg"
            else -> null
        }

        /** FNV-1a 64 位，十六进制。`String.hashCode()` 虽然稳定但不保证跨平台，这里自己算。 */
        private fun stableHash(text: String): String {
            var hash = -0x340d631b7bdddcdbL // 0xcbf29ce484222325
            text.encodeToByteArray().forEach { byte ->
                hash = hash xor (byte.toLong() and 0xFF)
                hash *= 0x100000001b3L
            }
            return hash.toULong().toString(radix = 16)
        }
    }
}
