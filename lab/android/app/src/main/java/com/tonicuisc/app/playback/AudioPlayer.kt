package com.tonicuisc.app.playback

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import com.tonicuisc.app.data.model.Song
import com.tonicuisc.app.data.net.TonicApi
import com.tonicuisc.app.data.store.CredentialStore
import com.tonicuisc.app.data.store.PreferencesStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap

/**
 * 播放器对外暴露的完整快照。
 *
 * 用 `data class` 而不是一堆分散的 `StateFlow`：UI 一次重组成型，不会出现
 * 「标题已经是新歌、进度还是旧歌」这种中间态。
 */
data class PlaybackState(
    val current: Song? = null,
    val isPlaying: Boolean = false,
    val isPreparing: Boolean = false,
    val elapsedMs: Long = 0L,
    val durationMs: Long = 0L,
    val bufferedMs: Long = 0L,
    val mode: PlaybackMode = PlaybackMode.DEFAULT,
    /** 按实际播放顺序排列的队列（随机模式下就是打乱后的顺序）。 */
    val queue: List<Song> = emptyList(),
    val error: String? = null,
) {
    /** 播放进度 0..1。 */
    val progress: Float
        get() = if (durationMs <= 0L) 0f else (elapsedMs.toFloat() / durationMs).coerceIn(0f, 1f)

    /** 缓冲进度 0..1（播放器进度条上的灰条）。 */
    val bufferedProgress: Float
        get() = if (durationMs <= 0L) 0f else (bufferedMs.toFloat() / durationMs).coerceIn(0f, 1f)
}

/**
 * 播放层门面：进程内单例，不跟 Activity / ViewModel 生命周期走。
 *
 * 职责边界：
 * - 只负责「拿到地址 → 出声 → 把进度播报出去」；
 * - 队列顺序 / 模式全部交给 [PlaybackQueue]（纯逻辑，可单测）；
 * - 音频焦点、通知栏、锁屏、耳机按钮由 media3 的 [androidx.media3.session.MediaSession] 处理，
 *   由 [PlaybackService] 持有同一个 ExoPlayer。
 *
 * 播放地址按产品要求依次回退：本机缓存 → 服务端缓存（先 HEAD）→ 音源直链 → 服务端中转。
 * 任何一级失败/放不出来都会自动退到下一级，全部失败才进入 [PlaybackState.error]。
 *
 * 线程约定：所有公开方法都应在主线程调用（ExoPlayer 的要求）；内部网络/文件操作会切到 IO。
 */
class AudioPlayer private constructor(private val appContext: Context) {

    companion object {
        private const val TAG = "AudioPlayer"
        private const val USER_AGENT = "Tonicuisc-Android/1.0"
        private const val TICK_MS = 250L

        /** 两次取样之间超过这个差值就认为发生了 seek / 切歌，不计入收听时长。 */
        private const val MAX_TICK_DELTA_MS = 2_000L

        /** 播放中每 20 秒补报一次收听时长（和 iOS 一致，服务端限速 60 次/分钟）。 */
        private const val LISTEN_REPORT_INTERVAL_MS = 20_000L

        /** 太短的片段不值得上报（切歌/暂停瞬间的零头）。 */
        private const val LISTEN_MIN_SECONDS = 5

        /** 单次上报上限 6 小时，防止长时间挂机把统计撑爆。 */
        private const val LISTEN_MAX_SECONDS = 6 * 3600

        /** 缓存上限的单位换算。 */
        private const val BYTES_PER_MB = 1024L * 1024L

        /**
         * 产品固定的输出音量上限：最高只到系统音量的 85%，界面和偏好都不暴露这个值。
         * 放在播放层（含后台播放 Service）统一生效，避免各入口各调一份。
         */
        private const val MAX_VOLUME = 0.85f

        @Volatile
        private var instanceRef: AudioPlayer? = null

        /**
         * 取进程内唯一的播放器；第一次调用时用 Application Context 创建。
         *
         * 之所以要求外部传 Context：播放器可能先被 Service 创建（后台恢复播放），
         * 也可能先被 Activity / Compose 创建，谁先到谁初始化，之后再拿都是同一份。
         */
        fun get(context: Context): AudioPlayer {
            instanceRef?.let { return it }
            return synchronized(this) {
                instanceRef ?: AudioPlayer(context.applicationContext).also { instanceRef = it }
            }
        }

        /** 复用实例并注入 API（会话/服务器地址变化时调用）。 */
        fun get(context: Context, api: TonicApi): AudioPlayer = get(context).also { it.attachApi(api) }

        /** 给 `Application.onCreate` 用的别名，语义上强调「提前初始化」。 */
        fun initialize(context: Context): AudioPlayer = get(context)

        /** 已初始化实例；没有就先 [get]。 */
        val instance: AudioPlayer
            get() = instanceRef
                ?: error("AudioPlayer 还没有初始化：先调用 AudioPlayer.get(context) / initialize(context)")

        /** 不抛异常的读取，Service 收尾/判空时用。 */
        fun peek(): AudioPlayer? = instanceRef
    }

