import SwiftUI
import Observation
import TonicCore
#if os(iOS)
import UIKit
import QuartzCore
#elseif os(macOS)
import AppKit
#endif

/// 一行歌词的版式常量。
///
/// 行间距不再是「行与行之间一段空白」，而是**每一行自己带上下内边距**：
/// 这样相邻两行的可点击区域是首尾相接的，点在两句之间的空隙里也算点中，
/// 按下时的底色（Apple Music 的圆角高亮）也有地方画。
/// `LyricRowView`、`LyricRowMetrics`、`LyricsScroller` 三处必须用同一组数，否则量出来的高度和画出来的对不上。
private enum LyricsLayout {
    static let padH: CGFloat = 12
    static let padV: CGFloat = 12
    /// 行与行之间额外的缝隙（内边距已经占了 2 × padV）。
    static let gap: CGFloat = 2
}

/// 动态歌词，照着 Apple Music 做。
///
/// **滚动与逐行级联波浪（独立物理引擎，不与手势打架）**
/// 不用 `ScrollView` + `scrollTo`，也不用 SwiftUI 的 `.animation(.delay(...))`——后者把状态藏在黑盒动画里，
/// 用户在波浪中途伸手滑歌词时会和隐式延迟动画「打架」（卡顿或瞬移）。
/// 这里把每一行的位置拆成两层：`screenY(i) = anchorY + tops[i] - scrollPosition + waveOffset(i)`，
/// 由 `LyricsMotionEngine` 在显示帧回调里统一驱动：
/// - 播放换行 / 点选近处歌词时，可见行按顺序延迟启动各自独立的弹簧，形成「一行接一行往上涌」的 Apple Music 波浪；
/// - 用户一旦触碰或拖动，`scrollPosition` 立刻 1:1 跟手，未走完的波浪延迟清零并平滑收敛，绝不跳变、绝不打架；
/// - 静止时显示链路自动暂停，零 CPU 开销。
///
/// **时间从哪来**
/// 不用 `AudioPlayer.elapsed`（0.25 秒才跳一次）。当前行由 ~60Hz 的循环直接问 `AVPlayer`
/// 要精确时间算出来；当前这一行的逐字高亮用 `TimelineView(.animation)` 逐帧重算，
/// 速度完全由每个字自己的 `s/e` 决定。服务端的 `offset_ms` 在 `LyricsTimeline` 里统一加上。
///
/// **性能**
/// - 屏幕外的行不渲染（只留一个占位）；
/// - 只有当前行和相邻一行的字才有「扫光」那一层，其余行是纯文字；
/// - 整页不读 `elapsed`，只有当前行订阅它，所以不会每 0.25 秒整页重绘；
/// - `LyricRowView` 实现了 `Equatable`，物理帧只更新 `.offset`，不重算文字排版。
struct LyricsScroller: View {
    let timeline: LyricsTimeline
    let player: AudioPlayer
    /// 用户是否正在竖向拖动歌词。外层播放页据此锁住横向翻页，避免斜着滑时页面跟着晃。
    @Binding var isDraggingLyrics: Bool

    @State private var currentIndex: Int?
    /// 每行实测高度（行 id → 高度）。没测过的先用估计值——`measurementLayer` 会在载入后一次性量齐。
    @State private var heights: [Int: CGFloat] = [:]
    /// 独立的滚动与逐行波浪物理引擎。
    @State private var motion = LyricsMotionEngine()
    @State private var isBrowsing = false
    @State private var resumeTask: Task<Void, Never>?
    /// 这次换行要不要做外观（缩放 / 透明度 / 模糊）的级联延迟。
    @State private var staggered = true
    @State private var staggerReset: Task<Void, Never>?
    /// 已经为哪一份歌词重置过状态。重置放在 `follow()` 开头而不是 `onChange(of: identity)`：
    /// 后者和 `.task(id:)` 谁先谁后没有保证，晚了会把 `follow` 刚设好的 `currentIndex` 又清成 nil。
    @State private var preparedIdentity: UUID?
    /// 最近一次「按停惯性」的手指是什么时候落下的。那一下抬手不能当成点击——否则用户只是想让歌词停下来，
    /// 却被当成点了某一句，整首歌跳过去。
    @State private var momentumStoppedAt: Date?
    /// 刚点过某一句、seek 还没落地的这段时间，高亮钉在被点的那一行（见 `resolvedIndex`）。
    @State private var seekLock: SeekLock?
    /// 缓存当前容器高度，供 `advance` / `select` 计算可见行范围。
    @State private var viewportHeight: CGFloat = 600
    /// 触碰按下追踪（iOS 用来在落指瞬间按停惯性；macOS 用来处理鼠标拖拽）。
    @State private var isTouchDown = false
    #if os(macOS)
    @State private var macDidEngage = false
    #endif
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// App 内「忽略系统减弱动态效果」开关（设置 → 播放，默认开）。
    private let ignoreSystemReduceMotion: Bool

    /// 实际生效的「减弱动态效果」：系统开了、并且 App 内没忽略时才为 true。
    ///
    /// 系统的 `accessibilityReduceMotion` 是**只读**环境值，没法用 `.environment` 覆盖，
    /// 所以在这里自己合成，再显式传给每一行。
    private var reduceMotion: Bool {
        systemReduceMotion && !ignoreSystemReduceMotion
    }

    private static let anchorRatio: CGFloat = 0.22
    private static let sidePadding: CGFloat = 30

    init(
        timeline: LyricsTimeline,
        player: AudioPlayer,
        isDraggingLyrics: Binding<Bool> = .constant(false),
        ignoreSystemReduceMotion: Bool = false
    ) {
        self.timeline = timeline
        self.player = player
        self._isDraggingLyrics = isDraggingLyrics
        self.ignoreSystemReduceMotion = ignoreSystemReduceMotion
    }

    /// 点击跳转后钉住的那一行。
    private struct SeekLock {
        let index: Int
        let at: Date
        /// 播放器已经报到「和被点的行同一时刻开唱」的位置了。
        var matched = false
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width - Self.sidePadding * 2, 1)
            let tops = rowTops()
            let maxPos = tops.last ?? 0

