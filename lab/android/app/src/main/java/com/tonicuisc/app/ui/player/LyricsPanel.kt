package com.tonicuisc.app.ui.player

import android.os.Build
import androidx.compose.animation.core.AnimationSpec
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.tonicuisc.app.data.lyrics.LyricRow
import com.tonicuisc.app.data.lyrics.LyricToken
import com.tonicuisc.app.data.lyrics.LyricsTimeline
import kotlinx.coroutines.delay
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

// ---------------------------------------------------------------------------
// Apple Music 式滚动歌词
//
// 滚动模型和 iOS 的 LyricsMotionEngine 完全一致：纯时间插值，不做弹簧积分、
// 不做偏移累加。每一行的屏幕位置是：
//
//     screenY(i) = anchorY + tops[i] - (目标滚动位置 + 拖动偏移 + lag(i))
//     lag(i)     = 换行那一刻「它离目标还差多少像素」× (1 - easeInOutCubic(进度))
//
// - 换行 / 点选时给每个可见行拍一张快照，动画从「当前实际位置」出发；
// - 进度只由「距这次换行过了多久」算出来，不积分、不累加，所以永远不会漂；
// - 每行按 rank 加一点延迟 → 上面一行先走、下面一行接一行；
// - 上一段动画没走完、或这一句唱不到 1.2 秒（快歌 / 说唱）时 stepped = false，
//   所有行同时走，退化成整块平滑滚动，绝不叠浪；
// - 手指拖动 / 惯性只是叠在目标位置上的 browseOffset，和动画完全解耦。
//
// 时间从哪来：positionSeconds 由调用方（播放层）按帧驱动；本组件只在动画 /
// 拖动 / 惯性期间用 withFrameNanos 刷新自己的帧时钟，静止时零开销。
// ---------------------------------------------------------------------------

/** 行版式常量：行自己带上下内边距，相邻两行的可点击区域首尾相接。 */
private val LyricsPadH = 12.dp
private val LyricsPadV = 12.dp
private val LyricsRowGap = 2.dp

/** 当前行锚定在屏高的 22%，上面留出呼吸感，下面给「下一句」留视野。 */
private const val LyricsAnchorRatio = 0.22f

/** 拖动浏览 3 秒无操作后回位。 */
private const val LyricsResumeDelayMillis = 3_000L

/** 屏幕外多远的行还参与动画快照（不渲染，只是算 lag）。 */
private val LyricsVisibleMargin = 320.dp

/**
 * 动态歌词面板。
 *
 * @param timeline 已经整理好的时间轴（由 `LyricsTimeline(EnhancedLyrics)` 构建，
 *   调用方应当 remember 住它，不要每次 recomposition 都重建）。
 * @param positionSeconds 播放器当前播放位置（秒）。由调用方逐帧驱动；本组件
 *   不主动去问播放器，保证单一时间源。
 * @param isPlaying 是否正在播放（暂停时间奏点不再呼吸）。
 * @param reduceMotion 系统「减弱动态效果」：关闭缩放 / 模糊等外观动画，
 *   位置滚动动画保留（歌词跟唱必须跟上）。
 * @param onSeekTo 点某一行歌词时回调，参数是**播放器时间**（已经减掉 offset），
 *   调用方负责真正 seek。
 */