    // ---------------------------------------------------------------- 依赖

    private val preferences = PreferencesStore(appContext)

    /** 只有外部没注入 API 时才用：从偏好 + 凭证临时拼一个，保证播放层能独立工作。 */
    private val credentialStore by lazy { CredentialStore(appContext) }

    /** 本机音频缓存。设置页通过 [setCacheEnabled] / [setCacheLimitMb] 调。 */
    val cache = AudioCache(
        appContext,
        limitBytes = preferences.audioCacheLimitMb.coerceAtLeast(0).toLong() * BYTES_PER_MB,
    )

    /**
     * 当前 API。由 `AppModel` 在启动 / 登录 / 换服务器时 [attachApi] 注入；
     * 没注入时会用偏好里的服务器地址临时创建一个，避免「UI 能看到歌但播放没反应」。
     */
    @Volatile
    var api: TonicApi? = null
        private set

    private var fallbackApi: TonicApi? = null

    private val mainScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    // ---------------------------------------------------------------- 状态

    private var queue = PlaybackQueue(mode = PlaybackMode.fromRaw(preferences.playbackMode))

    private val _state = MutableStateFlow(
        PlaybackState(mode = queue.mode, queue = queue.playOrder),
    )
    val state: StateFlow<PlaybackState> = _state.asStateFlow()

    // ---------------------------------------------------------------- ExoPlayer

    @Volatile
    private var engine: ExoPlayer? = null
    private var tickJob: Job? = null
    private var resolveJob: Job? = null

    /** 正在解析来源的歌；用来抑制重复解析（切歌和播放列表回调会同时触发）。 */
    private var resolvingSongId: String? = null

    /** 解析好的媒体项（songId → 最佳地址）。播放列表重建时优先用它。 */
    private val resolved = ConcurrentHashMap<String, Resolved>()

    /** 每个 songId 当前真正放进 ExoPlayer 播放列表的 URL（用来判断要不要替换 MediaItem）。 */
    private val placedUrls = ConcurrentHashMap<String, String>()

    /** 某首歌最近一次实际尝试的来源，播放出错时据此决定退到哪一级。 */
    private val attemptedKind = ConcurrentHashMap<String, SourceKind>()

    /**
     * URL → 请求头。ExoPlayer 的 MediaItem 存不下请求头，所以用 [ResolvingDataSource]
     * 在真正发起 HTTP 请求前按 URL 补上（音源 CDN 常校验 Referer）。
     * 必须线程安全：ExoPlayer 的加载线程会读。
     */
    private val requestHeaders = ConcurrentHashMap<String, Map<String, String>>()

    /** 正在预取的歌，避免同一首重复请求。仅主线程访问。 */
    private val prefetching = mutableSetOf<String>()

    /** 用户此刻是不是想让声音继续（解析完成后据此决定要不要自动 play）。 */
    private var shouldAutoPlay = false

    /** 收听秒数：本轮累计 / 距上次上报的累计。 */
    private var listeningSongId: String? = null
    private var listenedMs = 0L
    private var unreportedMs = 0L
    private var lastTickPositionMs = 0L

    /**
     * 给 MediaSessionService 用的 ExoPlayer；懒创建，Service 和 UI 共享同一个实例。
     * 调用方必须在主线程。
     */
    val exoPlayer: ExoPlayer
        get() {
            engine?.let { return it }
            val created = createEngine()
            engine = created
            startTicker()
            return created
        }

    // ---------------------------------------------------------------- 依赖注入 / 设置

    /** 注入 API；换服务器时调用会先停掉播放，避免旧请求打到新地址。 */
    fun attachApi(api: TonicApi) {
        if (this.api === api) return
        if (this.api != null) stop()
        this.api = api
        this.fallbackApi = null
    }

    /** 音频缓存开关（关闭只是不再写新文件，已经存好的照样能放）。 */
    fun setCacheEnabled(enabled: Boolean) {
        preferences.audioCacheEnabled = enabled
    }

    fun setCacheLimitMb(megabytes: Int) {
        val safe = megabytes.coerceAtLeast(0)
        preferences.audioCacheLimitMb = safe
        cache.setLimitBytes(safe.toLong() * BYTES_PER_MB)
    }

    suspend fun cacheStats(): Pair<Int, Long> = cache.stats()

    suspend fun clearCache() = cache.clear()

    // ---------------------------------------------------------------- 播放入口