            ZStack(alignment: .topLeading) {
                ForEach(timeline.rows) { row in
                    rowView(row, tops: tops, width: width, height: geo.size.height)
                }
            }
            .background(alignment: .topLeading) { measurementLayer(width: width) }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .mask(edgeFade)
            .contentShape(Rectangle())
            .modifier(lyricsScrollInteraction(maxPos: maxPos))
            .background { scrollCatcher(maxPos: maxPos) }
            .task(id: timeline.identity) { await follow() }
            .onAppear { viewportHeight = geo.size.height }
            .onChange(of: geo.size.height) { _, newHeight in
                viewportHeight = newHeight
            }
            .onChange(of: geo.size.width) { heights = [:] }
            .onChange(of: touching) {
                if !touching { recoverIfTouchCancelled() }
            }
            .onDisappear {
                resumeTask?.cancel()
                staggerReset?.cancel()
                // 翻页走开（或被系统打断）时直接停掉显示链路并复位，不留挂起的任务。
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    let resetTops = rowTops()
                    let cur = min(currentIndex ?? 0, max(resetTops.count - 1, 0))
                    motion.reset(to: resetTops.indices.contains(cur) ? resetTops[cur] : 0)
                    momentumStoppedAt = nil
                    seekLock = nil
                    isBrowsing = false
                    isDraggingLyrics = false
                    isTouchDown = false
                    #if os(macOS)
                    macDidEngage = false
                    #endif
                }
            }
        }
    }

    // MARK: - 交互绑定（iOS 原生 UIPanGestureRecognizer 抢占竖滑，彻底锁死外层卡片）

    private func lyricsScrollInteraction(maxPos: CGFloat) -> some ViewModifier {
        #if os(iOS)
        IOSLyricsScrollModifier(
            panGesture: LyricsPanGesture(
                onBegan: { handleDragBegan() },
                onChanged: { translationY in
                    motion.updateDrag(translationY: translationY, minPos: 0, maxPos: maxPos)
                },
                onEnded: { velocityY in
                    handleDragEnded(velocityY: velocityY, maxPos: maxPos)
                },
                onCancelled: {
                    handleDragCancelled()
                }
            ),
            touchDownGesture: iosTouchDownGesture
        )
        #else
        MacLyricsScrollModifier(dragGesture: macDragGesture(maxPos: maxPos))
        #endif
    }

    // MARK: - 摆位置

    private func estimatedHeight(of row: LyricRow) -> CGFloat {
        // 量过的是含内边距的真实高度；没量过的估计值也要带上内边距，量完前后不至于差一截
        heights[row.id] ?? ((row.isInterlude ? 44 : 80) + LyricsLayout.padV * 2)
    }

    /// 每一行顶部在「内容坐标」里的 y。
    private func rowTops() -> [CGFloat] {
        var result: [CGFloat] = []
        result.reserveCapacity(timeline.rows.count)
        var y: CGFloat = 0
        for row in timeline.rows {
            result.append(y)
            y += estimatedHeight(of: row) + LyricsLayout.gap
        }
        return result
    }

    /// 记录实测行高；如果变高/变矮的行位于当前锚点上方，同步平移坐标系原点，避免画面跳动。
    private func recordHeight(_ newHeight: CGFloat, for row: LyricRow) {
        let oldHeight = estimatedHeight(of: row)
        guard abs((heights[row.id] ?? 0) - newHeight) > 0.5 else { return }

        let oldTops = rowTops()
        let anchorID: Int?
        if isBrowsing {
            anchorID = nearestRowIndex(to: motion.scrollPosition, tops: oldTops)
        } else {
            anchorID = currentIndex
        }

        heights[row.id] = newHeight
        let dh = newHeight - oldHeight
        if let anchorID, row.id < anchorID {
            motion.shiftCoordinateOrigin(by: dh)
        }
    }

    /// 找距离某个内容坐标 `pos` 最近的行索引。
    private func nearestRowIndex(to pos: CGFloat, tops: [CGFloat]) -> Int {
        guard !tops.isEmpty else { return 0 }
        var best = 0
        var bestDist = abs(tops[0] - pos)
        for i in 1..<tops.count {
            let d = abs(tops[i] - pos)
            if d < bestDist {
                best = i
                bestDist = d
            }
        }
        return best
    }

    /// 计算一次跳转前后会出现在屏幕（含上下缓冲区）里的行 id，只给它们挂物理波浪。
    private func visibleRowIDs(tops: [CGFloat], fromPos: CGFloat, toPos: CGFloat) -> [Int] {
        let anchorY = viewportHeight * Self.anchorRatio
        let margin: CGFloat = 340
        var ids: [Int] = []
        for row in timeline.rows {
            let rowHeight = estimatedHeight(of: row)
            let y1 = anchorY + tops[row.id] - fromPos + motion.waveOffset(for: row.id)
            let y2 = anchorY + tops[row.id] - toPos
            let vis1 = y1 + rowHeight > -margin && y1 < viewportHeight + margin
            let vis2 = y2 + rowHeight > -margin && y2 < viewportHeight + margin
            if vis1 || vis2 {
                ids.append(row.id)
            }
        }
        return ids
    }

    @ViewBuilder
    private func rowView(_ row: LyricRow, tops: [CGFloat], width: CGFloat, height: CGFloat) -> some View {
        let anchorY = height * Self.anchorRatio
        let screenY = anchorY + tops[row.id] - motion.scrollPosition + motion.waveOffset(for: row.id)
        let rowHeight = estimatedHeight(of: row)
        let isVisible = screenY + rowHeight > -300 && screenY < height + 300
        let relative = row.id - (currentIndex ?? -1)
        // 行自己带左右内边距：文字仍然落在 `sidePadding` 那条线上，多出来的部分是按下时底色的边
        let fullWidth = width + LyricsLayout.padH * 2

        Group {
            if isVisible {
                LyricRowView(
                    row: row,
                    relative: relative,
                    isBrowsing: isBrowsing,
                    staggered: staggered,
                    reduceMotion: reduceMotion,
                    player: player,
                    offset: timeline.offset,
                    onTap: { select(row) }
                )
                .equatable()
                .frame(width: fullWidth, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                    recordHeight(newHeight, for: row)
                }
            } else {
                Color.clear.frame(width: fullWidth, height: rowHeight)
            }
        }
        // 位置完全由 LyricsMotionEngine 逐帧给出，不挂隐式动画，彻底杜绝与手势打架。
        .offset(x: Self.sidePadding - LyricsLayout.padH, y: screenY)
    }

    /// 一次性把所有行的高度量出来。
    ///
    /// 以前只有进了屏幕的行才会被量，没量过的按估算值摆。于是边播边有新行进屏幕、被量到真实高度，
    /// 它下面所有行的位置就跟着变一下——长音里盯着看是一卡一卡的；快速翻到底时更明显。
    /// 量完（每行都有了高度）这一层就整个拆掉，之后不占任何开销。
    @ViewBuilder
    private func measurementLayer(width: CGFloat) -> some View {
        let unmeasured = timeline.rows.filter { heights[$0.id] == nil }
        if !unmeasured.isEmpty {
            ZStack(alignment: .topLeading) {
                ForEach(unmeasured) { row in
                    LyricRowMetrics(row: row)
                        .frame(width: width + LyricsLayout.padH * 2, alignment: .topLeading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                            recordHeight(newHeight, for: row)
                        }
                }
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: - 跟随播放

    /// 逐帧问播放器要时间，算出当前行；变了才写 state，所以不会让整页每帧重绘。
    private func follow() async {
        if preparedIdentity != timeline.identity {
            preparedIdentity = timeline.identity
            heights = [:]
            isBrowsing = false
            isDraggingLyrics = false
            isTouchDown = false
            #if os(macOS)
            macDidEngage = false
            #endif
            momentumStoppedAt = nil
            seekLock = nil
            currentIndex = nil
            motion.reset(to: 0)
        }

        var isFirst = true
        while !Task.isCancelled {
            let index = resolvedIndex(timeline.index(at: player.playbackTime()))
            if isFirst || index != currentIndex {
                advance(to: index, animated: !isFirst)
                isFirst = false
            }
            try? await Task.sleep(for: .milliseconds(player.isPlaying ? 16 : 100))
        }
    }

    /// 在播放器报的行上叠一层「点击钉住」。
    ///
    /// 点一句歌词 → 立刻把高亮切到那一行 → 再 `seek`。`seek` 是异步的，落地前播放器报的可能还是旧位置；
    /// 逐帧跟随的循环要是照单全收，高亮会先弹回旧行、等 `seek` 落地再跳回来——看上去就是「没跟上」。
    /// 所以点完之后的一小段时间里，以被点的那一行为准：
    /// - 播放器报到这一行 → 钉子拔掉，交还给播放器；
    /// - 播放器报的行和被点的行是**同一时刻开唱**的（对唱 / 和声两行同 start）→ 继续按被点的算，
    ///   否则点了上面那句，高亮会跑到下面那句去；
    /// - 都不是：最多钉 1.2 秒（seek 迟迟不落地时的兜底），过了就信播放器。
    private func resolvedIndex(_ raw: Int?) -> Int? {
        guard var lock = seekLock else { return raw }
        let rows = timeline.rows

        if let raw, raw == lock.index {
            seekLock = nil
            return raw
        }
        if let raw, rows.indices.contains(raw), rows.indices.contains(lock.index),
           rows[raw].start == rows[lock.index].start {
            lock.matched = true
            seekLock = lock
            return lock.index
        }
        if !lock.matched, Date().timeIntervalSince(lock.at) < 1.2 {
            return lock.index
        }
        seekLock = nil
        return raw
    }

    private func advance(to index: Int?, animated: Bool) {
        let tops = rowTops()
        guard !tops.isEmpty else {
            currentIndex = index
            return
        }
        let old = min(currentIndex ?? 0, tops.count - 1)
        let new = min(index ?? 0, tops.count - 1)

        // 用户正在翻看：只更新高亮，绝不碰滚动引擎，两股力彻底隔离。
        if isBrowsing {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { currentIndex = index }
            return
        }

        if !animated {
            // 第一次（中途点进歌词页）直接停在当前行，不要动画
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                staggered = false
                currentIndex = index
            }
            motion.reset(to: tops[new])
            return
        }

        // 波浪负责「一行接一行」的结构感：即使系统开了「减弱动态效果」也要保留，
        // 只走克制版（步进 ×0.65、临界阻尼不弹，见 `transitionTo` 的 `quiet` 参数）。
        //
        // 但波浪要么走得完才有意义：上一波浪还没落地、或者这一句本身只唱不到 1 秒
        // （快歌 / 说唱），再叠一层级联会让下面几行被延迟反复「重新武装」、偏移累加，
        // 最后被顶出屏幕消失、等慢下来又冒回来。这两种情况退回整块平滑弹簧，先跟上播放。
        let rows = timeline.rows
        let untilNextLine: TimeInterval = {
            guard rows.indices.contains(new) else { return .infinity }
            guard new + 1 < rows.count else { return .infinity }
            return rows[new + 1].start - rows[new].start
        }()
        let hasRoomForWave = untilNextLine >= 1.0
        let shouldCascade = !motion.isWaving && hasRoomForWave && new != old && abs(new - old) <= 4
        staggered = shouldCascade
        armStaggerReset()
        currentIndex = index

        let targetPos = tops[new]
        let visible = visibleRowIDs(tops: tops, fromPos: motion.scrollPosition, toPos: targetPos)
        motion.transitionTo(
            targetPos: targetPos,
            oldIndex: old,
            newIndex: new,
            visibleRowIDs: visible,
            cascade: shouldCascade,
            response: 0.52,
            dampingFraction: 0.80,
            quiet: reduceMotion
        )
    }

    /// 外观级联只属于「换行」「点歌词」这一下，过一会儿关掉。
    private func armStaggerReset() {
        staggerReset?.cancel()
        guard staggered else { return }
        staggerReset = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            staggered = false
        }
    }

    // MARK: - 手动翻看

    private func handleDragBegan() {
        resumeTask?.cancel()
        staggered = false
        staggerReset?.cancel()
        isDraggingLyrics = true
        if !isBrowsing {
            withAnimation(.easeOut(duration: 0.25)) {
                isBrowsing = true
            }
        }
        motion.beginDrag()
    }

    private func handleDragEnded(velocityY: CGFloat, maxPos: CGFloat) {
        isDraggingLyrics = false
        motion.endDrag(velocityY: velocityY, minPos: 0, maxPos: maxPos) {
            scheduleResume()
        }
    }

    private func handleDragCancelled() {
        isDraggingLyrics = false
        motion.cancelDrag()
        if isBrowsing { scheduleResume() }
    }

    #if os(iOS)
    /// 仅用于感知「手指落下」以按停惯性（不搬运位置，位置完全交给 `LyricsPanGesture`）。
    private var iosTouchDownGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { _ in
                guard !isTouchDown else { return }
                isTouchDown = true
                resumeTask?.cancel()
                if motion.stopMomentumIfRunning() {
                    momentumStoppedAt = Date()
                }
            }
            .onEnded { _ in
                isTouchDown = false
                if isBrowsing && !motion.isDragging && !motion.isCoasting {
                    scheduleResume()
                }
            }
    }
    #endif

    #if os(macOS)
    private func macDragGesture(maxPos: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                if !isTouchDown {
                    isTouchDown = true
                    resumeTask?.cancel()
                    if motion.stopMomentumIfRunning() {
                        momentumStoppedAt = Date()
                    }
                }

                if !macDidEngage {
                    guard abs(value.translation.height) >= 8,
                          abs(value.translation.height) >= abs(value.translation.width) else { return }
                    macDidEngage = true
                    handleDragBegan()
                }

                motion.updateDrag(translationY: value.translation.height, minPos: 0, maxPos: maxPos)
            }
            .onEnded { value in
                let engaged = macDidEngage
                isTouchDown = false
                macDidEngage = false
                guard engaged else {
                    if isBrowsing && !motion.isCoasting { scheduleResume() }
                    return
                }
                handleDragEnded(velocityY: value.velocity.height, maxPos: maxPos)
            }
    }
    #endif

    /// 手势被打断（没有收到结束回调）时的兜底收尾。
    private func recoverIfTouchCancelled() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard isTouchDown, !touching else { return }
            isTouchDown = false
            #if os(macOS)
            if macDidEngage {
                macDidEngage = false
                handleDragCancelled()
                return
            }
            #endif
            if isBrowsing && !motion.isDragging && !motion.isCoasting {
                scheduleResume()
            }
        }
    }

    /// macOS 滚轮 / 触控板。
    private func browse(by delta: CGFloat, maxPos: CGFloat) {
        resumeTask?.cancel()
        staggered = false
        staggerReset?.cancel()
        if !isBrowsing {
            withAnimation(.easeOut(duration: 0.25)) {
                isBrowsing = true
            }
        }
        motion.wheelScroll(by: delta, minPos: 0, maxPos: maxPos)
        scheduleResume()
    }

    private func scheduleResume() {
        resumeTask?.cancel()
        resumeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            let tops = rowTops()
            guard !tops.isEmpty else { return }
            let cur = min(currentIndex ?? 0, tops.count - 1)
            withAnimation(.easeOut(duration: 0.25)) {
                isBrowsing = false
            }
            motion.springScroll(to: tops[cur], response: 0.68, dampingFraction: 0.9)
        }
    }

    private func select(_ row: LyricRow) {
        guard !row.isInterlude else { return }
        // 这次按下只是为了按停惯性：不算点歌词
        if let stoppedAt = momentumStoppedAt {
            momentumStoppedAt = nil
            if Date().timeIntervalSince(stoppedAt) < 0.8 { return }
        }
        resumeTask?.cancel()
        let tops = rowTops()
        guard tops.indices.contains(row.id) else { return }

        let oldRef = isBrowsing
            ? nearestRowIndex(to: motion.scrollPosition, tops: tops)
            : (currentIndex ?? row.id)

        // 离得近的跳转带「一行接一行」的波浪；跳太远就整块弹簧平滑到位。
        // 点选是用户主动操作，减弱动态效果时也保留级联（走克制版 `quiet`）；
        // 但上一波浪还在飞的时候不级联，免得偏移叠起来。
        let distance = abs(row.id - oldRef)
        let shouldCascade = !motion.isWaving && distance > 0 && distance <= 6
        staggered = shouldCascade
        armStaggerReset()
        // 钉住被点的那一行，seek 落地之前高亮不会被播放器的旧读数拉回去
        seekLock = SeekLock(index: row.id, at: Date())

        withAnimation(.easeOut(duration: 0.25)) {
            isBrowsing = false
        }
        currentIndex = row.id

        let targetPos = tops[row.id]
        let visible = visibleRowIDs(tops: tops, fromPos: motion.scrollPosition, toPos: targetPos)
        motion.transitionTo(
            targetPos: targetPos,
            oldIndex: oldRef,
            newIndex: row.id,
            visibleRowIDs: visible,
            cascade: shouldCascade,
            response: 0.50,
            dampingFraction: 0.82,
            quiet: reduceMotion
        )
        // 多送 50ms：seek 的时间精度是 1/600 秒，落点可能比这一行的开始早一点点，
        // 那样高亮会先落回上一行、过一会儿再跳回来。
        player.seek(to: max(timeline.playbackTime(forLyricTime: row.start) + 0.05, 0))
    }

    @ViewBuilder
    private func scrollCatcher(maxPos: CGFloat) -> some View {
        #if os(macOS)
        ScrollWheelCatcher { browse(by: $0, maxPos: maxPos) }
        #else
        Color.clear
        #endif
    }

    /// 上下边缘渐隐蒙版，和 Apple Music 一样：顶部留出呼吸感，底部从约 3/4 处开始柔和淡出。
    ///
    /// 以前底部 0.68 就开始压暗、0.97 才完全透明，再叠上远景行的透明度，
    /// 屏幕下面两三句基本读不出来，看起来像被「遮挡」了。这里把可读区放到 0.80。
    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.08),
                .init(color: .black, location: 0.80),
                .init(color: .black.opacity(0.55), location: 0.93),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - 滚动与逐行波浪物理引擎

