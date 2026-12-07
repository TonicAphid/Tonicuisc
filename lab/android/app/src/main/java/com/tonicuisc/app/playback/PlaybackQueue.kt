package com.tonicuisc.app.playback

import com.tonicuisc.app.data.model.Song

/**
 * 播放队列（不可变纯逻辑，不碰 Android / ExoPlayer）。
 *
 * 为什么单独抽出来：播放模式 + 随机顺序 + 边界条件（放到底、上一首、切模式时保持当前歌）
 * 是**最容易写错又最难手测**的部分。做成纯数据就能直接在单测里跑几十种组合，不必真的出声。
 *
 * 内部用 [order] 保存播放顺序（存的是 [songs] 的下标）：
 * - 顺序 / 循环 / 单曲循环：`order == songs.indices`
 * - 随机模式：`order` 是按 [shuffleSeed] 打乱后的下标，[position] 是当前在 `order` 里的位置
 *
 * 这样切模式时只要重建 `order` 并把 `position` 对到当前歌，歌单本身不会乱。
 * 所有「修改」方法都返回新实例（`withXxx` / `advance`），调用方自己替换引用。
 */
data class PlaybackQueue(
    val songs: List<Song> = emptyList(),
    /** 播放顺序：每个元素是 [songs] 的下标。 */
    val order: List<Int> = songs.indices.toList(),
    /** 当前在 [order] 里的位置；空队列为 -1。 */
    val position: Int = if (songs.isEmpty()) -1 else 0,
    val mode: PlaybackMode = PlaybackMode.DEFAULT,
    /** 随机模式的种子：同一个种子得到同一套顺序，便于复现 / 单测。 */
    val shuffleSeed: Long = 0L,
) {
    // ---------------------------------------------------------------- 派生状态

    /** 当前播放的歌。 */
    val current: Song?
        get() = slot(position)

    /** 当前歌在 [songs] 里的下标；空队列 / 越界为 -1。 */
    val currentIndex: Int
        get() = order.getOrNull(position) ?: -1

    val isEmpty: Boolean get() = songs.isEmpty()

    val size: Int get() = songs.size

    /** 按实际播放顺序排列的歌单，UI 的「接下来播放」直接用它。 */
    val playOrder: List<Song>
        get() = order.mapNotNull { songs.getOrNull(it) }

    /** 播放下标 [index]（`order` 里的位置）对应的歌。 */
    fun slot(index: Int): Song? = order.getOrNull(index)?.let { songs.getOrNull(it) }

    /** 歌在 [songs] 里的原始下标；不存在返回 -1。 */
    fun indexOf(songId: String): Int = songs.indexOfFirst { it.id == songId }

    /** 歌在播放顺序里的槽位；不存在返回 null。 */
    fun slotOf(songId: String): Int? {
        val index = indexOf(songId)
        if (index < 0) return null
        val slot = order.indexOf(index)
        return if (slot >= 0) slot else null
    }

    fun contains(songId: String): Boolean = indexOf(songId) >= 0

    fun songAt(slot: Int): Song? = slot(slot)

    // ---------------------------------------------------------------- 建队列

    /**
     * 换一批歌（搜索结果 / 歌单 / 列表），从 [startIndex] 开始播。
     *
     * 保留当前播放模式：在随机模式下换歌单，仍然用同一个种子重建随机顺序，
     * 起始歌对到打乱后的位置。
     */
    fun withSongs(newSongs: List<Song>, startIndex: Int = 0): PlaybackQueue {
        if (newSongs.isEmpty()) {
            return PlaybackQueue(emptyList(), emptyList(), -1, mode, shuffleSeed)
        }
        val newOrder = buildOrder(newSongs.size, mode, shuffleSeed)
        val clamped = startIndex.coerceIn(0, newSongs.lastIndex)
        val slot = newOrder.indexOf(clamped).let { if (it >= 0) it else 0 }
        return PlaybackQueue(newSongs, newOrder, slot, mode, shuffleSeed)
    }

    // ---------------------------------------------------------------- 切模式

    /**
     * 切播放模式，并保持「当前这首歌」不动：只重建播放顺序，再按歌重新定位。
     *
     * [shuffleSeed] 只在切到随机模式时有意义；调用方可以传一个新种子（每次进入随机播放
     * 都换一套顺序），也可以复用旧种子（可复现）。
     */
    fun withMode(newMode: PlaybackMode, shuffleSeed: Long = this.shuffleSeed): PlaybackQueue {
        if (newMode == mode && shuffleSeed == this.shuffleSeed) return this
        val currentIndex = currentIndex
        val newOrder = buildOrder(songs.size, newMode, shuffleSeed)
        val newPosition = when {
            newOrder.isEmpty() -> -1
            currentIndex >= 0 -> newOrder.indexOf(currentIndex).let { if (it >= 0) it else 0 }
            else -> position.coerceIn(0, newOrder.lastIndex)
        }
        return PlaybackQueue(songs, newOrder, newPosition, newMode, shuffleSeed)
    }

    /** 原地重排随机顺序（保持当前歌）。 */
    fun withShuffleSeed(seed: Long): PlaybackQueue {
        if (seed == shuffleSeed) return this
        val currentIndex = currentIndex
        val newOrder = buildOrder(songs.size, mode, seed)
        val newPosition = when {
            newOrder.isEmpty() -> -1
            currentIndex >= 0 -> newOrder.indexOf(currentIndex).let { if (it >= 0) it else 0 }
            else -> 0
        }
        return PlaybackQueue(songs, newOrder, newPosition, mode, seed)
    }

    // ---------------------------------------------------------------- 跳转

    /** 跳到指定歌；歌不在队列里返回 null。 */
    fun jumpTo(songId: String): PlaybackQueue? {
        val slot = slotOf(songId) ?: return null
        return copy(position = slot)
    }

    /** 直接跳到播放顺序里的第 [slot] 首（ExoPlayer 自动切歌后用来对齐状态）。 */
    fun jumpToSlot(slot: Int): PlaybackQueue {
        if (order.isEmpty()) return this
        return copy(position = slot.coerceIn(0, order.lastIndex))
    }

    // ---------------------------------------------------------------- 前进 / 后退

    /**
     * 下一首的播放槽位；`null` 表示顺序播放已经到底（调用方据此决定停不停）。
     *
     * [force] 的语义和 iOS 一致：
     * - `force == false`：自动播完一首后的行为，单曲循环时原地不动；
     * - `force == true`：用户主动点「下一首」，即使单曲循环也要换（否则按钮像坏了）。
     */
    fun nextSlot(force: Boolean = false): Int? {
        if (order.isEmpty()) return null
        if (mode == PlaybackMode.REPEAT_ONE && !force) return position
        return when (mode) {
            PlaybackMode.SEQUENTIAL ->
                if (position + 1 < order.size) position + 1 else null
            // 列表循环 / 单曲循环（用户强制）/ 随机：到底后回到开头
            else -> (position + 1) % order.size
        }
    }

    /**
     * 上一首的播放槽位；`null` 表示顺序播放的第一首继续往前（原地不动）。
     *
     * 注意：iOS 版没有「播过 3 秒就先跳回开头」那套常规做法——实际用起来很气人，
     * 想切上一首结果这首歌从头又来一遍。这里永远走上一首。
     */
    fun previousSlot(force: Boolean = false): Int? {
        if (order.isEmpty()) return null
        if (mode == PlaybackMode.REPEAT_ONE && !force) return position
        return when {
            position > 0 -> position - 1
            mode == PlaybackMode.REPEAT_ALL || mode == PlaybackMode.SHUFFLE -> order.lastIndex
            // 单曲循环的第一首：原地（播放器会从头重放）；顺序播放第一首则不动
            mode == PlaybackMode.REPEAT_ONE -> position
            else -> null
        }
    }

    /**
     * 自动播完一首后的队列：单曲循环原样返回，顺序播放到底返回 null。
     *
     * 播放器现在由 ExoPlayer 自己的播放列表驱动自动切歌，这个方法是给「纯逻辑」和单测
     * 用的；两种实现走的规则完全一致。
     */
    fun advance(force: Boolean = false): PlaybackQueue? {
        if (order.isEmpty()) return null
        val next = nextSlot(force) ?: return null
        return copy(position = next)
    }

    /** 用户主动点「上一首」。 */
    fun retreat(force: Boolean = false): PlaybackQueue? {
        if (order.isEmpty()) return null
        val previous = previousSlot(force) ?: return null
        return copy(position = previous)
    }

    // ---------------------------------------------------------------- 增删

    /**
     * 把 [song] 插到当前歌后面（「下一首播放」）。
     *
     * 如果这首歌已经在队列里，就把它挪过来而不是插重复——否则 MediaItem 的 mediaId 会撞车，
     * 状态对不上。
     */
    fun withInsertNext(song: Song): PlaybackQueue {
        if (songs.isEmpty()) {
            return PlaybackQueue(listOf(song), listOf(0), 0, mode, shuffleSeed)
        }
        val currentOriginal = order.getOrNull(position) ?: 0
        val existing = indexOf(song.id)
        return if (existing >= 0) {
            val newOrder = order.toMutableList().apply { removeAt(order.indexOf(existing)) }
            val currentSlot = newOrder.indexOf(currentOriginal).let { if (it >= 0) it else 0 }
            newOrder.add((currentSlot + 1).coerceIn(0, newOrder.size), existing)
            PlaybackQueue(
                songs = songs,
                order = newOrder,
                position = newOrder.indexOf(currentOriginal).coerceAtLeast(0),
                mode = mode,
                shuffleSeed = shuffleSeed,
            )
        } else {
            val newSongs = songs + song
            val newOriginal = newSongs.lastIndex
            val newOrder = order.toMutableList().apply {
                add((position + 1).coerceIn(0, size), newOriginal)
            }
            // 插在当前歌后面，当前位置不变
            PlaybackQueue(newSongs, newOrder, position, mode, shuffleSeed)
        }
    }

    /** 追加到队列末尾；已经在队列里的歌直接忽略，避免重复 mediaId。 */
    fun withAppend(song: Song): PlaybackQueue {
        if (songs.isEmpty()) {
            return PlaybackQueue(listOf(song), listOf(0), 0, mode, shuffleSeed)
        }
        if (contains(song.id)) return this
        val newSongs = songs + song
        // 随机模式下也放在播放顺序末尾：append 的语义就是「排队尾」，
        // 真正的「随机插入」交给 withInsertNext / withSongs 重建。
        val newOrder = order + newSongs.lastIndex
        return PlaybackQueue(newSongs, newOrder, position, mode, shuffleSeed)
    }

    /**
     * 从队列里删掉一首。
     *
     * 删的是当前歌时，位置留在原来的槽位上（自然变成下一首），由播放器决定接着播还是停。
     */
    fun withRemove(songId: String): PlaybackQueue {
        val index = indexOf(songId)
        if (index < 0) return this
        val currentOriginal = order.getOrNull(position) ?: -1
        val removedSlot = order.indexOf(index)
        val newSongs = songs.toMutableList().apply { removeAt(index) }
        // order 里大于被删下标的原始下标都要减一
        val newOrder = order.filter { it != index }.map { if (it > index) it - 1 else it }
        if (newOrder.isEmpty()) {
            return PlaybackQueue(emptyList(), emptyList(), -1, mode, shuffleSeed)
        }
        val newPosition = if (currentOriginal == index || currentOriginal < 0) {
            removedSlot.coerceIn(0, newOrder.lastIndex)
        } else {
            val shifted = if (currentOriginal > index) currentOriginal - 1 else currentOriginal
            newOrder.indexOf(shifted).let { if (it >= 0) it else removedSlot }.coerceIn(0, newOrder.lastIndex)
        }
        return PlaybackQueue(newSongs, newOrder, newPosition, mode, shuffleSeed)
    }

    /** 清空队列。[keepingMode] 为 false 时连播放模式一起重置。 */
    fun cleared(keepingMode: Boolean = true): PlaybackQueue =
        PlaybackQueue(
            songs = emptyList(),
            order = emptyList(),
            position = -1,
            mode = if (keepingMode) mode else PlaybackMode.DEFAULT,
            shuffleSeed = shuffleSeed,
        )

    // ---------------------------------------------------------------- 内部

    private fun buildOrder(size: Int, mode: PlaybackMode, seed: Long): List<Int> =
        if (mode == PlaybackMode.SHUFFLE) shuffledIndices(size, seed) else List(size) { it }
}

/**
 * 可复现的 Fisher-Yates 洗牌。
 *
 * 不用 `kotlin.random.Random`：队列是纯数据，顺序必须只由种子决定、跨版本稳定，
 * 这样单测可以直接断言「种子 42 的顺序」。用 64 位 LCG（乘法溢出就是取低位，正好当随机源）。
 */
private fun shuffledIndices(size: Int, seed: Long): List<Int> {
    val result = MutableList(size) { it }
    var state = seed
    for (i in size - 1 downTo 1) {
        state = state * 6364136223846793005L + 1442695040888963407L
        // `ushr` 抹掉符号位，保证取模结果非负
        val j = ((state ushr 1) % (i + 1)).toInt()
        if (i != j) {
            val tmp = result[i]
            result[i] = result[j]
            result[j] = tmp
        }
    }
    return result
}