    /** 播一首歌。[songs] 传了就整批换进队列（搜索结果 / 歌单整页），否则只处理这一首。 */
    fun playSong(song: Song, songs: List<Song>? = null) {
        if (!songs.isNullOrEmpty()) {
            val index = songs.indexOfFirst { it.id == song.id }.coerceAtLeast(0)
            setQueue(songs, index)
            return
        }
        when {
            queue.current?.id == song.id -> toggle()
            queue.contains(song.id) -> {
                queue = queue.jumpTo(song.id) ?: queue
                syncPlaylist(queue.position, 0L)
                startCurrent()
            }
            else -> {
                queue = queue.withAppend(song)
                queue = queue.jumpTo(song.id) ?: queue
                syncPlaylist(queue.position, 0L)
                startCurrent()
            }
        }
    }

    /** 整批换队列并从 [startIndex] 开始播（搜索页点第 N 首、收藏列表等）。 */
    fun setQueue(songs: List<Song>, startIndex: Int = 0) {
        if (songs.isEmpty()) {
            stop()
            return
        }
        flushListen()
        listeningSongId = null
        resolved.clear()
        attemptedKind.clear()
        requestHeaders.clear()
        placedUrls.clear()
        prefetching.clear()
        queue = queue.withSongs(songs, startIndex)
        preferences.playbackMode = queue.mode.name
        shouldAutoPlay = true
        syncPlaylist(queue.position, 0L)
        startCurrent()
    }

    fun play() {
        val song = queue.current ?: return
        shouldAutoPlay = true
        ensurePlaybackService()
        val player = exoPlayer
        if (player.mediaItemCount == 0) {
            syncPlaylist(queue.position, 0L)
        }
        // 播完之后再点播放：ExoPlayer 停在 ENDED，不会自己从头来，得显式 seek 回开头
        if (player.playbackState == Player.STATE_ENDED) player.seekTo(0L)
        if (player.playbackState == Player.STATE_IDLE) player.prepare()
        player.play()
        if (resolved[song.id] == null && resolvingSongId != song.id) {
            resolveCurrent(song, SourceKind.LOCAL)
        }
    }

    fun pause() {
        shouldAutoPlay = false
        engine?.pause()
        flushListen()
        _state.value = _state.value.copy(isPlaying = false)
    }

    fun toggle() {
        if (_state.value.isPlaying) pause() else play()
    }

    fun next() {
        if (queue.isEmpty) return
        flushListen()
        shouldAutoPlay = true
        ensurePlaybackService()
        val target = queue.nextSlot(force = true) ?: return
        val player = exoPlayer
        // 单曲循环时「下一首」就是从头再来一遍（和 iOS 一致）
        if (target == queue.position) player.seekTo(0L) else player.seekTo(target, 0L)
        if (player.playbackState == Player.STATE_IDLE) player.prepare()
        player.play()
    }

    fun previous() {
        if (queue.isEmpty) return
        flushListen()
        shouldAutoPlay = true
        ensurePlaybackService()
        val target = queue.previousSlot(force = true) ?: return
        val player = exoPlayer
        if (target == queue.position) player.seekTo(0L) else player.seekTo(target, 0L)
        if (player.playbackState == Player.STATE_IDLE) player.prepare()
        player.play()
    }

    fun seekTo(positionMs: Long) {
        val player = engine ?: return
        if (queue.current == null) return
        val target = positionMs.coerceAtLeast(0L)
        player.seekTo(target)
        lastTickPositionMs = target
        _state.value = _state.value.copy(elapsedMs = target)
    }

    /** 切模式时保持当前歌不跳；随机模式换一套新顺序（种子每轮不同）。 */
    fun setMode(mode: PlaybackMode) {
        if (mode == queue.mode) return
        val wasPlaying = engine?.playWhenReady == true || shouldAutoPlay
        val positionMs = engine?.currentPosition?.coerceAtLeast(0L) ?: 0L
        val seed = if (mode == PlaybackMode.SHUFFLE) System.currentTimeMillis() else queue.shuffleSeed
        queue = queue.withMode(mode, seed)
        preferences.playbackMode = mode.name
        _state.value = _state.value.copy(mode = mode, queue = queue.playOrder)
        if (queue.isEmpty) return
        val player = exoPlayer
        syncPlaylist(queue.position, positionMs)
        if (wasPlaying) {
            player.prepare()
            player.play()
        }
    }

    fun cycleMode() {
        setMode(queue.mode.cycle())
    }

    // ---------------------------------------------------------------- 队列增删

    /** 「下一首播放」：插到当前歌后面；已经在队列里就挪过来。 */
    fun insertNext(song: Song) {
        val alreadyPresent = queue.contains(song.id)
        val wasEmpty = queue.isEmpty
        queue = queue.withInsertNext(song)
        if (wasEmpty) {
            syncPlaylist(queue.position, 0L)
            startCurrent()
            return
        }
        if (alreadyPresent) {
            val positionMs = engine?.currentPosition ?: 0L
            syncPlaylist(queue.position, positionMs)
            if (engine?.playWhenReady == true) {
                engine?.prepare()
                engine?.play()
            }
            return
        }
        val player = exoPlayer
        val slot = queue.slotOf(song.id) ?: return
        if (slot <= player.mediaItemCount) {
            player.addMediaItem(slot, mediaItemOf(song))
            publishQueue()
            prefetchSlot(slot)
        } else {
            syncPlaylist(queue.position, player.currentPosition)
        }
    }