/// 把「整体滚动位置」和「每一行的级联波浪偏移」拆开独立模拟：
/// - `scrollPosition`：单调、唯一、随时可读的真实滚动位置（手拖、惯性、回位只改它）；
/// - `rowWaves[rowID]`：每行自己的弹簧偏移 + 级联延迟（播放换行 / 近距点选时驱动「一行接一行」波浪）。
///
/// 静止时自动停止显示链路，零后台开销；任何时刻用户伸手都能在精确像素位置无缝接管，绝不和动画打架。
@MainActor
@Observable
private final class LyricsMotionEngine {
    struct RowWave {
        var offset: CGFloat
        var velocity: CGFloat
        var delay: Double
        var response: Double
        var dampingFraction: Double
    }

    private enum ScrollMode {
        case idle
        case dragging
        case momentum(velocity: CGFloat, minPos: CGFloat, maxPos: CGFloat)
        case springTo(target: CGFloat, velocity: CGFloat, response: Double, dampingFraction: Double)
    }

    private(set) var scrollPosition: CGFloat = 0
    private var rowWaves: [Int: RowWave] = [:]

    @ObservationIgnored private var scrollMode: ScrollMode = .idle
    @ObservationIgnored private var dragStartPosition: CGFloat = 0
    @ObservationIgnored private var lastFrameTime: TimeInterval?
    @ObservationIgnored private var onMomentumFinished: (() -> Void)?