@Composable
fun LyricsPanel(
    timeline: LyricsTimeline,
    positionSeconds: Double,
    isPlaying: Boolean,
    reduceMotion: Boolean,
    modifier: Modifier = Modifier,
    onSeekTo: (Double) -> Unit = {},
) {
    val rows = timeline.rows
    val density = LocalDensity.current
    // 用「rows 内容 + offset」当 key 而不是 timeline 对象：父级每次 recomposition
    // 重建一个内容相同的 Timeline 时不会把动画状态清掉。
    val state = remember(rows, timeline.offsetSeconds) { LyricsPanelState() }
    val heights = remember(rows) { mutableStateMapOf<Int, Float>() }

    BoxWithConstraints(modifier = modifier) {
        val viewportHeightPx = if (constraints.maxHeight == Constraints.Infinity) {
            with(density) { 600.dp.toPx() }
        } else {
            constraints.maxHeight.toFloat()
        }
        val viewportWidthPx = if (constraints.maxWidth == Constraints.Infinity) {
            with(density) { 360.dp.toPx() }
        } else {
            constraints.maxWidth.toFloat()
        }

        val padHpx = with(density) { LyricsPadH.toPx() }
        val gapPx = with(density) { LyricsRowGap.toPx() }
        val anchorY = viewportHeightPx * LyricsAnchorRatio
        val marginPx = with(density) { LyricsVisibleMargin.toPx() }
        val contentWidthPx = (viewportWidthPx - padHpx * 2f).coerceAtLeast(1f)

        // 没量过高度的行先用估计值：当前行永远锚在 anchorY，估计值只影响它上下
        // 还没进屏幕的行；等它们进屏幕被量到真实高度后，再按差值平移坐标系。
        val estimatedHeights = remember(rows, contentWidthPx, density) {
            FloatArray(rows.size) { index -> estimateRowHeightPx(rows[index], contentWidthPx, density) }
        }

        // 每一行顶部在「内容坐标」里的 y（含自己的上下内边距，行之间再留 gap）。
        val tops = FloatArray(rows.size)
        var cursorY = 0f
        for (index in rows.indices) {
            tops[index] = cursorY
            cursorY += (heights[rows[index].id] ?: estimatedHeights[index]) + gapPx
        }
        val maxScroll = if (tops.isEmpty()) 0f else tops[tops.size - 1]

        val lyricTime = timeline.lyricTimeAt(positionSeconds)
        val rawIndex = timeline.indexAt(positionSeconds)

        val latestTops = rememberUpdatedState(tops)
        val latestEstimated = rememberUpdatedState(estimatedHeights)
        val latestViewportHeight = rememberUpdatedState(viewportHeightPx)
        val latestAnchorY = rememberUpdatedState(anchorY)
        val latestMargin = rememberUpdatedState(marginPx)
        val latestMaxScroll = rememberUpdatedState(maxScroll)
        val latestRawIndex = rememberUpdatedState(rawIndex)

        // ---- 换行：更新 currentIndex，拍 lag 快照 ---------------------------------

        LaunchedEffect(rawIndex, rows, viewportHeightPx) {
            if (rows.isEmpty()) return@LaunchedEffect
            val target = rawIndex

            // 点歌词后、seek 落地前，高亮钉在被点的那一行，不被播放器的旧读数拉回去
            val lock = state.seekLockIndex
            if (lock != null) {
                if (target == lock) state.setSeekLock(null)
                return@LaunchedEffect
            }

            // 第一次（中途点进歌词页）：直接停在当前行，不做从 0 滚下来的假动画
            if (!state.initialized) {
                state.reset(target ?: 0, tops)
                state.markInitialized()
                state.updateCurrentIndex(target)
                return@LaunchedEffect
            }

            // 用户正在翻看：只更新高亮，绝不碰滚动引擎
            if (state.dragging || state.coasting || state.isBrowsing) {
                state.updateCurrentIndex(target)
                return@LaunchedEffect
            }

            if (target == state.currentIndex) return@LaunchedEffect

            val from = state.currentIndex ?: 0
            val to = target ?: 0
            if (from == to) {
                // 行号没变（同一时间点出现两行 / 回到第一行前）：只更新高亮
                state.updateCurrentIndex(target)
                return@LaunchedEffect
            }

            val now = System.nanoTime()
            // 波浪要么走得完才有意义：上一段没落地、或这一句唱不到 1.2 秒都整块走
            val untilNextLine = if (to + 1 < rows.size) rows[to + 1].start - rows[to].start else Double.MAX_VALUE
            val stepped = abs(to - from) <= 4 &&
                !state.isAnimating(now) &&
                untilNextLine >= 1.2
            val targetPos = tops.getOrElse(to) { 0f }
            val visible = computeVisibleRowIds(
                rows = rows,
                tops = tops,
                estimatedHeights = estimatedHeights,
                viewportHeightPx = viewportHeightPx,
                anchorY = anchorY,
                marginPx = marginPx,
                state = state,
                nowNanos = now,
                targetPos = targetPos,
            )
            state.transition(
                fromIndex = from,
                toIndex = to,
                tops = tops,
                visibleIds = visible,
                stepped = stepped,
                resetBrowse = true,
            )
            state.updateCurrentIndex(target)
        }

        // ---- 帧循环：只在动画 / 惯性期间跑，静止时立即停 -------------------------

        LaunchedEffect(state.loopGeneration) {
            if (!state.needsFrames(System.nanoTime())) return@LaunchedEffect
            while (true) {
                var finished = false
                withFrameNanos { nanos ->
                    state.onFrame(nanos)
                    if (!state.needsFrames(nanos)) finished = true
                }
                if (finished) break
            }
        }

        // 外观级联只属于「换行」这一下，过一会儿关掉，避免一直带延迟
        LaunchedEffect(state.staggered) {
            if (state.staggered) {
                delay(1_000L)
                state.updateStaggered(false)
            }
        }

        // ---- 拖动后 3 秒无操作：平滑回位到当前行 ----------------------------------

        val resumeToCurrentRow = rememberUpdatedState<() -> Unit>(
            newValue = {
                val now = System.nanoTime()
                val topArray = latestTops.value
                if (topArray.isNotEmpty()) {
                    val current = (state.currentIndex ?: 0).coerceIn(0, rows.size - 1)
                    val targetPos = topArray.getOrElse(current) { 0f }
                    val visible = computeVisibleRowIds(
                        rows = rows,
                        tops = topArray,
                        estimatedHeights = latestEstimated.value,
                        viewportHeightPx = latestViewportHeight.value,
                        anchorY = latestAnchorY.value,
                        marginPx = latestMargin.value,
                        state = state,
                        nowNanos = now,
                        targetPos = targetPos,
                    )
                    state.transition(
                        fromIndex = current,
                        toIndex = current,
                        tops = topArray,
                        visibleIds = visible,
                        stepped = false,
                        resetBrowse = true,
                        durationNanos = 450_000_000L,
                    )
                }
                state.updateBrowsing(false)
            },
        )
        LaunchedEffect(state.isBrowsing, state.dragging, state.coasting) {
            if (state.isBrowsing && !state.dragging && !state.coasting) {
                delay(LyricsResumeDelayMillis)
                resumeToCurrentRow.value()
            }
        }

        // seek 迟迟不落地时的兜底：1.2 秒后拔掉钉子，回到播放器报的位置
        LaunchedEffect(state.seekLockIndex) {
            val lock = state.seekLockIndex ?: return@LaunchedEffect
            delay(1_200L)
            if (state.seekLockIndex == lock) {
                state.setSeekLock(null)
                state.updateCurrentIndex(latestRawIndex.value)
            }
        }

        // ---- 触摸：竖拖浏览（阈值 ~8dp，和点击互不抢） -----------------------------

        val dragModifier = Modifier.pointerInput(state, viewportHeightPx) {
            var accumulatedTranslation = 0f
            var velocityY = 0f
            var lastEventNanos = 0L
            detectVerticalDragGestures(
                onDragStart = { _ ->
                    accumulatedTranslation = 0f
                    velocityY = 0f
                    lastEventNanos = System.nanoTime()
                    state.updateBrowsing(true)
                    state.updateStaggered(false)
                    state.beginDrag()
                },
                onDragEnd = {
                    state.endDrag(velocityY = velocityY, minVelocityPx = 60.dp.toPx())
                },
                onDragCancel = {
                    state.cancelDrag()
                },
                onVerticalDrag = { change, dragAmount ->
                    change.consume()
                    val now = System.nanoTime()
                    val dt = ((now - lastEventNanos).coerceAtLeast(1L)) / 1_000_000_000f
                    lastEventNanos = now
                    accumulatedTranslation += dragAmount
                    // 指数平滑，避免抬手瞬间的抖动把惯性速度打飞
                    velocityY = velocityY * 0.7f + (dragAmount / dt) * 0.3f
                    state.updateDrag(accumulatedTranslation, latestMaxScroll.value)
                },
            )
        }

        // ---- 点歌词：高亮钉住这一行 + seek 到 start + 0.05s ----------------------

        val handleRowClick: (LyricRow) -> Unit = { row ->
            if (!row.isInterlude) {
                val now = System.nanoTime()
                val from = state.currentIndex ?: row.id
                val topArray = latestTops.value
                if (topArray.isNotEmpty()) {
                    val targetPos = topArray.getOrElse(row.id) { 0f }
                    val visible = computeVisibleRowIds(
                        rows = rows,
                        tops = topArray,
                        estimatedHeights = latestEstimated.value,
                        viewportHeightPx = latestViewportHeight.value,
                        anchorY = latestAnchorY.value,
                        marginPx = latestMargin.value,
                        state = state,
                        nowNanos = now,
                        targetPos = targetPos,
                    )
                    // 离得近的跳转带「一行接一行」的波浪；跳太远直接整块平滑过去
                    val stepped = row.id != from &&
                        abs(row.id - from) <= 6 &&
                        !state.isAnimating(now)
                    state.setSeekLock(row.id)
                    state.updateBrowsing(false)
                    state.updateCurrentIndex(row.id)
                    state.transition(
                        fromIndex = from,
                        toIndex = row.id,
                        tops = topArray,
                        visibleIds = visible,
                        stepped = stepped,
                        resetBrowse = true,
                    )
                }
                // 多送 50ms：seek 精度有限，落点可能比这一行的开始早一点点，
                // 那样高亮会先落回上一行、过一会儿再跳回来。
                onSeekTo(timeline.playbackTimeForLyricTime(row.start + 0.05).coerceAtLeast(0.0))
            }
        }

        // 行高实测：第一次量到真实高度时也要补偿（估计值 → 实测值的差）；
        // 锚点上方行变高 / 变矮时，整体平移坐标系原点，画面不跟着跳。
        val handleHeightMeasured: (Int, Float) -> Unit = { rowId, height ->
            val old = heights[rowId] ?: estimatedHeights.getOrElse(rowId) { height }
            if (abs(old - height) > 0.5f) {
                heights[rowId] = height
                val anchorRow = state.currentIndex ?: 0
                if (rowId < anchorRow) state.shiftOrigin(height - old)
            }
        }

        val fadeBrush = remember {
            Brush.verticalGradient(
                0.00f to Color.Transparent,
                0.08f to Color.Black,
                0.80f to Color.Black,
                0.93f to Color.Black.copy(alpha = 0.55f),
                1.00f to Color.Transparent,
            )
        }

        Box(
            modifier = Modifier
                .fillMaxSize()
                .clipToBounds()
                .then(dragModifier),
        ) {
            // 上下渐隐：整块内容画完再按竖直渐变做 DstIn 遮罩（和 iOS 的 mask 一致）。
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                    .drawWithContent {
                        drawContent()
                        drawRect(brush = fadeBrush, blendMode = BlendMode.DstIn)
                    },
            ) {
                for (index in rows.indices) {
                    val row = rows[index]
                    val scroll = state.scrollFor(row.id, state.frameNanos)
                    val screenY = anchorY + tops[index] - scroll
                    val rowHeight = heights[row.id] ?: estimatedHeights[index]
                    // 屏幕外的行不渲染（位置仍参与计算，相当于占位）
                    if (screenY + rowHeight < -marginPx || screenY > viewportHeightPx + marginPx) continue

                    val relative = row.id - (state.currentIndex ?: -1)
                    key(row.id) {
                        LyricRowView(
                            row = row,
                            relative = relative,
                            isBrowsing = state.isBrowsing,
                            isPlaying = isPlaying,
                            reduceMotion = reduceMotion,
                            staggered = state.staggered,
                            lyricTime = lyricTime,
                            onTap = handleRowClick,
                            onHeightMeasured = handleHeightMeasured,
                            modifier = Modifier
                                .fillMaxWidth()
                                .offset { IntOffset(0, screenY.roundToInt()) },
                        )
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 滚动 / 拖动状态机
// ---------------------------------------------------------------------------

/**
 * 歌词滚动状态机（对标 iOS 的 LyricsMotionEngine + LyricsScroller 里的状态）。
 *
 * 只有一份简单状态：
 * - 每行只存一个 [RowLag]（换行那一刻离目标差多少像素 + 延迟 + 时长）；
 * - 每帧位置 = 目标 + 拖动偏移 + lag × (1 - ease(进度))，进度只由时间算，不积分；
 * - 拖动 / 惯性只是叠在目标上的 browseOffset，和动画完全解耦。
 *
 * 想调手感只改下面的常量或 [easeInOutCubic]，不用碰状态机。
 */
private class LyricsPanelState {

    private class RowLag(
        var lag: Float,
        val delayNanos: Long,
        val durationNanos: Long,
    )

    /** 是否已经做过第一次「直接停到当前行」（中途点进歌词页不能从 0 滚下来）。 */
    var initialized by mutableStateOf(false)
        private set

    /** 当前高亮的行下标（= 行 id）。nil = 还没到第一行。 */
    var currentIndex by mutableStateOf<Int?>(null)
        private set

    /** 用户正在拖动浏览。 */
    var isBrowsing by mutableStateOf(false)
        private set
    var dragging by mutableStateOf(false)
        private set
    var coasting by mutableStateOf(false)
        private set

    /** 这一次换行要不要做「一行接一行」的外观级联延迟。 */
    var staggered by mutableStateOf(false)
        private set

    /** 点歌词后 seek 落地前钉住的行。 */
    var seekLockIndex by mutableStateOf<Int?>(null)
        private set

    /** 每帧更新的帧时钟：composition 读它来触发逐帧重绘。 */
    var frameNanos by mutableLongStateOf(0L)
        private set

    /** 每次需要（重新）启动 withFrameNanos 循环时 +1。 */
    var loopGeneration by mutableIntStateOf(0)
        private set

    private var targetScroll = 0f
    private var browseOffset = 0f
    private var lags = HashMap<Int, RowLag>()
    private var animationStartNanos = 0L
    private var lastFrameNanos = 0L
    private var browseVelocity = 0f
    private var browseMin = 0f
    private var browseMax = 0f
    private var dragStartOffset = 0f

    // ---------------------------------------------------------------- 对外状态

    /** 某一行此刻应该用的滚动位置：目标 + 拖动偏移 + 这一行自己的滞后。 */
    fun scrollFor(rowId: Int, nowNanos: Long = frameNanos): Float {
        val base = targetScroll + browseOffset
        val lag = lags[rowId] ?: return base
        val elapsed = nowNanos - animationStartNanos - lag.delayNanos
        val progress = if (elapsed <= 0L) {
            0f
        } else {
            (elapsed.toFloat() / lag.durationNanos.coerceAtLeast(1L)).coerceAtMost(1f)
        }
        return base + lag.lag * (1f - easeInOutCubic(progress))
    }

    /** 还有行没追上目标（正在动画）。快歌判断「上一段动画走没走完」用。 */
    fun isAnimating(nowNanos: Long): Boolean = lags.values.any { lag ->
        nowNanos - animationStartNanos < lag.delayNanos + lag.durationNanos
    }

    fun needsFrames(nowNanos: Long): Boolean = coasting || isAnimating(nowNanos)

    fun markInitialized() {
        initialized = true
    }

    fun updateCurrentIndex(index: Int?) {
        currentIndex = index
    }

    fun updateBrowsing(value: Boolean) {
        isBrowsing = value
    }

    fun updateStaggered(value: Boolean) {
        staggered = value
    }

    fun setSeekLock(index: Int?) {
        seekLockIndex = index
    }

    // ---------------------------------------------------------------- 换行 / 回位

    /** 第一次进入：直接停在目标行，不做动画。 */
    fun reset(toIndex: Int, tops: FloatArray) {
        val now = System.nanoTime()
        targetScroll = tops.getOrElse(toIndex) { 0f }
        browseOffset = 0f
        browseVelocity = 0f
        lags.clear()
        animationStartNanos = now
        lastFrameNanos = 0L
        dragging = false
        coasting = false
        staggered = false
        frameNanos = now
        loopGeneration++
    }

    /**
     * 换行 / 点选：拍一张「从当前位置到新目标」的快照。
     *
     * 关键是从 [scrollFor] 读「现在实际显示的位置」——上一次动画走到哪都行，
     * 这里只拍快照，不会跳、也不会把偏差累加进去。
     */
    fun transition(
        fromIndex: Int,
        toIndex: Int,
        tops: FloatArray,
        visibleIds: IntArray,
        stepped: Boolean,
        resetBrowse: Boolean,
        durationNanos: Long = LyricsMoveDurationNanos,
    ) {
        // 帧循环停着时 frameNanos 可能停在几十秒前，先把时钟对到当下再拍快照
        val now = System.nanoTime()
        frameNanos = now
        val target = tops.getOrElse(toIndex) { 0f }
        val origin = toIndex.coerceAtLeast(0)
        val movingForward = toIndex >= fromIndex

        val next = HashMap<Int, RowLag>(visibleIds.size)
        for (rowId in visibleIds) {
            val current = scrollFor(rowId, now)
            val lag = current - target
            // 「目标行自己先走，下面的行再一行接一行跟上来」；往回跳时反过来
            val rank = if (movingForward) {
                (rowId - origin).coerceAtLeast(0)
            } else {
                (origin - rowId).coerceAtLeast(0)
            }
            val clampedRank = min(rank, LyricsWaveMaxRank)
            next[rowId] = RowLag(
                lag = lag,
                delayNanos = if (stepped) clampedRank * LyricsWaveStepNanos else 0L,
                durationNanos = if (stepped) {
                    durationNanos + clampedRank * LyricsWaveRankExtraNanos
                } else {
                    durationNanos
                },
            )
        }

        if (resetBrowse) {
            // 点选 / 回位时把浏览偏移、惯性一起收回，否则动画结束后整页还偏着
            browseOffset = 0f
            browseVelocity = 0f
            coasting = false
        }
        targetScroll = target
        lags = next
        animationStartNanos = now
        staggered = stepped
        lastFrameNanos = 0L
        loopGeneration++
    }

    /** 锚点上方有行更新了实测高度：坐标系整体平移，画面不动。 */
    fun shiftOrigin(delta: Float) {
        if (abs(delta) < 0.01f) return
        targetScroll += delta
        for (lag in lags.values) lag.lag += delta
        frameNanos = System.nanoTime()
    }

    // ---------------------------------------------------------------- 帧循环

    fun onFrame(nanos: Long) {
        val dtSeconds = if (lastFrameNanos == 0L) {
            0f
        } else {
            ((nanos - lastFrameNanos) / 1_000_000_000f).coerceIn(0f, 0.1f)
        }
        lastFrameNanos = nanos

        if (dtSeconds > 0f) {
            if (coasting) advanceMomentum(dtSeconds)
            if (lags.isNotEmpty()) {
                val iterator = lags.entries.iterator()
                while (iterator.hasNext()) {
                    val lag = iterator.next().value
                    if (nanos - animationStartNanos >= lag.delayNanos + lag.durationNanos) {
                        iterator.remove()
                    }
                }
            }
        }
        frameNanos = nanos
    }

    // ---------------------------------------------------------------- 拖动 / 惯性

    fun beginDrag() {
        dragging = true
        coasting = false
        browseVelocity = 0f
        dragStartOffset = browseOffset
        frameNanos = System.nanoTime()
    }

    /** 手指下拉 / 上推 1:1 跟手：内容跟着手指走，所以是 dragStartOffset - translation。 */
    fun updateDrag(translationY: Float, maxPos: Float) {
        setBrowseRange(maxPos)
        browseOffset = (dragStartOffset - translationY).coerceIn(browseMin, browseMax)
        frameNanos = System.nanoTime()
    }

    private fun setBrowseRange(maxPos: Float) {
        val lower = -targetScroll
        val upper = maxPos - targetScroll
        browseMin = min(lower, upper)
        browseMax = max(lower, upper)
    }

    fun endDrag(velocityY: Float, minVelocityPx: Float) {
        dragging = false
        if (abs(velocityY) > minVelocityPx) {
            coasting = true
            browseVelocity = -velocityY
            lastFrameNanos = 0L
            loopGeneration++
        } else {
            coasting = false
            browseVelocity = 0f
        }
    }

    fun cancelDrag() {
        dragging = false
        coasting = false
        browseVelocity = 0f
    }

    /** 惯性：速度指数衰减（每帧乘 e^-3.2·dt），碰到上下边界或速度足够小就停。 */
    private fun advanceMomentum(dtSeconds: Float) {
        val velocity = browseVelocity * exp(-dtSeconds * 3.2f)
        val proposed = browseOffset + velocity * dtSeconds
        val clamped = proposed.coerceIn(browseMin, browseMax)
        browseOffset = clamped
        if (clamped != proposed || abs(velocity) < 20f) {
            coasting = false
            browseVelocity = 0f
        } else {
            browseVelocity = velocity
        }
    }
}

// ---------------------------------------------------------------------------
// 一行
// ---------------------------------------------------------------------------

@Composable
private fun LyricRowView(
    row: LyricRow,
    /** 相对当前行的位置：负数唱过了，0 正在唱，正数还没唱。 */
    relative: Int,
    isBrowsing: Boolean,
    isPlaying: Boolean,
    reduceMotion: Boolean,
    staggered: Boolean,
    lyricTime: Double,
    onTap: (LyricRow) -> Unit,
    onHeightMeasured: (Int, Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val isCurrent = relative == 0

    // ---- 随距离变化的外观 ------------------------------------------------------
    val targetScale = when {
        // 减弱动态效果：不做缩放，保持整行原大小
        reduceMotion -> 1f
        row.isInterlude -> if (isCurrent) 1f else 0.5f
        isCurrent -> 1f
        isBrowsing -> 0.96f
        else -> 0.93f
    }
    val targetAlpha = when {
        row.isInterlude -> if (isCurrent) 1f else 0f
        isCurrent -> 1f
        isBrowsing -> 0.9f
        // Apple Music：已唱过的行更快淡出让位
        relative < 0 -> if (relative == -1) 0.42f else 0.20f
        // 下面这几行是给眼睛提前看下一句的，必须还能读出来
        else -> max(0.34f, 0.82f - 0.10f * (relative - 1))
    }
    val blurSupported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
    val targetBlur = if (!blurSupported || reduceMotion || row.isInterlude || isCurrent || isBrowsing) {
        0f
    } else if (relative < 0) {
        min(1.0f + 0.7f * (abs(relative) - 1), 3.2f)
    } else {
        min(0.6f + 0.45f * (abs(relative) - 1), 2.4f)
    }

    // 和位置波浪同一套节拍：当前行先走，下面的行逐行接上；往回跳时不加延迟
    val cascadeDelayMillis = if (staggered && !reduceMotion && relative >= 0) {
        min(relative, LyricsWaveMaxRank) * (LyricsWaveStepNanos / 1_000_000L).toInt()
    } else {
        0
    }
    val appearanceSpec: AnimationSpec<Float> = if (reduceMotion) {
        snap<Float>()
    } else {
        tween<Float>(
            durationMillis = (LyricsMoveDurationNanos / 1_000_000L).toInt(),
            delayMillis = cascadeDelayMillis,
        )
    }
    val rowScale by animateFloatAsState(
        targetValue = targetScale,
        animationSpec = appearanceSpec,
        label = "lyricRowScale",
    )
    val rowAlpha by animateFloatAsState(
        targetValue = targetAlpha,
        animationSpec = appearanceSpec,
        label = "lyricRowAlpha",
    )
    val blurRadius by animateFloatAsState(
        targetValue = targetBlur,
        animationSpec = appearanceSpec,
        label = "lyricRowBlur",
    )

    val interaction = remember { MutableInteractionSource() }

    Box(
        modifier = modifier
            .graphicsLayer {
                scaleX = rowScale
                scaleY = rowScale
                this.alpha = rowAlpha
                transformOrigin = TransformOrigin(0f, 0.5f)
            }
            .then(
                if (blurSupported && blurRadius > 0.05f) {
                    Modifier.blur(blurRadius.dp)
                } else {
                    Modifier
                },
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = !row.isInterlude,
            ) {
                onTap(row)
            }
            // 放在 padding 外面：量到的是「含行内边距」的真实行高
            .onGloballyPositioned { coordinates ->
                onHeightMeasured(row.id, coordinates.size.height.toFloat())
            }
            .padding(horizontal = LyricsPadH, vertical = LyricsPadV),
    ) {
        if (row.isInterlude) {
            // 间奏 / 前奏：三个点随时间依次点亮，轻微呼吸，快结束时缩小淡出
            InterludeDots(
                row = row,
                isPlaying = isPlaying,
                lyricTime = lyricTime,
                modifier = Modifier.heightIn(min = 44.dp),
            )
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                LyricFlowRow(
                    tokens = row.tokens,
                    lyricTime = lyricTime,
                    relative = relative,
                )
                if (row.translation.isNotEmpty()) {
                    Text(
                        text = row.translation,
                        color = Color.White.copy(alpha = if (isCurrent || isBrowsing) 0.72f else 0.4f),
                        fontSize = 19.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 一行里的逐字换行布局 + 扫光
// ---------------------------------------------------------------------------

/**
 * 逐字歌词的换行布局。
 *
 * 每个字是独立视图（才能各自带遮罩），所以不能交给 Text 自己排版；这里自己做：
 * 不可断的单元（一个英文单词的几个音节）整体换行，中文每个字之后都可以断，
 * 单词之间补一个固定宽度的空格。和 iOS 的 LyricFlowLayout 一致。
 */
@Composable
private fun LyricFlowRow(
    tokens: List<LyricToken>,
    lyricTime: Double,
    relative: Int,
    modifier: Modifier = Modifier,
) {
    if (tokens.isEmpty()) return
    val density = LocalDensity.current
    val spaceWidthPx = with(density) { 9.dp.toPx() }
    val lineSpacingPx = with(density) { 2.dp.toPx() }
    // 只有当前行和相邻一行需要「扫光」那一层，别的行只画纯文字
    val withFill = abs(relative) <= 1
    val progressBase = when {
        relative < 0 -> 1f  // 唱过的行整行点亮
        relative > 0 -> 0f  // 还没唱的行不点亮
        else -> -1f         // 当前行：每个字用自己的时间
    }

    Layout(
        modifier = modifier,
        content = {
            for (token in tokens) {
                val progress = if (progressBase >= 0f) {
                    progressBase
                } else {
                    token.progressAt(lyricTime).toFloat()
                }
                TokenView(
                    token = token,
                    progress = progress,
                    withFill = withFill,
                )
            }
        },
    ) { measurables, constraints ->
        val placeables = measurables.map { it.measure(Constraints()) }
        val count = placeables.size
        if (count == 0) {
            layout(0, 0) {}
        } else {
            val limit = if (constraints.hasBoundedWidth) constraints.maxWidth.toFloat() else Float.MAX_VALUE
            val xs = FloatArray(count)
            val ys = FloatArray(count)
            var x = 0f
            var y = 0f
            var rowHeight = 0f
            var maxX = 0f
            var index = 0
            while (index < count) {
                // 收集一个不可断的单元：从 index 一直到第一个允许换行的位置
                var end = index
                var unitWidth = 0f
                while (true) {
                    unitWidth += placeables[end].width
                    if (tokens[end].breakAfter || end == count - 1) break
                    end++
                }
                val trailing = if (tokens[end].spaceAfter) spaceWidthPx else 0f
                if (x > 0f && x + unitWidth > limit + 0.5f) {
                    x = 0f
                    y += rowHeight + lineSpacingPx
                    rowHeight = 0f
                }
                var cursor = x
                for (i in index..end) {
                    xs[i] = cursor
                    ys[i] = y
                    cursor += placeables[i].width
                    rowHeight = max(rowHeight, placeables[i].height.toFloat())
                }
                maxX = max(maxX, x + unitWidth)
                x += unitWidth + trailing
                index = end + 1
            }
            val width = if (constraints.hasBoundedWidth) constraints.maxWidth else maxX.roundToInt()
            val unboundedHeight = (y + rowHeight).roundToInt()
            val height = if (constraints.hasBoundedHeight) {
                min(unboundedHeight, constraints.maxHeight)
            } else {
                unboundedHeight
            }
            layout(width, height) {
                for (i in 0 until count) {
                    placeables[i].place(IntOffset(xs[i].roundToInt(), ys[i].roundToInt()))
                }
            }
        }
    }
}

/**
 * 一个字：先画底色（白 32%），再用 [lyricSweepMask] 叠一层白色文字，
 * 裁剪宽度按这个字自己的进度从左往右扫。
 */
@Composable
private fun TokenView(
    token: LyricToken,
    progress: Float,
    withFill: Boolean,
    modifier: Modifier = Modifier,
) {
    Box(modifier = modifier) {
        Text(
            text = token.text,
            color = Color.White.copy(alpha = 0.32f),
            fontSize = 32.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
            softWrap = false,
        )
        if (withFill && progress > 0f) {
            Text(
                text = token.text,
                color = Color.White,
                fontSize = 32.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                softWrap = false,
                modifier = Modifier.lyricSweepMask(progress),
            )
        }
    }
}

/**
 * 带羽化边缘的从左到右揭开（对标 iOS 的 SoftEdgeMask）。
 *
 * 边缘位置 = progress * (1 + feather)：progress = 0 时羽化带还在字的左边外面，
 * progress = 1 时已经整个移出右边，所以两端都不会残留半透明。
 * 用离屏图层 + DstIn 水平渐变遮罩实现，只影响这一层文字，不会影响底色。
 */
private fun Modifier.lyricSweepMask(progress: Float): Modifier =
    this
        .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
        .drawWithContent {
            drawContent()
            val p = progress.coerceIn(0f, 1f)
            if (p >= 1f) return@drawWithContent
            val feather = 0.42f
            val edge = p * (1f + feather)
            val solid = (edge - feather).coerceIn(0f, 1f)
            val clear = edge.coerceIn(0f, 1f)
            drawRect(
                brush = Brush.horizontalGradient(
                    0f to Color.White,
                    solid to Color.White,
                    clear to Color.Transparent,
                    1f to Color.Transparent,
                ),
                blendMode = BlendMode.DstIn,
            )
        }

// ---------------------------------------------------------------------------
// 间奏：三个依次点亮的点
// ---------------------------------------------------------------------------

@Composable
private fun InterludeDots(
    row: LyricRow,
    isPlaying: Boolean,
    lyricTime: Double,
    modifier: Modifier = Modifier,
) {
    val total = (row.end - row.start).coerceAtLeast(0.1)
    val fraction = ((lyricTime - row.start) / total).coerceIn(0.0, 1.0)
    val remaining = row.end - lyricTime

    // 进场：刚进入间奏时从小点弹出来（缓出），而不是和上一句同时突然出现
    val enterT = ((lyricTime - row.start) / 0.45).coerceIn(0.0, 1.0)
    val enter = 1.0 - (1.0 - enterT) * (1.0 - enterT) * (1.0 - enterT)
    // 退场：最后 0.6 秒整体缩小淡出，给下一句让位；间奏很短时进退场各占一半
    val exitSpan = min(0.6, total / 2.0)
    val exit = smoothstep((remaining / exitSpan).coerceIn(0.0, 1.0).toFloat()).toDouble()
    val envelope = min(enter, exit).toFloat()
    val angleUnit = 2.0 * PI / 2.4

    Canvas(
        modifier = modifier
            .width(51.dp)
            .height(44.dp)
            .graphicsLayer {
                alpha = envelope
                scaleX = 0.4f + 0.6f * envelope
                scaleY = 0.4f + 0.6f * envelope
                transformOrigin = TransformOrigin(0f, 0.5f)
            },
    ) {
        val dotRadius = 5.5.dp.toPx()
        val gap = 9.dp.toPx()
        val centerY = size.height / 2f
        val fractionF = fraction.toFloat()
        for (index in 0 until 3) {
            // 三个点依次被点亮：每个点内部用 smoothstep，亮起过程是连续的
            val raw = (fractionF * 3f - index).coerceIn(0f, 1f)
            val lit = raw * raw * (3f - 2f * raw)
            // 呼吸带相位差，三个点像波一样依次起伏；暂停时不再呼吸
            val phase = if (isPlaying) lyricTime * angleUnit - index * 0.7 else -index * 0.7
            val breathe = (1.0 + 0.12 * lit * sin(phase)).toFloat()
            val dotScale = (0.88f + 0.14f * lit) * breathe
            val offsetY = 1.5.dp.toPx() * lit * sin(phase).toFloat()
            val centerX = dotRadius + index * (dotRadius * 2f + gap)
            drawCircle(
                color = Color.White.copy(alpha = 0.28f + 0.72f * lit),
                radius = dotRadius * dotScale,
                center = Offset(centerX, centerY - offsetY),
            )
        }
    }
}

// ---------------------------------------------------------------------------
// 纯函数
// ---------------------------------------------------------------------------

private const val LyricsMoveDurationNanos = 420_000_000L
private const val LyricsWaveStepNanos = 130_000_000L
private const val LyricsWaveRankExtraNanos = 12_000_000L
private const val LyricsWaveMaxRank = 6

/**
 * easeInOutCubic：起步慢、中段快、收尾慢，**没有回弹**。
 *
 * 不能用 easeOut（起步就冲出去）：那样一行 80% 的路程都挤在前 0.1 秒里，
 * 看着就是「一瞬间弹上去」，波浪也显得生硬。这里要的是「慢慢升起来」。
 */
private fun easeInOutCubic(progress: Float): Float {
    val p = progress.coerceIn(0f, 1f)
    return if (p < 0.5f) {
        4f * p * p * p
    } else {
        val q = -2f * p + 2f
        1f - q * q * q / 2f
    }
}

private fun smoothstep(value: Float): Float {
    val t = value.coerceIn(0f, 1f)
    return t * t * (3f - 2f * t)
}

/**
 * 找一次跳转前后出现在屏幕（含上下缓冲区）里的行 id，只给它们挂动画快照。
 * 「现在的位置（含还没走完的滞后）」和「跳转后的位置」任意一边在屏幕附近都算可见。
 */
private fun computeVisibleRowIds(
    rows: List<LyricRow>,
    tops: FloatArray,
    estimatedHeights: FloatArray,
    viewportHeightPx: Float,
    anchorY: Float,
    marginPx: Float,
    state: LyricsPanelState,
    nowNanos: Long,
    targetPos: Float,
): IntArray {
    if (rows.isEmpty()) return IntArray(0)
    val result = ArrayList<Int>(12)
    for (index in rows.indices) {
        val top = tops.getOrElse(index) { 0f }
        val rowHeight = estimatedHeights.getOrElse(index) { 120f }
        val y1 = anchorY + top - state.scrollFor(rows[index].id, nowNanos)
        val y2 = anchorY + top - targetPos
        val visibleNow = y1 + rowHeight > -marginPx && y1 < viewportHeightPx + marginPx
        val visibleAfter = y2 + rowHeight > -marginPx && y2 < viewportHeightPx + marginPx
        if (visibleNow || visibleAfter) result.add(rows[index].id)
    }
    return result.toIntArray()
}

/**
 * 没量到真实高度之前的行高估计：按 32sp 粗体字宽估出折行数，再加行内边距
 * 和翻译行。误差只在「没进过屏幕的行」上，进屏幕后会被 [onGloballyPositioned]
 * 的实测值替换并补偿坐标系。
 */
private fun estimateRowHeightPx(row: LyricRow, contentWidthPx: Float, density: Density): Float {
    val padVpx = with(density) { LyricsPadV.toPx() }
    if (row.isInterlude) {
        return with(density) { 44.dp.toPx() } + padVpx * 2f
    }
    val fontSizePx = with(density) { 32.sp.toPx() }
    val lineHeightPx = fontSizePx * 1.3f
    val spaceWidthPx = with(density) { 9.dp.toPx() }
    var lines = 1
    var x = 0f
    for (token in row.tokens) {
        val tokenWidth = estimateTextWidthPx(token.text, fontSizePx)
        if (x > 0f && x + tokenWidth > contentWidthPx) {
            lines++
            x = tokenWidth
        } else {
            x += tokenWidth
        }
        if (token.spaceAfter) x += spaceWidthPx
    }
    var height = lines * lineHeightPx + padVpx * 2f
    if (row.translation.isNotEmpty()) {
        height += with(density) { 19.sp.toPx() * 1.35f + 8.dp.toPx() }
    }
    return height
}

/** 粗估一段文字在 32sp 粗体下的宽度：CJK 约一个字宽，拉丁字母约 0.56 字宽。 */
private fun estimateTextWidthPx(text: String, fontSizePx: Float): Float {
    var width = 0f
    var index = 0
    while (index < text.length) {
        val codePoint = text.codePointAt(index)
        width += if (isCjkForEstimate(codePoint)) fontSizePx else fontSizePx * 0.56f
        index += Character.charCount(codePoint)
    }
    return width
}

private fun isCjkForEstimate(codePoint: Int): Boolean = when (codePoint) {
    in 0x2E80..0x9FFF,
    in 0xF900..0xFAFF,
    in 0xFF00..0xFFEF,
    in 0x20000..0x2FA1F,
    -> true

    else -> false
}