    /** 追加到队列末尾；已经在队列里直接忽略。 */
    fun append(song: Song) {
        if (queue.contains(song.id)) return
        val wasEmpty = queue.isEmpty
        queue = queue.withAppend(song)
        if (wasEmpty) {
            syncPlaylist(queue.position, 0L)
            startCurrent()
            return
        }
        val slot = queue.slotOf(song.id) ?: return
        val player = exoPlayer
        if (slot == player.mediaItemCount) {
            player.addMediaItem(mediaItemOf(song))
            publishQueue()
            prefetchSlot(slot)
        } else {
            syncPlaylist(queue.position, player.currentPosition)
        }
    }

    /** 从队列删掉一首；删的是当前歌就顺延到下一首。 */
    fun remove(songId: String) {
        val wasCurrent = queue.current?.id == songId
        val slot = queue.slotOf(songId) ?: return
        val wasPlaying = engine?.playWhenReady == true
        queue = queue.withRemove(songId)
        if (queue.isEmpty) {
            stop()
            return
        }
        val player = exoPlayer
        if (slot in 0 until player.mediaItemCount) player.removeMediaItem(slot)
        resolved.remove(songId)
        placedUrls.remove(songId)
        attemptedKind.remove(songId)
        if (wasCurrent) {
            shouldAutoPlay = wasPlaying
            syncPlaylist(queue.position, 0L)
            startCurrent()
        } else {
            publishQueue()
            if (wasPlaying) player.play()
        }
    }

    /** 停止播放并清空队列（退出 / 移除任务时用）。 */
    fun stop() {
        flushListen()
        resolveJob?.cancel()
        resolveJob = null
        resolvingSongId = null
        listeningSongId = null
        shouldAutoPlay = false
        prefetching.clear()
        engine?.let { player ->
            runCatching { player.pause() }
            runCatching { player.clearMediaItems() }
        }
        queue = queue.cleared()
        resolved.clear()
        attemptedKind.clear()
        requestHeaders.clear()
        placedUrls.clear()
        _state.value = PlaybackState(mode = queue.mode)
    }

    /**
     * 释放底层 ExoPlayer（Service onDestroy）。之后如果 UI 还活着再操作，会按需重建。
     * 必须在主线程调用。
     */
    fun release() {
        stop()
        tickJob?.cancel()
        tickJob = null
        engine?.let { player ->
            runCatching { player.removeListener(listener) }
            runCatching { player.release() }
        }
        engine = null
    }

    // ---------------------------------------------------------------- ExoPlayer 创建

    private fun createEngine(): ExoPlayer {
        // 默认 http 数据源 + 请求头注入：CDN 校验 Referer、`/api/cache` 与 `/api/stream`
        // 校验 X-API-Key，都靠这里按 URL 补。
        val httpFactory = DefaultHttpDataSource.Factory()
            .setUserAgent(USER_AGENT)
            .setAllowCrossProtocolRedirects(true)
        // 必须再包一层 DefaultDataSource：本机缓存是 `file://`，只给 HTTP 数据源放不了。
        val baseFactory = DefaultDataSource.Factory(appContext, httpFactory)
        val resolvingFactory = ResolvingDataSource.Factory(
            baseFactory,
            object : ResolvingDataSource.Resolver {
                override fun resolveDataSpec(dataSpec: DataSpec): DataSpec {
                    val headers = requestHeaders[dataSpec.uri.toString()]
                    return if (headers.isNullOrEmpty()) dataSpec else dataSpec.withRequestHeaders(headers)
                }
            },
        )
        val audioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
            .build()
        val player = ExoPlayer.Builder(appContext)
            .setMediaSourceFactory(DefaultMediaSourceFactory(resolvingFactory))
            .setAudioAttributes(audioAttributes, /* handleAudioFocus = */ true)
            .setHandleAudioBecomingNoisy(true)
            .build()
        player.addListener(listener)
        player.repeatMode = repeatModeFor(queue.mode)
        player.volume = MAX_VOLUME
        return player
    }