    #if os(iOS)
    @ObservationIgnored private var displayLink: CADisplayLink?
    #else
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    #endif

    /// Apple Music 级联波浪节奏：
    /// 第 1 步（刚唱完的行 → 新当前行）隔 100ms，之后下面每一行依次再顺延 120ms
    /// 形成「上面一行先拉上去，剩下的一行接一行跟上来」的弹性波浪。
    ///
    /// 步进必须**明显小于**弹簧走完一行要用掉的时间（响应约 0.5s），每一行的位移才会被眼睛
    /// 单独看见。旧值 75ms / 85ms 太密，相邻几行的弹簧几乎叠在一起，整块看上去就是一次平移，
    /// 这正是「没有一行一行上来」的观感来源。
    static let leadStepDelay: Double = 0.10
    static let waveStepDelay: Double = 0.12
    static let maxCascadeRank: Int = 7

    /// 减弱动态效果开启时仍然保留「一行接一行」的结构（它属于结构，不是装饰），
    /// 只把步进和回弹收起来：节奏还在，但没有弹跳、也不拖尾巴。
    static let reducedStepScale: Double = 0.65

    static func cascadeDelay(forRank rank: Int, reduced: Bool = false) -> Double {
        let clamped = min(max(rank, 0), maxCascadeRank)
        if clamped == 0 { return 0 }
        let full = leadStepDelay + Double(clamped - 1) * waveStepDelay
        return reduced ? full * reducedStepScale : full
    }

    var isDragging: Bool {
        if case .dragging = scrollMode { return true }
        return false
    }

    var isCoasting: Bool {
        if case .momentum = scrollMode { return true }
        return false
    }

    /// 上一次的逐行波浪还没走完（还有延迟 / 回弹）。
    ///
    /// 快歌里换行可能比波浪还密：这时再叠一层级联，下面几行的延迟会被反复重新武装、
    /// 偏移不断累加，表现就是「下面的歌词跟不上 → 被顶出屏幕消失 → 等慢下来又冒回来」。
    /// 有波浪在飞时不要再级联，退回整块平滑弹簧。
    var isWaving: Bool { !rowWaves.isEmpty }

    func waveOffset(for rowID: Int) -> CGFloat {
        rowWaves[rowID]?.offset ?? 0
    }

    func reset(to position: CGFloat) {
        stopLoop()
        scrollPosition = position
        rowWaves.removeAll()
        scrollMode = .idle
        onMomentumFinished = nil
    }

    /// 锚点上方有行更新了实测高度时，平移坐标原点保持画面不动。
    func shiftCoordinateOrigin(by delta: CGFloat) {
        guard abs(delta) > 0.01 else { return }
        scrollPosition += delta
        dragStartPosition += delta
        if case .springTo(let target, let v, let response, let damping) = scrollMode {
            scrollMode = .springTo(target: target + delta, velocity: v, response: response, dampingFraction: damping)
        }
    }

    /// 播放换行或点选歌词的目标切换。
    func transitionTo(
        targetPos: CGFloat,
        oldIndex: Int,
        newIndex: Int,
        visibleRowIDs: [Int],
        cascade: Bool,
        response: Double = 0.54,
        dampingFraction: Double = 0.83,
        /// 系统开了「减弱动态效果」：级联照旧保留，但步进 ×0.65、临界阻尼不走回弹。
        quiet: Bool = false
    ) {
        onMomentumFinished = nil
        let delta = targetPos - scrollPosition
        guard abs(delta) > 0.25 else {
            scrollPosition = targetPos
            return
        }

        if !cascade {
            let currentVelocity: CGFloat
            if case .springTo(_, let v, _, _) = scrollMode {
                currentVelocity = v
            } else {
                currentVelocity = 0
            }
            flattenWavesFast()
            scrollMode = .springTo(
                target: targetPos,
                velocity: currentVelocity,
                response: response,
                dampingFraction: dampingFraction
            )
            startLoopIfNeeded()
            return
        }

        let movingForward = newIndex >= oldIndex
        let stepOrigin = max(oldIndex, 0)

        let inheritedVelocity: CGFloat
        if case .springTo(_, let v, _, _) = scrollMode {
            inheritedVelocity = -v
        } else {
            inheritedVelocity = 0
        }
        scrollMode = .idle
        scrollPosition = targetPos

        let visibleSet = Set(visibleRowIDs)
        for key in rowWaves.keys where !visibleSet.contains(key) {
            rowWaves.removeValue(forKey: key)
        }

        for id in visibleRowIDs {
            let rank = movingForward ? max(id - stepOrigin, 0) : max(stepOrigin - id, 0)
            let clampedRank = min(rank, Self.maxCascadeRank)
            let computedDelay = Self.cascadeDelay(forRank: clampedRank, reduced: quiet)
            // 领头行更干脆（先拉出一点呼吸间隙），后面每一行响应再略柔一点、回弹再多一点，
            // 形成 Apple Music 的手风琴弹性感；减弱动态效果时统一走临界阻尼，不要回弹。
            let rowResponse: Double = quiet ? 0.38 : max(0.40, response - 0.05 + Double(clampedRank) * 0.022)
            let rowDamping: Double = quiet ? 1.0 : min(0.84, max(0.72, dampingFraction - (clampedRank == 1 ? 0.06 : 0.03)))

            if var existing = rowWaves[id] {
                // 理论上不会叠出超过一行的偏移（上面的 `isWaving` 已经挡掉了），
                // 这里再兜一道底：偏移最多到一行半的距离，绝不无限往下漂。
                let limit = delta * 1.5
                existing.offset = delta >= 0 ? min(existing.offset + delta, limit) : max(existing.offset + delta, limit)
                existing.response = rowResponse
                existing.dampingFraction = rowDamping
                // 已经在高速运动的行（快节奏连切）保持连贯，不重新冻在半空
                if existing.delay <= 0 && abs(existing.velocity) > 35 {
                    existing.delay = 0
                } else {
                    existing.delay = computedDelay
                }
                rowWaves[id] = existing
            } else {
                rowWaves[id] = RowWave(
                    offset: delta,
                    velocity: inheritedVelocity,
                    delay: computedDelay,
                    response: rowResponse,
                    dampingFraction: rowDamping
                )
            }
        }

        startLoopIfNeeded()
    }

    /// 3 秒回位等整块平滑弹簧滚动。
    func springScroll(to targetPos: CGFloat, response: Double, dampingFraction: Double) {
        onMomentumFinished = nil
        flattenWavesFast()
        let currentVelocity: CGFloat
        if case .springTo(_, let v, _, _) = scrollMode {
            currentVelocity = v
        } else {
            currentVelocity = 0
        }
        scrollMode = .springTo(
            target: targetPos,
            velocity: currentVelocity,
            response: response,
            dampingFraction: dampingFraction
        )
        startLoopIfNeeded()
    }

    /// 落指按停惯性；返回原本是否正在滑行（用于屏蔽这一次抬手的误点）。
    func stopMomentumIfRunning() -> Bool {
        if case .momentum = scrollMode {
            scrollMode = .idle
            onMomentumFinished = nil
            if rowWaves.isEmpty { stopLoop() }
            return true
        }
        return false
    }

    func beginDrag() {
        onMomentumFinished = nil
        dragStartPosition = scrollPosition
        scrollMode = .dragging
        // 如果刚好在波浪中途伸手，立刻清掉延迟并平滑收拢残余波浪，不瞬移也不和手指打架
        flattenWavesFast()
        if !rowWaves.isEmpty {
            startLoopIfNeeded()
        } else {
            stopLoop()
        }
    }

    func updateDrag(translationY: CGFloat, minPos: CGFloat, maxPos: CGFloat) {
        scrollMode = .dragging
        scrollPosition = min(max(dragStartPosition - translationY, minPos), maxPos)
    }

    func endDrag(velocityY: CGFloat, minPos: CGFloat, maxPos: CGFloat, onFinished: @escaping () -> Void) {
        if abs(velocityY) > 60 {
            scrollMode = .momentum(velocity: -velocityY, minPos: minPos, maxPos: maxPos)
            onMomentumFinished = onFinished
            startLoopIfNeeded()
        } else {
            scrollMode = .idle
            onMomentumFinished = nil
            if rowWaves.isEmpty { stopLoop() }
            onFinished()
        }
    }

    func cancelDrag() {
        scrollMode = .idle
        onMomentumFinished = nil
        if rowWaves.isEmpty { stopLoop() }
    }

    func wheelScroll(by deltaY: CGFloat, minPos: CGFloat, maxPos: CGFloat) {
        onMomentumFinished = nil
        scrollMode = .idle
        flattenWavesFast()
        scrollPosition = min(max(scrollPosition - deltaY, minPos), maxPos)
        if !rowWaves.isEmpty {
            startLoopIfNeeded()
        } else {
            stopLoop()
        }
    }

    /// 把正在等待或走了一半的波浪切为临界阻尼快速收拢（不瞬移）。
    private func flattenWavesFast() {
        guard !rowWaves.isEmpty else { return }
        for key in rowWaves.keys {
            rowWaves[key]?.delay = 0
            rowWaves[key]?.response = 0.22
            rowWaves[key]?.dampingFraction = 1.0
        }
    }

    // MARK: - 帧循环