    private val listener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            when (playbackState) {
                Player.STATE_BUFFERING -> _state.value = _state.value.copy(isPreparing = true)
                Player.STATE_READY -> {
                    val duration = engine?.duration?.takeIf { it > 0L } ?: _state.value.durationMs
                    _state.value = _state.value.copy(
                        isPreparing = false,
                        durationMs = duration,
                        isPlaying = engine?.isPlaying == true,
                    )
                }
                Player.STATE_ENDED -> handlePlaybackEnded()
                Player.STATE_IDLE -> Unit
            }
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            _state.value = _state.value.copy(
                isPlaying = isPlaying,
                isPreparing = if (isPlaying) false else _state.value.isPreparing,
            )
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            // 来电 / 别的 App 抢音频 / 用户暂停：把这一轮收听秒数结掉。
            // 缓冲卡住时 playWhenReady 仍是 true，不会误触发。
            if (!playWhenReady) flushListen()
        }

        override fun onPlayerError(error: PlaybackException) {
            handlePlaybackError(error)
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            // 播放列表重建（setMediaItems / replaceMediaItem）由我们自己的代码负责状态，
            // 这里只处理「真的换了一首」：自动播完、用户 seek 到别的 item、单曲循环重播。
            if (mediaItem == null || reason == Player.MEDIA_ITEM_TRANSITION_REASON_PLAYLIST_CHANGED) return
            val player = engine ?: return
            val index = player.currentMediaItemIndex
            if (index != queue.position) {
                flushListen()
                listeningSongId = null
                queue = queue.jumpToSlot(index)
                publishQueue()
            }
            val song = queue.current ?: return
            if (listeningSongId != song.id) listeningSongId = song.id
            lastTickPositionMs = 0L
            // 记录这首歌实际用的来源（播放出错时据此回退）；用占位中转地址还没解析时先不记，
            // 等解析完成 applyResolved 再写，否则会把「直连放不出来」误判成「中转也放不出来」。
            resolved[song.id]?.let { attemptedKind[song.id] = it.kind }
            _state.value = _state.value.copy(
                current = song,
                elapsedMs = 0L,
                bufferedMs = 0L,
                durationMs = song.durationSeconds.coerceAtLeast(0).toLong() * 1000L,
                error = null,
            )
            if (resolved[song.id] == null && resolvingSongId != song.id) {
                resolveCurrent(song, SourceKind.LOCAL)
            } else {
                prefetchNext()
            }
        }
    }

    // ---------------------------------------------------------------- 来源解析

    /**
     * 为当前歌解析一个可播放地址，成功后替换播放列表里那一个 MediaItem 并起播。
     *
     * 解析顺序是产品要求：本机缓存 → 服务端缓存（先 HEAD）→ 音源直链 → 服务端中转。
     */
    private fun resolveCurrent(
        song: Song,
        from: SourceKind,
        cancelPrevious: Boolean = true,
    ) {
        val api = apiOrNull()
        if (api == null) {
            _state.value = _state.value.copy(
                isPreparing = false,
                isPlaying = false,
                error = "还没有连接服务器",
            )
            return
        }
        if (cancelPrevious) resolveJob?.cancel()
        resolvingSongId = song.id
        _state.value = _state.value.copy(isPreparing = true, error = null)
        resolveJob = mainScope.launch {
            val resolvedSource = resolveSource(song, from, api)
            resolvingSongId = null
            if (resolvedSource == null) {
                if (queue.current?.id == song.id) {
                    shouldAutoPlay = false
                    _state.value = _state.value.copy(
                        isPreparing = false,
                        isPlaying = false,
                        error = "无法获取播放地址",
                    )
                }
                return@launch
            }
            // 解析期间用户可能已经切歌了，别把新歌顶掉
            if (queue.current?.id != song.id) return@launch
            applyResolved(song, resolvedSource)
            if (shouldAutoPlay) playCurrent()
            prefetchNext()
            cacheInBackground(song, resolvedSource)
        }
    }

    /**
     * 按顺序尝试各级来源。失败（网络错误、HEAD 非 200、直链拿不到）就继续下一级；
     * 全失败返回 null，由调用方进入 error。
     */
    private suspend fun resolveSource(song: Song, from: SourceKind, api: TonicApi): Resolved? {
        for (kind in SourceKind.entries.drop(from.ordinal)) {
            val value = when (kind) {
                SourceKind.LOCAL -> {
                    val file = withContext(Dispatchers.IO) { cache.cachedFile(song.id, song.ext) }
                    file?.let {
                        Resolved(
                            url = Uri.fromFile(it).toString(),
                            headers = emptyMap(),
                            // 以盘上文件的真实扩展名为准：存的时候可能按 Content-Type 改名了
                            ext = it.extension.ifBlank { song.ext },
                            kind = SourceKind.LOCAL,
                        )
                    }
                }

                SourceKind.SERVER_CACHE -> {
                    // 服务端缓存地址没有扩展名，先 HEAD 确认真的存过，再交给播放器；
                    // 没存过就继续直连，省一次无谓的完整下载重定向。
                    val cached = try {
                        api.isServerCached(song.id)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        false
                    }
                    if (cached) {
                        Resolved(
                            url = api.cachedStreamUrl(song.id),
                            headers = authHeaders(),
                            ext = song.ext,
                            kind = SourceKind.SERVER_CACHE,
                        )
                    } else {
                        null
                    }
                }

                SourceKind.DIRECT -> {
                    val source = try {
                        api.playbackSource(song.id)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        null
                    }
                    source?.takeIf { it.url.isNotBlank() }?.let {
                        Resolved(
                            url = it.url,
                            // 直链的 headers 由接口给（Referer / UA 等），不要混入 API Key：
                            // 音源 CDN 不需要、也不该看到它。
                            headers = it.headers,
                            ext = it.ext.ifBlank { song.ext },
                            kind = SourceKind.DIRECT,
                        )
                    }
                }

                SourceKind.RELAY -> Resolved(
                    url = api.streamUrl(song.id),
                    headers = authHeaders(),
                    ext = song.ext,
                    kind = SourceKind.RELAY,
                )
            }
            if (value != null) return value
        }
        return null
    }

    private fun applyResolved(song: Song, source: Resolved) {
        val player = exoPlayer
        resolved[song.id] = source
        attemptedKind[song.id] = source.kind
        registerHeaders(source.url, source.headers)
        val index = queue.slotOf(song.id) ?: return
        if (index >= player.mediaItemCount) {
            syncPlaylist(index, 0L)
            return
        }
        if (player.currentMediaItemIndex != index) player.seekTo(index, 0L)
        if (placedUrls[song.id] != source.url) {
            placedUrls[song.id] = source.url
            player.replaceMediaItem(index, mediaItem(song, source.url, source.ext))
        }
        if (player.playbackState == Player.STATE_IDLE) player.prepare()
        _state.value = _state.value.copy(current = song, error = null)
        Log.d(TAG, "开始播放 ${song.id}（来源 ${source.kind}）")
    }

    /** 播放中顺手把整首存到本机：下次直接放文件，弱网也稳。中转不再存（服务器出口已经很贵）。 */
    private fun cacheInBackground(song: Song, source: Resolved) {
        if (!source.kind.cacheable) return
        if (!preferences.audioCacheEnabled) return
        mainScope.launch {
            runCatching { cache.download(source.url, source.headers, song.id, source.ext) }
        }
    }

    private fun playCurrent() {
        ensurePlaybackService()
        val player = exoPlayer
        if (player.playbackState == Player.STATE_IDLE) player.prepare()
        player.play()
    }

    /**
     * 把 [PlaybackService] 拉起来，让 media3 的 MediaSession 接管通知栏 / 锁屏 / 耳机按钮。
     *
     * 为什么不是单纯靠 `MediaController` 连接：本 App 的 UI 直接调 [AudioPlayer]，没有中间
     * 控制器；服务不启动就没有 MediaSession，也就没有媒体通知。这里用普通 [Context.startService]
     * 触发（App 在前台时允许），后台被系统拦截时静默失败——播放本身不依赖它。
     */
    private fun ensurePlaybackService() {
        runCatching {
            appContext.startService(Intent(appContext, PlaybackService::class.java))
        }
    }

    /** 预取下一首的地址，自动切歌时就不用先落回中转地址再替换。 */
    private fun prefetchNext() {
        val slot = queue.nextSlot(force = false) ?: return
        prefetchSlot(slot)
    }

    private fun prefetchSlot(slot: Int) {
        val song = queue.slot(slot) ?: return
        if (queue.current?.id == song.id) return
        if (resolved.containsKey(song.id) || prefetching.contains(song.id)) return
        val api = apiOrNull() ?: return
        prefetching.add(song.id)
        mainScope.launch {
            try {
                val source = resolveSource(song, SourceKind.LOCAL, api) ?: return@launch
                if (queue.current?.id == song.id) return@launch
                resolved[song.id] = source
                registerHeaders(source.url, source.headers)
                val index = queue.slotOf(song.id) ?: return@launch
                val player = engine ?: return@launch
                if (index < player.mediaItemCount && player.currentMediaItemIndex != index) {
                    placedUrls[song.id] = source.url
                    player.replaceMediaItem(index, mediaItem(song, source.url, source.ext))
                }
            } finally {
                prefetching.remove(song.id)
            }
        }
    }

    // ---------------------------------------------------------------- 播放结束 / 出错

    private fun handlePlaybackEnded() {
        if (queue.isEmpty) return
        flushListen()
        shouldAutoPlay = false
        _state.value = _state.value.copy(
            isPlaying = false,
            isPreparing = false,
            elapsedMs = _state.value.durationMs,
        )
    }

    /**
     * 当前这一级放不出来：本机文件先删掉（半截/损坏，不删下次还先命中它），
     * 然后按来源顺序退到下一级；已经是最后一级才报错。
     */
    private fun handlePlaybackError(error: PlaybackException) {
        val song = queue.current ?: return
        // 正在解析来源：占位/旧地址的错误先不管，解析完成后会替换并重新起播。
        if (resolvingSongId == song.id) return
        val message = error.message ?: "音源不可用"
        val failed = attemptedKind[song.id]
        Log.w(TAG, "播放失败（${failed?.name ?: "未知"}）：$message")
        if (failed == null) {
            // 还没真正解析过就放不出来（占位流失败）：从头按来源顺序再试一次
            resolveCurrent(song, SourceKind.LOCAL)
            return
        }
        val next = failed.next()
        if (next == null) {
            shouldAutoPlay = false
            // 所有来源都试过了：把缓存记录清掉，用户下次点播放时从头再解析一轮
            resolved.remove(song.id)
            attemptedKind.remove(song.id)
            _state.value = _state.value.copy(
                isPlaying = false,
                isPreparing = false,
                error = "播放失败：$message",
            )
            return
        }
        resolveJob?.cancel()
        _state.value = _state.value.copy(isPreparing = true, error = null)
        resolveJob = mainScope.launch {
            if (failed == SourceKind.LOCAL) {
                withContext(Dispatchers.IO) { cache.remove(song.id) }
            }
            if (queue.current?.id != song.id) return@launch
            resolveCurrent(song, next, cancelPrevious = false)
        }
    }

    // ---------------------------------------------------------------- 播放列表同步

    /**
     * 用队列重建 ExoPlayer 的播放列表，并定位到当前歌 / 当前位置。
     * 只在「队列结构真的变了」时调用（换队列、切模式、删当前歌），平时靠增量 add/remove。
     */
    private fun syncPlaylist(startIndex: Int, startPositionMs: Long) {
        val player = exoPlayer
        if (queue.isEmpty) {
            player.clearMediaItems()
            placedUrls.clear()
            publishQueue()
            return
        }
        if (apiOrNull() == null) {
            // 连服务器地址都没有：不往 ExoPlayer 里塞空 URI，直接报给界面
            _state.value = _state.value.copy(
                isPreparing = false,
                isPlaying = false,
                error = "还没有连接服务器",
            )
            return
        }
        placedUrls.clear()
        val items = queue.playOrder.map { song -> mediaItemOf(song) }
        val index = startIndex.coerceIn(0, items.lastIndex)
        player.setMediaItems(items, index, startPositionMs)
        player.repeatMode = repeatModeFor(queue.mode)
        publishQueue()
    }

    /** 取一首歌的 MediaItem：优先用已经解析好的直连/本机地址，否则先用中转地址占位。 */
    private fun mediaItemOf(song: Song): MediaItem {
        resolved[song.id]?.let { source ->
            placedUrls[song.id] = source.url
            return mediaItem(song, source.url, source.ext)
        }
        val url = apiOrNull()?.streamUrl(song.id).orEmpty()
        registerHeaders(url, authHeaders())
        placedUrls[song.id] = url
        return mediaItem(song, url, song.ext)
    }

    /**
     * 记下某个 URL 需要的请求头。
     *
     * ExoPlayer 会把 `MediaItem` 里的 URL 再解析成 `Uri`，`toString()` 可能和原始字符串
     * 差一点（编码 / 规范化），所以两个形式都登记一份，`ResolvingDataSource` 才能命中。
     */
    private fun registerHeaders(url: String, headers: Map<String, String>) {
        if (url.isEmpty() || headers.isEmpty()) return
        requestHeaders[url] = headers
        runCatching { requestHeaders[Uri.parse(url).toString()] = headers }
    }

    private fun mediaItem(song: Song, url: String, ext: String): MediaItem {
        val metadata = MediaMetadata.Builder()
            .setTitle(song.name)
            .setArtist(song.singers)
            .setAlbumTitle(song.album)
            .apply {
                song.coverUrl?.takeIf { it.isNotBlank() }?.let { setArtworkUri(Uri.parse(it)) }
            }
            .build()
        val builder = MediaItem.Builder()
            .setMediaId(song.id)
            .setUri(url)
            .setMediaMetadata(metadata)
        mimeTypeFor(ext)?.let { builder.setMimeType(it) }
        return builder.build()
    }

    private fun publishQueue() {
        val song = queue.current
        val duration = if (song != null && song.durationSeconds > 0) {
            song.durationSeconds.toLong() * 1000L
        } else {
            _state.value.durationMs
        }
        _state.value = _state.value.copy(
            current = song,
            mode = queue.mode,
            queue = queue.playOrder,
            durationMs = duration,
        )
    }

    private fun startCurrent(from: SourceKind = SourceKind.LOCAL) {
        val song = queue.current
        if (song == null) {
            stop()
            return
        }
        flushListen()
        shouldAutoPlay = true
        listeningSongId = song.id
        lastTickPositionMs = 0L
        _state.value = _state.value.copy(
            current = song,
            isPreparing = true,
            isPlaying = false,
            elapsedMs = 0L,
            durationMs = song.durationSeconds.coerceAtLeast(0).toLong() * 1000L,
            bufferedMs = 0L,
            mode = queue.mode,
            queue = queue.playOrder,
            error = null,
        )
        val player = exoPlayer
        if (player.mediaItemCount != queue.playOrder.size ||
            player.currentMediaItemIndex != queue.position
        ) {
            syncPlaylist(queue.position, 0L)
        }
        ensurePlaybackService()
        resolveCurrent(song, from)
    }

    // ---------------------------------------------------------------- 进度 / 收听上报

    private fun startTicker() {
        if (tickJob?.isActive == true) return
        tickJob = mainScope.launch {
            while (true) {
                delay(TICK_MS)
                tick()
            }
        }
    }

    private fun tick() {
        val player = engine ?: return
        val song = queue.current ?: return
        val position = player.currentPosition.coerceAtLeast(0L)
        val buffered = player.bufferedPosition.coerceAtLeast(0L)
        val duration = player.duration.let { if (it > 0L) it else _state.value.durationMs }
        val playing = player.isPlaying

        // 只累计「真的在走」的那一段：seek / 切歌造成的跳变直接丢掉
        if (playing && listeningSongId == song.id) {
            val delta = position - lastTickPositionMs
            if (delta in 1L..MAX_TICK_DELTA_MS) {
                listenedMs += delta
                unreportedMs += delta
                if (unreportedMs >= LISTEN_REPORT_INTERVAL_MS) flushListen()
            }
        }
        lastTickPositionMs = position

        _state.value = _state.value.copy(
            current = song,
            isPlaying = playing,
            elapsedMs = position,
            durationMs = if (duration > 0L) duration else _state.value.durationMs,
            bufferedMs = buffered,
        )
    }

    /**
     * 把这一轮累计的收听秒数上报给 `/api/listen`。
     *
     * 时机和 iOS 一样：切歌、暂停、停止、播放中每 20 秒补报一次。
     * 少于 5 秒不报（切歌零头没意义）；服务端按设备限速，失败吞掉，统计不该影响播放。
     */
    private fun flushListen() {
        val seconds = (listenedMs / 1000L).toInt()
        val songId = listeningSongId
        listenedMs = 0L
        unreportedMs = 0L
        if (seconds < LISTEN_MIN_SECONDS || songId == null) return
        val api = apiOrNull() ?: return
        mainScope.launch {
            runCatching {
                api.reportListen(songId, seconds.coerceAtMost(LISTEN_MAX_SECONDS))
            }
        }
    }

    // ---------------------------------------------------------------- 内部工具

    /**
     * 拿当前 API：优先外部注入的那一份，否则按偏好 + 凭证临时拼一个。
     * 这样就算集成层忘了注入，点播放也不会毫无反应。
     */
    private fun apiOrNull(): TonicApi? {
        api?.let { return it }
        val address = preferences.serverAddress.trim()
        if (address.isEmpty()) return null
        val key = credentialStore.load()?.apiKey
        val cached = fallbackApi
        if (cached != null && cached.baseUrl == address && cached.apiKey == key) return cached
        return TonicApi(address, key).also { fallbackApi = it }
    }

    /** 中转 / 服务端缓存需要鉴权（`/api/stream`、`/api/cache` 不在 PUBLIC_PATHS 里）。 */
    private fun authHeaders(): Map<String, String> {
        val key = apiOrNull()?.apiKey?.takeIf { it.isNotEmpty() } ?: return emptyMap()
        return mapOf("X-API-Key" to key)
    }

    private fun repeatModeFor(mode: PlaybackMode): Int = when (mode) {
        PlaybackMode.SEQUENTIAL -> Player.REPEAT_MODE_OFF
        PlaybackMode.REPEAT_ALL -> Player.REPEAT_MODE_ALL
        PlaybackMode.REPEAT_ONE -> Player.REPEAT_MODE_ONE
        PlaybackMode.SHUFFLE -> Player.REPEAT_MODE_ALL
    }

    private fun mimeTypeFor(ext: String): String? = when (ext.trim().lowercase().removePrefix(".")) {
        "mp3" -> "audio/mpeg"
        "m4a", "mp4" -> "audio/mp4"
        "flac" -> "audio/flac"
        "aac" -> "audio/aac"
        "wav" -> "audio/wav"
        "ogg", "oga" -> "audio/ogg"
        else -> null
    }

    /** 一次解析结果：地址 + 请求头 + 扩展名 + 来源级别（失败时据此回退）。 */
    private data class Resolved(
        val url: String,
        val headers: Map<String, String>,
        val ext: String,
        val kind: SourceKind,
    )

    /**
     * 来源级别，ordinal 顺序就是回退顺序：
     * 本机缓存 → 服务端缓存 → 音源直链 → 服务端中转。
     */
    /**
     * 来源回退顺序（声明顺序即优先级，和 iOS `SourceKind` 完全一致）：
     * 本机缓存 → 音源直链 → 服务端缓存 → 服务端中转。
     *
     * 直链排在服务端缓存前面：能直连 CDN 时出声最快，服务端缓存只是「已验证存得下」的兜底。
     */
    private enum class SourceKind(val cacheable: Boolean) {
        LOCAL(false),
        DIRECT(true),
        SERVER_CACHE(true),
        RELAY(false),
        ;

        fun next(): SourceKind? = entries.getOrNull(ordinal + 1)
    }
}