    private func startLoopIfNeeded() {
        #if os(iOS)
        guard displayLink == nil else { return }
        lastFrameTime = CACurrentMediaTime()
        let proxy = DisplayLinkProxy(engine: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        #else
        guard frameTask == nil else { return }
        lastFrameTime = Date.timeIntervalSinceReferenceDate
        frameTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
        #endif
    }

    private func stopLoop() {
        lastFrameTime = nil
        #if os(iOS)
        displayLink?.invalidate()
        displayLink = nil
        #else
        frameTask?.cancel()
        frameTask = nil
        #endif
    }

    fileprivate func tick() {
        #if os(iOS)
        let now = CACurrentMediaTime()
        #else
        let now = Date.timeIntervalSinceReferenceDate
        #endif
        let rawDt = lastFrameTime.map { now - $0 } ?? (1.0 / 60.0)
        lastFrameTime = now
        let dt = min(max(rawDt, 0.001), 1.0 / 20.0)

        var stillActive = false

        switch scrollMode {
        case .idle, .dragging:
            break

        case .momentum(var v, let minPos, let maxPos):
            v *= CGFloat(exp(-dt * 3.2))
            let target = scrollPosition + v * CGFloat(dt)
            let clamped = min(max(target, minPos), maxPos)
            scrollPosition = clamped
            if clamped != target || abs(v) < 20 {
                scrollMode = .idle
                let completion = onMomentumFinished
                onMomentumFinished = nil
                completion?()
            } else {
                scrollMode = .momentum(velocity: v, minPos: minPos, maxPos: maxPos)
                stillActive = true
            }

        case .springTo(let target, var v, let response, let dampingFraction):
            var pos = scrollPosition
            integrateSpring(
                value: &pos,
                target: target,
                velocity: &v,
                dt: dt,
                response: response,
                dampingFraction: dampingFraction
            )
            if abs(pos - target) < 0.25 && abs(v) < 2.0 {
                scrollPosition = target
                scrollMode = .idle
            } else {
                scrollPosition = pos
                scrollMode = .springTo(
                    target: target,
                    velocity: v,
                    response: response,
                    dampingFraction: dampingFraction
                )
                stillActive = true
            }
        }

        if !rowWaves.isEmpty {
            var nextWaves: [Int: RowWave] = [:]
            nextWaves.reserveCapacity(rowWaves.count)
            for (id, var wave) in rowWaves {
                if wave.delay > 0 {
                    wave.delay = max(wave.delay - dt, 0)
                    nextWaves[id] = wave
                    stillActive = true
                } else {
                    integrateSpring(
                        value: &wave.offset,
                        target: 0,
                        velocity: &wave.velocity,
                        dt: dt,
                        response: wave.response,
                        dampingFraction: wave.dampingFraction
                    )
                    if abs(wave.offset) >= 0.2 || abs(wave.velocity) >= 2.0 {
                        nextWaves[id] = wave
                        stillActive = true
                    }
                }
            }
            rowWaves = nextWaves
        }

        if !stillActive {
            stopLoop()
        }
    }

    /// 子步长半隐式欧拉弹簧积分：60Hz / 120Hz 下均无条件稳定。
    private func integrateSpring(
        value: inout CGFloat,
        target: CGFloat,
        velocity: inout CGFloat,
        dt: Double,
        response: Double,
        dampingFraction: Double
    ) {
        let omega = 2.0 * .pi / max(response, 0.05)
        let stiffness = omega * omega
        let damping = 2.0 * dampingFraction * omega

        let maxSubstep = 1.0 / 240.0
        let steps = max(1, Int(ceil(dt / maxSubstep)))
        let subDt = CGFloat(dt / Double(steps))
        let k = CGFloat(stiffness)
        let c = CGFloat(damping)

        for _ in 0..<steps {
            let accel = -k * (value - target) - c * velocity
            velocity += accel * subDt
            value += velocity * subDt
        }
    }
}

#if os(iOS)
/// 弱引用桥接 `CADisplayLink`，避免与引擎形成循环引用。
private final class DisplayLinkProxy: NSObject {
    weak var engine: LyricsMotionEngine?

    init(engine: LyricsMotionEngine) {
        self.engine = engine
    }

    @objc func step(_ link: CADisplayLink) {
        guard let engine else {
            link.invalidate()
            return
        }
        MainActor.assumeIsolated {
            engine.tick()
        }
    }
}

/// iOS 专用竖向歌词拖拽手势。
///
/// SwiftUI 自带的 `.simultaneousGesture(DragGesture)` 无法阻止外层 `.sheet` 卡片的下拉回弹手势：
/// 即使设了 `.interactiveDismissDisabled(true)`，UIKit 依然会带着整张弹窗卡片一起上下橡皮筋抖动。
/// 用原生 `UIPanGestureRecognizer` 并在 delegate 里通过 `shouldBeRequiredToFailBy` 抢占外层 pan / sheet 手势后：
/// - 竖着滑歌词时，外层弹窗卡片和横向翻页完全纹丝不动；
/// - 横着滑时 `gestureRecognizerShouldBegin` 返回 false，平滑交还给左右翻页；
/// - 点击歌词不触发 pan，照常响应跳转。
private struct LyricsPanGesture: UIGestureRecognizerRepresentable {
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat) -> Void
    let onCancelled: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return true }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)
            if abs(translation.x) + abs(translation.y) > 0.5 {
                return abs(translation.y) >= abs(translation.x)
            }
            return abs(velocity.y) >= abs(velocity.x)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if otherGestureRecognizer is UIPanGestureRecognizer {
                return true
            }
            let typeName = String(describing: type(of: otherGestureRecognizer))
            return typeName.contains("Sheet") || typeName.contains("Pan")
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {}

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let view = recognizer.view
        switch recognizer.state {
        case .began:
            onBegan()
            onChanged(recognizer.translation(in: view).y)
        case .changed:
            onChanged(recognizer.translation(in: view).y)
        case .ended:
            onEnded(recognizer.velocity(in: view).y)
        case .cancelled, .failed:
            onCancelled()
        default:
            break
        }
    }
}

private struct IOSLyricsScrollModifier<TouchDown: Gesture>: ViewModifier {
    let panGesture: LyricsPanGesture
    let touchDownGesture: TouchDown

    func body(content: Content) -> some View {
        content
            .gesture(panGesture)
            .simultaneousGesture(touchDownGesture)
    }
}
#else
private struct MacLyricsScrollModifier<Drag: Gesture>: ViewModifier {
    let dragGesture: Drag

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(dragGesture)
    }
}
#endif

// MARK: - 一行

private struct LyricRowView: View {
    let row: LyricRow
    /// 相对当前行的位置：负数唱过了，0 正在唱，正数还没唱。
    let relative: Int
    let isBrowsing: Bool
    let staggered: Bool
    /// 合成后的「减弱动态效果」（系统开了且 App 内没忽略）。由 `LyricsScroller` 显式传下来：
    /// 系统的 `accessibilityReduceMotion` 是只读环境值，覆盖不了。
    let reduceMotion: Bool
    /// 传引用而不是传时间：这样只有「当前行」会订阅 `elapsed`，别的行不会被 0.25s 的进度叫醒。
    let player: AudioPlayer
    let offset: TimeInterval
    let onTap: () -> Void

    /// 手指按在这一行上（Apple Music：按下时整行垫一块圆角底色）。
    @State private var isPressed = false

    private var isCurrent: Bool { relative == 0 }

    /// 一行里每个字的「已唱比例」：唱过的整行写死 1，没唱的写死 0，只有当前行才跟着时间走。
    /// （视图结构三种情况完全一样，只是参数不同，这样 SwiftUI 才会做出过渡动画。）
    private func progress(of token: LyricToken, at time: TimeInterval) -> Double {
        if relative < 0 { return 1 }
        if relative > 0 { return 0 }
        return token.progress(at: time)
    }

    var body: some View {
        // 只有当前行读 elapsed：暂停时拖进度条，TimelineView 不调度，靠它把当前行叫醒重算
        let _ = isCurrent ? player.elapsed : 0

        content
            .padding(.horizontal, LyricsLayout.padH)
            .padding(.vertical, LyricsLayout.padV)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .scaleEffect(scale, anchor: .leading)
            .opacity(rowOpacity)
            .blur(radius: blurRadius)
            // 缩放 / 透明度 / 模糊使用带轻微弹性的弹簧，并与每行位置的级联波浪保持同一节拍
            .animation(.spring(response: 0.54, dampingFraction: 0.78).delay(cascadeDelay), value: relative)
            .animation(.easeOut(duration: 0.28), value: isBrowsing)
            // 底色画在模糊 / 淡出之外：远处的行被压得很淡，按下去的反馈却要清清楚楚
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(isPressed ? 0.14 : 0))
                    .animation(.easeOut(duration: 0.16), value: isPressed)
            }
            // Apple Music 风格的轻按回弹手感
            .scaleEffect(isPressed ? 0.97 : 1, anchor: .leading)
            .animation(.spring(response: 0.24, dampingFraction: 0.7), value: isPressed)
            .onTapGesture(perform: onTap)
            // 只用来拿「按下 / 抬起」：时长设得很长，`perform` 永远不会触发；手指挪开 12pt（开始滑歌词）就算取消
            .onLongPressGesture(
                minimumDuration: 60,
                maximumDistance: 12,
                pressing: { pressing in isPressed = pressing && !row.isInterlude },
                perform: {}
            )
            // 每个字都是独立的视图，不合并的话 VoiceOver 会一个字一个字地读
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.isInterlude ? "间奏" : row.plainText)
            .accessibilityValue(isCurrent ? "正在播放" : "")
            .accessibilityAddTraits(row.isInterlude ? [] : .isButton)
            .accessibilityHint(row.isInterlude ? "" : "跳到这一句")
    }

    @ViewBuilder
    private var content: some View {
        if row.isInterlude {
            InterludeDots(row: row, isCurrent: isCurrent, player: player, offset: offset)
        } else {
            // 只有当前行和相邻一行需要「扫光」那一层，别的行是纯文字，视图数少三分之二
            let withFill = abs(relative) <= 1

            VStack(alignment: .leading, spacing: 8) {
                // 暂停（或不是当前行）时 TimelineView 不调度，零开销
                TimelineView(.animation(paused: !(isCurrent && player.isPlaying))) { _ in
                    let time = player.playbackTime() + offset
                    LyricFlowLayout(spaceWidth: 9, lineSpacing: 2) {
                        ForEach(Array(row.tokens.enumerated()), id: \.offset) { _, token in
                            LyricWordView(
                                text: token.text,
                                progress: progress(of: token, at: time),
                                duration: max(token.end - token.start, 0),
                                active: isCurrent,
                                withFill: withFill,
                                reduceMotion: reduceMotion
                            )
                            .layoutValue(
                                key: LyricFlowItem.self,
                                value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                            )
                        }
                    }
                    .font(.system(size: 32, weight: .bold))
                }

                if !row.translation.isEmpty {
                    Text(row.translation)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color.white.opacity((isCurrent || isBrowsing) ? 0.72 : 0.4))
                        .animation(.easeOut(duration: 0.35), value: isCurrent)
                }
            }
        }
    }

    // MARK: 随距离变化的外观

    private var scale: CGFloat {
        if row.isInterlude { return isCurrent ? 1 : 0.5 }
        if isCurrent { return 1.0 }
        if isBrowsing { return 0.96 }
        // 远景行只做轻微缩小就够；以前缩到 0.90，配合下面的模糊会显得又小又糊
        return 0.93
    }

    private var rowOpacity: Double {
        if row.isInterlude { return isCurrent ? 1 : 0 }
        if isCurrent { return 1 }
        if isBrowsing { return 0.9 }
        // Apple Music：已唱过的行更快淡出让位，下面待唱的行保持柔和渐隐层次
        if relative < 0 {
            return relative == -1 ? 0.42 : 0.20
        }
        // 下面这几行是给眼睛提前看下一句的，必须还能读出来：
        // 以前每行掉 0.14 透明度，到第 4 行只剩 0.34，再叠上底部渐隐就糊成一片了。
        return max(0.34, 0.82 - 0.10 * Double(relative - 1))
    }

    private var blurRadius: CGFloat {
        if row.isInterlude || isCurrent || isBrowsing || reduceMotion { return 0 }
        let dist = abs(relative)
        // 模糊只做「远景」提示，不能压到看不清字：上限从 5.5 收到 3.2 / 2.4
        if relative < 0 {
            return min(1.0 + 0.7 * CGFloat(dist - 1), 3.2)
        }
        return min(0.6 + 0.45 * CGFloat(dist - 1), 2.4)
    }

    private var cascadeDelay: Double {
        (staggered && !reduceMotion && relative >= 0)
            ? LyricsMotionEngine.cascadeDelay(forRank: relative + 1)
            : 0
    }
}

/// 比较时忽略 `onTap`：闭包没法比较，带着它 SwiftUI 就认为每一行的输入「每次都变了」，
/// 手指每动一下，屏幕上所有行（包括当前行的换行布局）都会重新求值。
extension LyricRowView: Equatable {
    static func == (lhs: LyricRowView, rhs: LyricRowView) -> Bool {
        lhs.row == rhs.row
            && lhs.relative == rhs.relative
            && lhs.isBrowsing == rhs.isBrowsing
            && lhs.staggered == rhs.staggered
            && lhs.reduceMotion == rhs.reduceMotion
            && lhs.player === rhs.player
            && lhs.offset == rhs.offset
    }
}

/// 只用来量高度的版本：版式必须和 `LyricRowView` 的内容完全一致（字号、间距、换行布局），
/// 但不带扫光、动画这些，量完就拆。
private struct LyricRowMetrics: View {
    let row: LyricRow

    var body: some View {
        if row.isInterlude {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, LyricsLayout.padH)
                .padding(.vertical, LyricsLayout.padV)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                LyricFlowLayout(spaceWidth: 9, lineSpacing: 2) {
                    ForEach(Array(row.tokens.enumerated()), id: \.offset) { _, token in
                        Text(token.text)
                            .layoutValue(
                                key: LyricFlowItem.self,
                                value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                            )
                    }
                }
                .font(.system(size: 32, weight: .bold))

                if !row.translation.isEmpty {
                    Text(row.translation)
                        .font(.system(size: 19, weight: .semibold))
                }
            }
            .padding(.horizontal, LyricsLayout.padH)
            .padding(.vertical, LyricsLayout.padV)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 一个字

private struct LyricWordView: View {
    let text: String
    let progress: Double
    /// 这个字 / 音节的持续时长（秒），长音会有更明显的 Apple Music 发光与微放大绽放感。
    let duration: TimeInterval
    let active: Bool
    /// false：纯文字，不带扫光那一层。
    let withFill: Bool
    let reduceMotion: Bool

    var body: some View {
        let p = min(max(progress, 0), 1)
        // smoothstep：起步和收尾都柔和
        let eased = p * p * (3 - 2 * p)
        // 长音权重（0...1）：超过 0.55 秒的拖腔字会获得更明显的微放大与柔光绽放
        let sustain = min(max((duration - 0.45) / 0.9, 0), 1)
        // 正在扫过该字时的峰值包络（sin(π·p)），唱到中段最亮，唱完略微收光保持温润
        let singingPulse = sin(p * .pi)
        let glowOpacity = (active && withFill && !reduceMotion && p > 0)
            ? (0.18 + 0.28 * sustain) * singingPulse + 0.10 * eased
            : 0
        let glowRadius: CGFloat = 6 + CGFloat(sustain) * 7
        // 唱到的字顺滑上浮（长音浮得更舒展），换行后柔和回落
        let liftY: CGFloat = (active && !reduceMotion) ? -CGFloat(3.0 + 1.8 * sustain) * eased : 0
        // 长音微放大（1.0 → 最多 1.055），模仿 Apple Music Sing 的呼吸张力
        let wordScale: CGFloat = (active && !reduceMotion) ? (1 + CGFloat(0.015 + 0.04 * sustain) * singingPulse) : 1

        Text(text)
            .foregroundStyle(Color.white.opacity(0.32))
            .overlay(alignment: .leading) {
                if withFill {
                    Text(text)
                        .foregroundStyle(Color.white)
                        .mask { SoftEdgeMask(progress: p) }
                        // 正在唱的字带柔和白光晕，长音更通透
                        .shadow(color: .white.opacity(glowOpacity), radius: glowRadius, x: 0, y: 0)
                        // 离开当前行时亮色整体淡出（而不是遮罩瞬间收回去）
                        .opacity(active ? 1 : 0)
                        .animation(.easeOut(duration: 0.45), value: active)
                }
            }
            .scaleEffect(wordScale, anchor: .bottom)
            .offset(y: liftY)
            .animation(.easeOut(duration: 0.45), value: active)
    }
}

/// 带羽化边缘的从左到右揭开。
///
/// 边缘位置 = progress * (1 + feather)：progress = 0 时羽化带还在字的左边外面，
/// progress = 1 时已经整个移出右边，所以两端都不会残留半透明。
private struct SoftEdgeMask: View {
    let progress: Double
    var feather: Double = 0.42

    var body: some View {
        let p = min(max(progress, 0), 1)
        if p <= 0 {
            Color.clear
        } else {
            let edge = p * (1 + feather)
            let solid = min(max(edge - feather, 0), 1)
            let clear = min(max(edge, 0), 1)
            LinearGradient(
                stops: [
                    .init(color: .white, location: 0),
                    .init(color: .white, location: solid),
                    .init(color: .clear, location: clear),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }
}

// MARK: - 间奏

/// 间奏 / 前奏：三个点随时间依次点亮，轻微呼吸，快结束时缩小消失。
private struct InterludeDots: View {
    let row: LyricRow
    let isCurrent: Bool
    let player: AudioPlayer
    let offset: TimeInterval

    var body: some View {
        let _ = isCurrent ? player.elapsed : 0

        TimelineView(.animation(paused: !(isCurrent && player.isPlaying))) { _ in
            let time = player.playbackTime() + offset
            let total = max(row.end - row.start, 0.1)
            let fraction = min(max((time - row.start) / total, 0), 1)
            let remaining = row.end - time

            // 进场：刚进入间奏时从小点弹出来（缓出），而不是和上一句同时突然出现
            let enterT = min(max((time - row.start) / 0.45, 0), 1)
            let enter = 1 - pow(1 - enterT, 3)
            // 退场：最后 0.6 秒整体缩小淡出，给下一句让位。
            // 间奏很短时，进退场各占一半，免得互相打架
            let exitSpan = min(0.6, total / 2)
            let exitT = min(max(remaining / exitSpan, 0), 1)
            let exit = exitT * exitT * (3 - 2 * exitT)
            let envelope = min(enter, exit)

            HStack(spacing: 9) {
                ForEach(0..<3, id: \.self) { index in
                    // 三个点依次被点亮：每个点内部用 smoothstep，亮起过程是连续的，
                    // 而不是线性地「咔」一下
                    let raw = min(max(fraction * 3 - Double(index), 0), 1)
                    let lit = raw * raw * (3 - 2 * raw)
                    // 呼吸带相位差，三个点像波一样依次起伏（而不是整体一起胀缩）；
                    // 还没点亮的点几乎不动，亮起之后才开始呼吸
                    let phase = time * 2 * .pi / 2.4 - Double(index) * 0.7
                    let breathe = 1 + 0.12 * lit * sin(phase)
                    Circle()
                        .fill(Color.white)
                        .opacity(0.28 + 0.72 * lit)
                        .frame(width: 11, height: 11)
                        .shadow(color: .white.opacity(0.42 * lit), radius: 6 * lit, x: 0, y: 0)
                        // 亮起时略微变大、轻浮，和呼吸叠加
                        .scaleEffect((0.88 + 0.14 * lit) * breathe)
                        .offset(y: -1.5 * lit * sin(phase))
                }
            }
            .scaleEffect(0.4 + 0.6 * envelope, anchor: .leading)
            .opacity(envelope)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

#if os(macOS)
/// macOS：把落在歌词区域里的滚轮 / 触控板事件接过来（自己摆位置的歌词没有 `ScrollView` 帮忙）。
///
/// 用本地事件监听而不是做成可点击的视图，这样不会挡住下面歌词的点击 / 拖动。
private struct ScrollWheelCatcher: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onScroll = onScroll
    }

    final class CatcherView: NSView {
        var onScroll: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return event }
                // 触控板是像素级的；普通滚轮一格很小，放大一点
                let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
                self.onScroll?(event.scrollingDeltaY * factor)
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
#endif

// MARK: - 换行布局

struct LyricFlowInfo: Sendable {
    var spaceAfter = false
    var breakAfter = true
}

struct LyricFlowItem: LayoutValueKey {
    static let defaultValue = LyricFlowInfo()
}

/// 逐字歌词的换行布局。
///
/// 每个字是一个独立的视图（才能各自带遮罩和上浮），所以不能交给 `Text` 自己排版，
/// 这里自己做：不可断的单元（一个英文单词的几个音节）整体换行，中文每个字后面都可以断，
/// 单词之间补一个固定宽度的空格。
struct LyricFlowLayout: Layout {
    var spaceWidth: CGFloat = 9
    var lineSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let limit = width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var frames = Array(repeating: CGRect.zero, count: subviews.count)

        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        var index = 0

        while index < subviews.count {
            // 收集一个不可断的单元：从 index 一直到第一个允许换行的位置
            var end = index
            var unitWidth: CGFloat = 0
            while true {
                unitWidth += sizes[end].width
                if subviews[end][LyricFlowItem.self].breakAfter || end == subviews.count - 1 { break }
                end += 1
            }
            let trailing = subviews[end][LyricFlowItem.self].spaceAfter ? spaceWidth : 0

            if x > 0, x + unitWidth > limit + 0.5 {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }

            var cursor = x
            for i in index...end {
                frames[i] = CGRect(origin: CGPoint(x: cursor, y: y), size: sizes[i])
                cursor += sizes[i].width
                rowHeight = max(rowHeight, sizes[i].height)
            }
            maxX = max(maxX, x + unitWidth)
            x += unitWidth + trailing
            index = end + 1
        }

        let totalWidth = limit.isFinite ? limit : maxX
        return (CGSize(width: totalWidth, height: y + rowHeight), frames)
    }
}
