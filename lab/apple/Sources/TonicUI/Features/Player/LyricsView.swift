import SwiftUI
import Observation
import TonicCore
#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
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
    static let padH: CGFloat = 10
    /// 有译文的行保留较宽松上下内边距；纯单语行适度留白，避免行间看着过密。
    static let padVWithTranslation: CGFloat = 13
    static let padVSingleLanguage: CGFloat = 10
    /// 行与行之间额外的缝隙。
    static let gapWithTranslation: CGFloat = 11
    static let gapSingleLanguage: CGFloat = 9

    static func padV(for row: LyricRow, showsSubtitle: Bool = true) -> CGFloat {
        if row.isInterlude { return 8 }
        return (showsSubtitle && (!row.translation.isEmpty || !row.roman.isEmpty)) ? padVWithTranslation : padVSingleLanguage
    }

    static func gap(after row: LyricRow, showsSubtitle: Bool = true) -> CGFloat {
        if row.isInterlude { return 4 }
        return (showsSubtitle && (!row.translation.isEmpty || !row.roman.isEmpty)) ? gapWithTranslation : gapSingleLanguage
    }
    /// 正文字号、字距与译文字号（LyricRowView 与 LyricRowMetrics 共享，保证测量高度完全一致）。
    /// 27.5pt + -0.3pt 字距让常见 12~14 字中文长句在 iPhone 上尽量单行完整呈现，避免末尾落单折行。
    static let fontSize: CGFloat = 27.5
    static let bgVocalFontSize: CGFloat = 20
    static let fontTracking: CGFloat = -0.3
    static let translationFontSize: CGFloat = 17

    static func fontSize(for row: LyricRow) -> CGFloat {
        row.isBackgroundVocal ? bgVocalFontSize : fontSize
    }

    static func fontWeight(for row: LyricRow) -> Font.Weight {
        row.isBackgroundVocal ? .semibold : .bold
    }
    /// 逐字布局单词间距与折行行距（留出上浮空间，避免折行上下撞字）。
    static let wordSpaceWidth: CGFloat = 6
    static let wordLineSpacing: CGFloat = 6
    /// 底部额外可滚留白，防止最后几行被右下角悬浮玻璃按钮遮挡。
    static let bottomScrollPadding: CGFloat = 110
}

/// 动态歌词，照着 Apple Music 做。
///
/// **滚动模型：纯时间插值（没有弹簧积分、没有偏移累加）**
/// 不用 `ScrollView` + `scrollTo`，也不用 SwiftUI 的 `.animation(.delay(...))`（状态藏在黑盒里，
/// 用户中途伸手会和隐式动画打架）。每一行的屏幕位置是：
///
///     screenY(i) = anchorY + tops[i] - (目标滚动位置 + 拖动偏移 + lag(i))
///     lag(i)     = 换行那一刻「它离目标还差多少」× (1 - ease(进度))
///
/// - 换行 / 点选时给每个可见行拍一张快照，动画**从当前实际位置**出发；
/// - 进度只由「距这次换行过了多久」算出来，不积分、不累加，所以永远不会漂；
/// - 每行按 rank 加一点延迟 → 「上面一行先走、下面一行接一行」；
/// - 上一段动画没走完、或这一句唱不到 1 秒（快歌 / 说唱）时 `stepped = false`，
///   所有行同时走，退化成整块平滑滚动，绝不叠浪；
/// - 静止时帧循环自动停，零后台开销。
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
/// - `LyricRowView` 实现了 `Equatable`，动画帧只更新 `.offset`，不重算文字排版。
struct LyricsScroller: View {
    let timeline: LyricsTimeline
    let player: AudioPlayer
    /// 用户是否正在竖向拖动歌词。外层播放页据此锁住横向翻页，避免斜着滑时页面跟着晃。
    @Binding var isDraggingLyrics: Bool

    /// 滚动锚点行（普通句即当前行；同时间戳对唱时取第一行，让两声部一起留在视野内）。
    @State private var currentIndex: Int?
    /// 当前时刻同时活跃的所有行（支持同时间戳对唱 / 和声共亮）。
    @State private var activeIndices: Set<Int> = []
    /// 每行实测高度（行 id → 高度）。没测过的先用估计值——`measurementLayer` 会在载入后一次性量齐。
    @State private var heights: [Int: CGFloat] = [:]
    /// 缓存的行顶部坐标，仅在行高或歌词变化时重算，避免 120Hz 滚动帧里每帧 O(N) 分配。
    @State private var cachedTops: [CGFloat] = []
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
    /// 当前是否正停留在歌词页；停在左侧控制页时暂停 60Hz 轮询，避免后台空转。
    private let isActivePage: Bool
    /// App 内「忽略系统减弱动态效果」开关（设置 → 播放，默认开）。
    private let ignoreSystemReduceMotion: Bool
    /// 用户对当前歌曲手动微调的歌词偏移（秒）；正数提前、负数延后。
    private let userOffset: TimeInterval
    /// 是否显示译文。
    private let showTranslation: Bool
    /// 是否显示拼音 / 罗马音。
    private let showRoman: Bool
    /// 供运行中的 `follow()` 异步循环实时读取最新偏移，不必重启 `.task`。
    @State private var syncedUserOffset: TimeInterval

    private struct FollowTaskID: Equatable {
        let identity: UUID
        let isActivePage: Bool
    }

    /// 实际生效的总歌词偏移（服务端 `offset_ms` + 用户手动微调）。
    private var effectiveOffset: TimeInterval {
        timeline.offset + userOffset
    }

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
        isActivePage: Bool = true,
        ignoreSystemReduceMotion: Bool = false,
        userOffset: TimeInterval = 0,
        showTranslation: Bool = true,
        showRoman: Bool = false
    ) {
        self.timeline = timeline
        self.player = player
        self._isDraggingLyrics = isDraggingLyrics
        self.isActivePage = isActivePage
        self.ignoreSystemReduceMotion = ignoreSystemReduceMotion
        self.userOffset = userOffset
        self.showTranslation = showTranslation
        self.showRoman = showRoman
        self._syncedUserOffset = State(initialValue: userOffset)
        self._preparedIdentity = State(initialValue: timeline.identity)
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
            let tops = currentTops()
            let maxPos = tops.isEmpty ? 0 : (tops.last ?? 0) + LyricsLayout.bottomScrollPadding
            let renderRows = visibleSlice(tops: tops, height: geo.size.height)

            ZStack(alignment: .topLeading) {
                ForEach(renderRows) { row in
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
            .task(id: FollowTaskID(identity: timeline.identity, isActivePage: isActivePage)) {
                await follow()
            }
            .onAppear {
                viewportHeight = geo.size.height
                rebuildTops()
            }
            .onChange(of: geo.size.height) { _, newHeight in
                viewportHeight = newHeight
            }
            .onChange(of: geo.size.width) {
                heights = [:]
                rebuildTops()
            }
            .onChange(of: timeline.identity) {
                heights = [:]
                rebuildTops()
            }
            .onChange(of: showTranslation) {
                reanchorForSubtitleToggle()
            }
            .onChange(of: showRoman) {
                reanchorForSubtitleToggle()
            }
            .onChange(of: userOffset) { _, newValue in
                syncedUserOffset = newValue
            }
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
                onTouchDown: { handleTouchDown() },
                onTouchUp: { handleTouchUp() },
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
            )
        )
        #else
        MacLyricsScrollModifier(dragGesture: macDragGesture(maxPos: maxPos))
        #endif
    }

    // MARK: - 摆位置

    private func estimatedHeight(of row: LyricRow) -> CGFloat {
        // 量过的是含内边距的真实高度；没量过的估计值严格随译文/拼音开关变化，切换前后零落差
        if let measured = heights[row.id] { return measured }
        if row.isInterlude { return 44 + LyricsLayout.padV(for: row) * 2 }
        var fallbackBody: CGFloat = 42
        if showRoman && !row.roman.isEmpty { fallbackBody += 24 }
        if showTranslation && !row.translation.isEmpty { fallbackBody += 30 }
        return fallbackBody + LyricsLayout.padV(for: row, showsSubtitle: showTranslation || showRoman) * 2
    }

    /// 切换译文 / 拼音时立刻按当前锚点行重算坐标原点并平滑收拢，
    /// 保证当前唱到的那一句稳稳钉在原位不往上窜，也不必等下一句才校准。
    private func reanchorForSubtitleToggle() {
        let oldTops = currentTops()
        let anchorID: Int = isBrowsing
            ? nearestRowIndex(to: motion.scrollPosition, tops: oldTops)
            : (currentIndex ?? 0)
        let oldAnchorY = oldTops.indices.contains(anchorID) ? oldTops[anchorID] : motion.targetScroll

        heights = [:]
        let newTops = rowTops()
        cachedTops = newTops
        guard newTops.indices.contains(anchorID) else { return }
        let newAnchorY = newTops[anchorID]

        if isBrowsing {
            motion.shiftCoordinateOrigin(by: newAnchorY - oldAnchorY)
        } else {
            // 先把坐标系原点对齐到新锚点，再用 0.34s 平滑弹簧让上下行顺滑收拢/展开，当前行纹丝不动
            motion.shiftCoordinateOrigin(by: newAnchorY - oldAnchorY)
            let visible = visibleRowIDs(tops: newTops, toPos: newAnchorY)
            motion.springScroll(to: newAnchorY, visibleRowIDs: visible, duration: 0.34)
        }
    }

    /// 每一行顶部在「内容坐标」里的 y（优先读缓存）。
    private func currentTops() -> [CGFloat] {
        if cachedTops.count == timeline.rows.count {
            return cachedTops
        }
        return rowTops()
    }

    private func rebuildTops() {
        cachedTops = rowTops()
    }

    private func rowTops() -> [CGFloat] {
        var result: [CGFloat] = []
        result.reserveCapacity(timeline.rows.count)
        var y: CGFloat = 0
        for row in timeline.rows {
            result.append(y)
            y += estimatedHeight(of: row) + LyricsLayout.gap(after: row, showsSubtitle: showTranslation || showRoman)
        }
        return result
    }

    /// 二分定位当前视口（含适量动画缓冲）的切片，避免跳行时把整首歌几十行同时挂上树导致掉帧卡顿。
    private func visibleSlice(tops: [CGFloat], height: CGFloat) -> ArraySlice<LyricRow> {
        let count = timeline.rows.count
        guard count > 0, tops.count == count else { return timeline.rows[...] }
        let anchorY = height * Self.anchorRatio
        let pos = motion.scrollPosition
        let buffer: CGFloat = max(height * 0.45, 360)
        let minTop = pos - anchorY - buffer
        let maxTop = pos + height - anchorY + buffer

        var low = 0
        var high = count - 1
        while low < high {
            let mid = (low + high) / 2
            if tops[mid] + estimatedHeight(of: timeline.rows[mid]) < minTop {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var startIdx = max(0, low - 1)

        var endIdx = startIdx
        while endIdx < count && tops[endIdx] <= maxTop {
            endIdx += 1
        }
        var upper = min(count, endIdx + 1)

        // 只在短跨度波浪动画时扩展 lag 区间；大跨度点选跳转绝不把中间几十行全部挂载进来。
        if let lagBounds = motion.activeLagBounds, (lagBounds.max - lagBounds.min) <= 24 {
            startIdx = min(startIdx, max(0, lagBounds.min))
            upper = max(upper, min(count, lagBounds.max + 1))
        }
        guard startIdx < upper else { return timeline.rows[0..<0] }
        return timeline.rows[startIdx..<upper]
    }

    /// 记录实测行高；如果变高/变矮的行位于当前锚点上方，同步平移坐标系原点，避免画面跳动。
    private func recordHeight(_ newHeight: CGFloat, for row: LyricRow) {
        let oldHeight = estimatedHeight(of: row)
        guard abs((heights[row.id] ?? 0) - newHeight) > 0.5 else { return }

        let oldTops = currentTops()
        let anchorID: Int?
        if isBrowsing {
            anchorID = nearestRowIndex(to: motion.scrollPosition, tops: oldTops)
        } else {
            anchorID = currentIndex
        }

        heights[row.id] = newHeight
        rebuildTops()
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

    /// 计算一次跳转目标附近会出现在屏幕里的行 id，只给它们挂动画。
    /// `destinationOnly = true` 用于大跨度点选跳转，只给目标屏的行挂位移，避免拉起几十个离屏行。
    private func visibleRowIDs(tops: [CGFloat], toPos: CGFloat, destinationOnly: Bool = false) -> [Int] {
        let anchorY = viewportHeight * Self.anchorRatio
        let margin: CGFloat = max(viewportHeight * 0.45, 340)
        var ids: [Int] = []
        for row in timeline.rows {
            let rowHeight = estimatedHeight(of: row)
            let y2 = anchorY + tops[row.id] - toPos
            let vis2 = y2 + rowHeight > -margin && y2 < viewportHeight + margin
            if vis2 {
                ids.append(row.id)
                continue
            }
            if !destinationOnly {
                let y1 = anchorY + tops[row.id] - motion.scroll(for: row.id)
                let vis1 = y1 + rowHeight > -margin && y1 < viewportHeight + margin
                if vis1 {
                    ids.append(row.id)
                }
            }
        }
        return ids
    }

    @ViewBuilder
    private func rowView(_ row: LyricRow, tops: [CGFloat], width: CGFloat, height: CGFloat) -> some View {
        let anchorY = height * Self.anchorRatio
        // 位置全部由引擎按时间算出来（目标 + 拖动偏移 + 这一行的滞后）
        let screenY = anchorY + tops[row.id] - motion.scroll(for: row.id)
        let rowHeight = estimatedHeight(of: row)
        let isVisible = screenY + rowHeight > -300 && screenY < height + 300
        let isActive = activeIndices.contains(row.id)
        let relative = isActive ? 0 : (row.id - (currentIndex ?? -1))
        // 行自己带左右内边距：文字仍然落在 `sidePadding` 那条线上，多出来的部分是按下时底色的边
        let fullWidth = width + LyricsLayout.padH * 2

        Group {
            if isVisible {
                LyricRowView(
                    row: row,
                    relative: relative,
                    isActive: isActive,
                    isBrowsing: isBrowsing,
                    staggered: staggered,
                    reduceMotion: reduceMotion,
                    showTranslation: showTranslation,
                    showRoman: showRoman,
                    player: player,
                    offset: effectiveOffset,
                    onTap: { select(row) }
                )
                .equatable()
                .frame(width: fullWidth, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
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
                    LyricRowMetrics(row: row, showTranslation: showTranslation, showRoman: showRoman)
                        .frame(width: width + LyricsLayout.padH * 2, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                            recordHeight(newHeight, for: row)
                        }
                }
            }
            .id("\(timeline.identity.uuidString)-\(showTranslation)-\(showRoman)")
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: - 跟随播放

    /// 逐帧问播放器要时间，算出当前活跃行集合；停在控制页时直接休眠，绝不空转。
    private func follow() async {
        if preparedIdentity != timeline.identity {
            preparedIdentity = timeline.identity
            heights = [:]
            rebuildTops()
            isBrowsing = false
            isDraggingLyrics = false
            isTouchDown = false
            #if os(macOS)
            macDidEngage = false
            #endif
            momentumStoppedAt = nil
            seekLock = nil
            currentIndex = nil
            activeIndices = []
            motion.reset(to: 0)
        }

        guard isActivePage else { return }

        var isFirst = true
        while !Task.isCancelled {
            let playbackTime = player.playbackTime() + syncedUserOffset
            let rawActive = timeline.activeIndices(at: playbackTime)
            let (anchor, active) = resolvedSelection(from: rawActive)
            if isFirst || anchor != currentIndex || active != activeIndices {
                advance(to: anchor, active: active, animated: !isFirst)
                isFirst = false
            }
            try? await Task.sleep(for: .milliseconds(player.isPlaying ? 16 : 100))
        }
    }

    /// 在播放器报的活跃行上叠一层「点击钉住」，并支持同时间戳对唱行共同高亮。
    private func resolvedSelection(from rawActive: Set<Int>) -> (anchor: Int?, active: Set<Int>) {
        guard var lock = seekLock else {
            return (rawActive.min(), rawActive)
        }
        let rows = timeline.rows

        if rawActive.contains(lock.index) {
            seekLock = nil
            return (rawActive.min(), rawActive)
        }
        if let first = rawActive.min(),
           rows.indices.contains(first), rows.indices.contains(lock.index),
           abs(rows[first].start - rows[lock.index].start) <= LyricsTimeline.simultaneousThreshold {
            lock.matched = true
            seekLock = lock
            return (rawActive.min(), rawActive)
        }
        if !lock.matched, Date().timeIntervalSince(lock.at) < 1.2 {
            let group = simultaneousGroup(around: lock.index)
            return (group.min(), group)
        }
        seekLock = nil
        return (rawActive.min(), rawActive)
    }

    /// 找出与指定行同时开唱（同 start）的所有声部行下标。
    private func simultaneousGroup(around rowID: Int) -> Set<Int> {
        let rows = timeline.rows
        guard rows.indices.contains(rowID) else { return [] }
        let target = rows[rowID]
        guard !target.isInterlude else { return [rowID] }
        var group: Set<Int> = [rowID]
        var back = rowID - 1
        while back >= 0, !rows[back].isInterlude,
              abs(rows[back].start - target.start) <= LyricsTimeline.simultaneousThreshold {
            group.insert(back)
            back -= 1
        }
        var forward = rowID + 1
        while forward < rows.count, !rows[forward].isInterlude,
              abs(rows[forward].start - target.start) <= LyricsTimeline.simultaneousThreshold {
            group.insert(forward)
            forward += 1
        }
        return group
    }

    private func advance(to index: Int?, active: Set<Int>, animated: Bool) {
        let tops = currentTops()
        guard !tops.isEmpty else {
            currentIndex = index
            activeIndices = active
            return
        }
        let old = min(currentIndex ?? 0, tops.count - 1)
        let new = min(index ?? 0, tops.count - 1)

        // 用户正在翻看：只更新高亮，绝不碰滚动引擎，两股力彻底隔离。
        if isBrowsing {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                currentIndex = index
                activeIndices = active
            }
            return
        }

        if !animated {
            // 第一次（中途点进歌词页）直接停在当前行，不要动画
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                staggered = false
                currentIndex = index
                activeIndices = active
            }
            motion.reset(to: tops[new])
            return
        }

        // 开头制作名单快滚或极快连句（< 0.45s）走无回弹顺滑整块滑行，绝不叠波浪导致抽搐/倒弹；
        // 普通快歌（0.45s ~ 0.85s）走紧凑 Q 弹波浪，常规正文走完整 Apple Music 弹簧波浪。
        let rows = timeline.rows
        let lastActive = active.max() ?? new
        let untilNextLine: TimeInterval = {
            guard rows.indices.contains(lastActive), lastActive + 1 < rows.count else { return .infinity }
            return rows[lastActive + 1].start - rows[new].start
        }()
        let isCreditBurst = rows.indices.contains(new) && rows[new].isCredit
        let isUltraRapid = isCreditBurst || untilNextLine < 0.45
        let fastTempo = !isUltraRapid && untilNextLine < 0.85
        let stepped = !reduceMotion && !isUltraRapid && new != old && abs(new - old) <= 6
        staggered = stepped
        armStaggerReset()
        currentIndex = index
        activeIndices = active

        let targetPos = tops[new]
        let visible = visibleRowIDs(tops: tops, toPos: targetPos)
        let burstDuration = isUltraRapid ? min(max(untilNextLine * 0.85, 0.16), 0.28) : LyricsMotionEngine.moveDuration
        motion.transition(
            to: targetPos,
            oldIndex: old,
            newIndex: new,
            visibleRowIDs: visible,
            stepped: stepped,
            fast: fastTempo,
            reduceMotion: reduceMotion || isUltraRapid,
            duration: burstDuration,
            resetBrowse: true
        )
    }

    /// 外观级联只属于「换行」「点歌词」这一下，过一会儿关掉。
    private func armStaggerReset() {
        staggerReset?.cancel()
        guard staggered else { return }
        staggerReset = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1100))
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
    /// 落指瞬间按停惯性（由原生 UIPanGestureRecognizer 的 touchesBegan 触发，
    /// 不再挂 SwiftUI DragGesture(minimumDistance: 0)，彻底避免抢占外层横向翻页手势）。
    private func handleTouchDown() {
        isTouchDown = true
        resumeTask?.cancel()
        if motion.stopMomentumIfRunning() {
            momentumStoppedAt = Date()
        }
    }

    private func handleTouchUp() {
        isTouchDown = false
        if isBrowsing && !motion.isDragging && !motion.isCoasting {
            scheduleResume()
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
            isDraggingLyrics = false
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
            let tops = currentTops()
            guard !tops.isEmpty else { return }
            let cur = min(currentIndex ?? 0, tops.count - 1)
            let target = tops[cur]
            let visible = visibleRowIDs(tops: tops, toPos: target)
            withAnimation(.easeOut(duration: 0.25)) {
                isBrowsing = false
            }
            motion.springScroll(to: target, visibleRowIDs: visible)
        }
    }

    private func select(_ row: LyricRow) {
        guard !row.isInterlude else { return }
        // 这次按下只是为了按停惯性：不算点歌词
        if let stoppedAt = momentumStoppedAt {
            momentumStoppedAt = nil
            if Date().timeIntervalSince(stoppedAt) < 0.8 { return }
        }
        isDraggingLyrics = false
        isTouchDown = false
        resumeTask?.cancel()
        let tops = currentTops()
        guard tops.indices.contains(row.id) else { return }

        let oldRef = isBrowsing
            ? nearestRowIndex(to: motion.scrollPosition, tops: tops)
            : (currentIndex ?? row.id)

        // 点选任意歌词都走流畅弹簧落位（不再大跨度生硬瞬移，同时限制最大视觉飞行距离防眩晕）。
        let distance = abs(row.id - oldRef)
        let stepped = !reduceMotion && distance <= 6 && distance > 0
        staggered = stepped
        armStaggerReset()
        // 钉住被点的那一行，seek 落地之前高亮不会被播放器的旧读数拉回去
        seekLock = SeekLock(index: row.id, at: Date())

        let group = simultaneousGroup(around: row.id)
        let anchorID = group.min() ?? row.id

        // LyricRowView 内部已有 `.animation(..., value: isBrowsing)`，这里不再套外层 withAnimation，
        // 避免把 ZStack 偏移与状态切换叠进隐式动画里互相打架。
        isBrowsing = false
        currentIndex = anchorID
        activeIndices = group

        let targetPos = tops[anchorID]
        if reduceMotion {
            motion.reset(to: targetPos)
        } else {
            let farJump = distance > 6
            let visible = visibleRowIDs(tops: tops, toPos: targetPos, destinationOnly: farJump)
            motion.transition(
                to: targetPos,
                oldIndex: oldRef,
                newIndex: anchorID,
                visibleRowIDs: visible,
                stepped: stepped,
                fast: distance > 3,
                reduceMotion: false,
                duration: farJump ? 0.42 : LyricsMotionEngine.moveDuration,
                maxLag: max(viewportHeight * 0.75, 360),
                resetBrowse: true
            )
        }
        // 把 AVPlayer.seek 推迟到下一轮 RunLoop，让滚动动画第一帧先丝滑提交到 CoreAnimation，
        // 避免精确 seek 同步抢占 CoreMedia 锁和触发二次 SwiftUI 重绘导致点按瞬间卡顿。
        let seekTo = max(timeline.playbackTime(forLyricTime: row.start) - userOffset, 0)
        Task { @MainActor in
            await Task.yield()
            player.seek(to: seekTo)
        }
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
                .init(color: .black, location: 0.09),
                .init(color: .black, location: 0.72),
                .init(color: .black.opacity(0.45), location: 0.88),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - 滚动动画引擎（纯时间插值）

/// 歌词滚动动画。
///
/// 上一版是「弹簧积分 + 每行偏移累加」：快歌里换行比动画还密时，下面几行会被
/// 越推越远、掉出屏幕，等慢下来再弹回来。那套状态太多、不好控。这一版重写成
/// **纯时间插值**，只有一份简单状态：
///
/// - 每行只存一个 `lag`（换行那一刻离目标还差多少像素）+ 延迟 + 时长；
/// - 每帧位置 = `目标滚动位置 + 拖动偏移 + lag × (1 - ease(进度))`，
///   进度只由「距这次换行过了多久」算出来，**不积分、不累加**，所以永远不会漂；
/// - 换行时给每个可见行拍快照：`lag = 它现在显示在哪 - 新的目标`。
///   动画从**当前实际位置**出发，任何时候再来一次换行都不会跳；
/// - 每行带 `rank × waveStep` 的延迟 → 「上面一行先走、下面一行接一行」；
///   `stepped = false` 时所有行同时走 → 快歌就是整块平滑滚动；
/// - 手指拖动 / 惯性只是叠在目标位置上的 `browseOffset`，和动画完全解耦。
///
/// 想调手感只动「手感参数」那几个常量或 `ease`，不用碰状态机。
@MainActor
@Observable
private final class LyricsMotionEngine {
    /// 一行在换行那一刻「还差多少像素没追上」。
    private struct RowLag {
        var lag: CGFloat
        var delay: Double
        var duration: Double
        /// true 使用解析阻尼弹簧曲线（Apple Music 干脆起步 + 柔和落位）；false 使用无回弹 easeOut。
        var spring: Bool
    }

    /// 每帧更新的时间戳：body 调 `scroll(for:)` 会连带读它，SwiftUI 因此每帧重绘。
    private(set) var now: TimeInterval = 0
    /// 停稳后该停在哪（内容坐标）。
    private(set) var targetScroll: CGFloat = 0
    /// 手指拖动 / 惯性造成的临时偏移，叠在 `targetScroll` 上。
    private(set) var browseOffset: CGFloat = 0

    @ObservationIgnored private var lags: [Int: RowLag] = [:]
    @ObservationIgnored private var animationStartedAt: TimeInterval = 0

    // MARK: 拖动 / 惯性

    @ObservationIgnored private var dragging = false
    @ObservationIgnored private var coasting = false
    @ObservationIgnored private var browseVelocity: CGFloat = 0
    @ObservationIgnored private var dragStartOffset: CGFloat = 0
    @ObservationIgnored private var browseMin: CGFloat = 0
    @ObservationIgnored private var browseMax: CGFloat = .infinity
    @ObservationIgnored private var onMomentumFinished: (() -> Void)?

    // MARK: 帧循环

    @ObservationIgnored private var lastFrameAt: TimeInterval?
    #if os(iOS)
    @ObservationIgnored private var displayLink: CADisplayLink?
    #else
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    #endif

    // MARK: 手感参数（只改这里）

    /// 一次换行，单行弹簧从起步到落稳的时长（秒）。
    nonisolated static let moveDuration: Double = 0.52
    /// 领头行先往上走之后，新当前行跟上的间隔（38ms，衔接更连贯）。
    static let leadStep: Double = 0.038
    /// 下面每一行依次跟上的时间差（44ms），形成流畅连贯的波浪。
    static let waveStep: Double = 0.044
    /// 波浪最多排到第几行；再往下的行并入末档一起走。
    static let waveMaxRank: Int = 8
    /// 每往后一行，弹簧时长略微放柔，做出 Apple Music 的手风琴弹性层次。
    static let waveRankDuration: Double = 0.014

    init() {
        now = Self.clock
        animationStartedAt = now
    }

    private static var clock: TimeInterval {
        #if os(iOS)
        CACurrentMediaTime()
        #else
        Date.timeIntervalSinceReferenceDate
        #endif
    }

    // MARK: - 对外状态

    /// 还有行没追上目标（正在动画）。快歌判断「上一段动画走没走完」用。
    var isAnimating: Bool { !lags.isEmpty }
    /// 当前仍在做波浪/位移补间的行号范围，确保跳转中途不会被视口切片误裁。
    var activeLagBounds: (min: Int, max: Int)? {
        guard let lo = lags.keys.min(), let hi = lags.keys.max() else { return nil }
        return (lo, hi)
    }
    var isDragging: Bool { dragging }
    var isCoasting: Bool { coasting }

    /// 逻辑滚动位置（不含逐行滞后），用来算可见行、找最近行。
    var scrollPosition: CGFloat { targetScroll + browseOffset }

    /// 某一行此刻应该用的滚动位置：目标 + 拖动偏移 + 这一行自己的滞后。
    func scroll(for rowID: Int) -> CGFloat {
        let base = targetScroll + browseOffset
        guard let row = lags[rowID] else { return base }
        let elapsed = now - animationStartedAt - row.delay
        guard elapsed > 0 else { return base + row.lag }
        let progress = min(max(elapsed / max(row.duration, 0.01), 0), 1)
        let factor = row.spring ? Self.springEase(progress) : Self.easeOut(progress)
        return base + row.lag * CGFloat(1 - factor)
    }

    /// 外观（缩放 / 透明度 / 模糊）的级联延迟：和位置波浪同一套节拍。
    static func cascadeDelay(forRank rank: Int) -> Double {
        let clamped = min(max(rank, 0), waveMaxRank)
        if clamped == 0 { return 0 }
        return leadStep + Double(clamped - 1) * waveStep
    }

    /// 换行 / 点选：拍一张「从当前实际位置到新目标」的快照。
    func transition(
        to target: CGFloat,
        oldIndex: Int,
        newIndex: Int,
        visibleRowIDs: [Int],
        stepped: Bool,
        fast: Bool = false,
        reduceMotion: Bool = false,
        duration: Double = LyricsMotionEngine.moveDuration,
        maxLag: CGFloat? = nil,
        resetBrowse: Bool = false
    ) {
        now = Self.clock
        let startedAt = now
        var next: [Int: RowLag] = [:]
        next.reserveCapacity(visibleRowIDs.count)

        let movingForward = newIndex >= oldIndex
        let origin = max(oldIndex, 0)
        // 快歌缩短级联间隔和弹簧时长，保留 Q 弹波浪感而不滞后
        let delayScale = fast ? 0.55 : 1.0
        let baseDuration = fast ? min(duration, 0.44) : duration

        for rowID in visibleRowIDs {
            let current = scroll(for: rowID)
            var lag = current - target
            if let cap = maxLag, abs(lag) > cap {
                lag = lag > 0 ? cap : -cap
            }
            let rank = movingForward ? max(rowID - origin, 0) : max(origin - rowID, 0)
            let clampedRank = min(rank, Self.waveMaxRank)
            let delay = stepped ? Self.cascadeDelay(forRank: clampedRank) * delayScale : 0
            let rowDuration = stepped
                ? baseDuration + Double(clampedRank) * Self.waveRankDuration * delayScale
                : (reduceMotion ? 0.24 : baseDuration)
            next[rowID] = RowLag(
                lag: lag,
                delay: delay,
                duration: rowDuration,
                spring: !reduceMotion
            )
        }

        if resetBrowse { browseOffset = 0 }
        targetScroll = target
        lags = next
        animationStartedAt = startedAt
        startLoopIfNeeded()
    }

    /// 3 秒回位之类：整块平滑回位，没有逐行波浪。
    func springScroll(to target: CGFloat, visibleRowIDs: [Int], duration: Double = 0.52) {
        transition(
            to: target,
            oldIndex: 0,
            newIndex: 0,
            visibleRowIDs: visibleRowIDs,
            stepped: false,
            reduceMotion: false,
            duration: duration,
            resetBrowse: true
        )
    }

    func reset(to position: CGFloat) {
        stopLoop()
        now = Self.clock
        animationStartedAt = now
        targetScroll = position
        browseOffset = 0
        lags.removeAll()
        dragging = false
        coasting = false
        browseVelocity = 0
        onMomentumFinished = nil
    }

    /// 锚点上方有行更新了实测高度：坐标系整体平移，画面不动。
    /// 只平移 `targetScroll` 即可（`scroll(for:)` 已经在 `targetScroll` 上叠加了 `lag`，不能重复加给 `lag`）。
    func shiftCoordinateOrigin(by delta: CGFloat) {
        guard abs(delta) > 0.01 else { return }
        targetScroll += delta
    }

    // MARK: - 拖动 / 惯性

    func beginDrag() {
        dragging = true
        coasting = false
        browseVelocity = 0
        dragStartOffset = browseOffset
        // 如果刚好在波浪中途伸手，立刻清掉等待延迟并快速柔和收拢残余滞后，
        // 绝不让底下的波浪在手指底下继续自己往上爬，也不瞬移。
        flattenActiveLags()
    }

    func updateDrag(translationY: CGFloat, minPos: CGFloat, maxPos: CGFloat) {
        let lower = minPos - targetScroll
        let upper = maxPos - targetScroll
        browseMin = lower
        browseMax = upper
        browseOffset = min(max(dragStartOffset - translationY, lower), upper)
    }

    func endDrag(velocityY: CGFloat, minPos: CGFloat, maxPos: CGFloat, onFinished: @escaping () -> Void) {
        dragging = false
        browseMin = minPos - targetScroll
        browseMax = maxPos - targetScroll
        if abs(velocityY) > 60 {
            coasting = true
            browseVelocity = -velocityY
            onMomentumFinished = onFinished
            startLoopIfNeeded()
        } else {
            coasting = false
            onFinished()
        }
    }

    func cancelDrag() {
        dragging = false
        coasting = false
        browseVelocity = 0
        onMomentumFinished = nil
    }

    func wheelScroll(by deltaY: CGFloat, minPos: CGFloat, maxPos: CGFloat) {
        flattenActiveLags()
        browseMin = minPos - targetScroll
        browseMax = maxPos - targetScroll
        browseOffset = min(max(browseOffset - deltaY, browseMin), browseMax)
    }

    /// 把正在等待或走了一半的波浪清零延迟、切到 0.16s 无回弹快速收拢，避免和用户拖动打架。
    private func flattenActiveLags() {
        guard !lags.isEmpty else { return }
        now = Self.clock
        let base = targetScroll + browseOffset
        var settled: [Int: RowLag] = [:]
        settled.reserveCapacity(lags.count)
        for id in lags.keys {
            let remaining = scroll(for: id) - base
            if abs(remaining) > 0.3 {
                settled[id] = RowLag(lag: remaining, delay: 0, duration: 0.16, spring: false)
            }
        }
        lags = settled
        animationStartedAt = now
        if !lags.isEmpty { startLoopIfNeeded() }
    }

    /// 落指瞬间按停惯性（返回原本是否在滑行）。
    func stopMomentumIfRunning() -> Bool {
        guard coasting else { return false }
        coasting = false
        browseVelocity = 0
        onMomentumFinished = nil
        return true
    }

    // MARK: - 缓动（解析阻尼弹簧，干脆起步 + Apple Music 轻微弹性落位，零数值漂移）

    /// 归一化欠阻尼弹簧（ζ = 0.68, ω = 10.6）：起步干脆、到位带约 5% 的 Q 弹回弹缓冲，
    /// 由时间直接解析求值，永远不会积分漂移，也不受系统减弱动态效果影响。
    private static func springEase(_ progress: Double) -> Double {
        let t = min(max(progress, 0), 1)
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        let zeta = 0.68
        let omega = 10.6
        let wd = omega * sqrt(1 - zeta * zeta)
        let decay = exp(-zeta * omega * t)
        let raw = 1 - decay * (cos(wd * t) + (zeta / sqrt(1 - zeta * zeta)) * sin(wd * t))
        let endDecay = exp(-zeta * omega)
        let endRaw = 1 - endDecay * (cos(wd) + (zeta / sqrt(1 - zeta * zeta)) * sin(wd))
        return raw / endRaw
    }

    /// 无回弹 easeOutCubic（用于减弱动态效果与拖动中途快速收拢残余波浪）。
    private static func easeOut(_ progress: Double) -> Double {
        let p = min(max(progress, 0), 1)
        let inv = 1 - p
        return 1 - inv * inv * inv
    }

    // MARK: - 帧循环

    private func startLoopIfNeeded() {
        #if os(iOS)
        guard displayLink == nil else { return }
        lastFrameAt = Self.clock
        let proxy = DisplayLinkProxy(engine: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        #else
        guard frameTask == nil else { return }
        lastFrameAt = Self.clock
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
        lastFrameAt = nil
        #if os(iOS)
        displayLink?.invalidate()
        displayLink = nil
        #else
        frameTask?.cancel()
        frameTask = nil
        #endif
    }

    fileprivate func tick() {
        let time = Self.clock
        let dt = min(max(time - (lastFrameAt ?? time), 0.001), 0.1)
        lastFrameAt = time
        now = time

        if coasting { advanceMomentum(dt: dt) }

        if !lags.isEmpty {
            var remaining: [Int: RowLag] = [:]
            remaining.reserveCapacity(lags.count)
            for (id, lag) in lags where time - animationStartedAt < lag.delay + lag.duration {
                remaining[id] = lag
            }
            lags = remaining
        }

        if lags.isEmpty && !coasting {
            stopLoop()
        }
    }

    private func advanceMomentum(dt: Double) {
        var velocity = browseVelocity
        velocity *= CGFloat(exp(-dt * 3.2))
        let proposed = browseOffset + velocity * CGFloat(dt)
        let clamped = min(max(proposed, browseMin), browseMax)
        browseOffset = clamped
        if clamped != proposed || abs(velocity) < 20 {
            coasting = false
            browseVelocity = 0
            let finished = onMomentumFinished
            onMomentumFinished = nil
            finished?()
        } else {
            browseVelocity = velocity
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
private final class LyricsVerticalPanRecognizer: UIPanGestureRecognizer {
    var onTouchDown: (() -> Void)?
    var onTouchUp: (() -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        onTouchDown?()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        onTouchUp?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        onTouchUp?()
    }
}

private struct LyricsPanGesture: UIGestureRecognizerRepresentable {
    let onTouchDown: () -> Void
    let onTouchUp: () -> Void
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
            // 仅在明确竖滑时接管（竖向位移/速度明显大于横向），横滑直接交还给外层横向翻页返回控制页。
            if abs(translation.x) + abs(translation.y) > 0.5 {
                return abs(translation.y) > abs(translation.x) * 1.35
            }
            return abs(velocity.y) > abs(velocity.x) * 1.35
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
            // 绝不阻塞外层横向翻页 ScrollView 的 pan 手势，确保歌词页随时可以右滑回到控制界面。
            if let scrollView = otherGestureRecognizer.view as? UIScrollView,
               scrollView.contentSize.width > scrollView.bounds.width + 1 {
                return false
            }
            // 只抢占外层 .sheet 的下拉关闭手势，防止竖滑歌词时弹窗跟着橡皮筋抖动。
            let typeName = String(describing: type(of: otherGestureRecognizer))
            return typeName.contains("Sheet") || typeName.contains("Dismiss")
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> LyricsVerticalPanRecognizer {
        let pan = LyricsVerticalPanRecognizer()
        pan.maximumNumberOfTouches = 1
        // 仅在竖滑真正进入 .began 时取消按钮按压态，防止滑完歌词松手误触跳转；横滑时直接 .failed，不会影响外层翻页。
        pan.cancelsTouchesInView = true
        pan.onTouchDown = onTouchDown
        pan.onTouchUp = onTouchUp
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: LyricsVerticalPanRecognizer, context: Context) {
        recognizer.onTouchDown = onTouchDown
        recognizer.onTouchUp = onTouchUp
    }

    func handleUIGestureRecognizerAction(_ recognizer: LyricsVerticalPanRecognizer, context: Context) {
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

private struct IOSLyricsScrollModifier: ViewModifier {
    let panGesture: LyricsPanGesture

    func body(content: Content) -> some View {
        content
            .gesture(panGesture)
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

/// 歌词行原生按钮样式：用 ButtonStyle 代替 `.onLongPressGesture(minimumDuration: 60)`，
/// 让外层 `ScrollView(.horizontal)` 在横向滑动时能原生接管并取消按压高亮，不再卡死左右翻页。
private struct LyricRowButtonStyle: ButtonStyle {
    let scaleAnchor: UnitPoint
    let isInterlude: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && !isInterlude
        configuration.label
            // 底色画在模糊 / 淡出之外：远处的行被压得很淡，按下去的反馈却要清清楚楚
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(pressed ? 0.14 : 0))
                    .animation(.easeOut(duration: 0.16), value: pressed)
            }
            // Apple Music 风格的轻按回弹手感
            .scaleEffect(pressed ? 0.97 : 1, anchor: scaleAnchor)
            .animation(.spring(response: 0.24, dampingFraction: 0.7), value: pressed)
    }
}

private struct LyricRowView: View {
    let row: LyricRow
    /// 相对当前行的位置：负数唱过了，0 正在唱，正数还没唱。
    let relative: Int
    /// 是否处于当前活跃集合（支持同时间戳对唱多行同时点亮）。
    let isActive: Bool
    let isBrowsing: Bool
    let staggered: Bool
    /// 合成后的「减弱动态效果」（系统开了且 App 内没忽略）。由 `LyricsScroller` 显式传下来：
    /// 系统的 `accessibilityReduceMotion` 是只读环境值，覆盖不了。
    let reduceMotion: Bool
    let showTranslation: Bool
    let showRoman: Bool
    /// 传引用而不是传时间：这样只有「当前行」会订阅 `elapsed`，别的行不会被 0.25s 的进度叫醒。
    let player: AudioPlayer
    let offset: TimeInterval
    let onTap: () -> Void

    private var isCurrent: Bool { isActive }
    private var horizontalAlignment: HorizontalAlignment { row.isSecondaryVoice ? .trailing : .leading }
    private var frameAlignment: Alignment { row.isSecondaryVoice ? .topTrailing : .topLeading }
    private var textAlignment: TextAlignment { row.isSecondaryVoice ? .trailing : .leading }
    private var scaleAnchor: UnitPoint { row.isSecondaryVoice ? .topTrailing : .topLeading }

    /// 一行里每个字的「已唱比例」：唱过的整行写死 1，没唱的写死 0，只有当前行才跟着时间走。
    private func progress(of token: LyricToken, at time: TimeInterval) -> Double {
        if !isCurrent {
            return relative < 0 ? 1 : 0
        }
        return token.progress(at: time)
    }

    var body: some View {
        // 只有当前逐字行读 elapsed：暂停时拖进度条，TimelineView 不调度，靠它把当前行叫醒重算
        let _ = (isCurrent && (row.hasWordTiming || row.isInterlude)) ? player.elapsed : 0

        Button(action: onTap) {
            content
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, LyricsLayout.padH)
                .padding(.vertical, LyricsLayout.padV(for: row, showsSubtitle: showTranslation || showRoman))
                .frame(maxWidth: .infinity, alignment: frameAlignment)
                .contentShape(Rectangle())
                .scaleEffect(scale, anchor: scaleAnchor)
                .opacity(rowOpacity)
                .blur(radius: blurRadius)
                // 缩放 / 透明度 / 模糊采用与 LyricsMotionEngine (ζ=0.68) 同节拍的 Q 弹曲线
                .animation(
                    reduceMotion
                        ? .easeOut(duration: 0.22)
                        : .spring(response: 0.44, dampingFraction: 0.72).delay(cascadeDelay),
                    value: relative
                )
                .animation(.easeOut(duration: 0.28), value: isBrowsing)
        }
        .buttonStyle(LyricRowButtonStyle(scaleAnchor: scaleAnchor, isInterlude: row.isInterlude))
        .disabled(row.isInterlude)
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
            VStack(alignment: horizontalAlignment, spacing: 8) {
                if row.hasWordTiming {
                    // 仅当前行与刚刚唱完的上一行保留扫光层（供 0.32s 柔和淡出），避免多行叠加离屏图层。
                    let withFill = isCurrent || relative == -1

                    TimelineView(.animation(paused: !(isCurrent && player.isPlaying))) { _ in
                        let time = player.playbackTime() + offset
                        LyricFlowLayout(
                            spaceWidth: LyricsLayout.wordSpaceWidth,
                            lineSpacing: LyricsLayout.wordLineSpacing,
                            alignment: horizontalAlignment
                        ) {
                            ForEach(Array(row.tokens.enumerated()), id: \.offset) { _, token in
                                LyricWordView(
                                    text: token.text,
                                    progress: progress(of: token, at: time),
                                    duration: max(token.end - token.start, 0),
                                    active: isCurrent,
                                    withFill: withFill,
                                    reduceMotion: reduceMotion
                                )
                                .equatable()
                                .layoutValue(
                                    key: LyricFlowItem.self,
                                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                                )
                            }
                        }
                        .font(.system(size: LyricsLayout.fontSize(for: row), weight: LyricsLayout.fontWeight(for: row)))
                        .tracking(LyricsLayout.fontTracking)
                    }
                } else {
                    // 普通 LRC（无真实逐字时间）：直接用系统原生 Text 整行柔和点亮。
                    Text(row.plainText)
                        .font(.system(size: LyricsLayout.fontSize(for: row), weight: LyricsLayout.fontWeight(for: row)))
                        .tracking(LyricsLayout.fontTracking)
                        .multilineTextAlignment(textAlignment)
                        .lineSpacing(LyricsLayout.wordLineSpacing)
                        .foregroundStyle(Color.white.opacity(isCurrent ? 1.0 : 0.50))
                        .animation(.easeOut(duration: 0.32), value: isCurrent)
                }

                if showRoman && !row.roman.isEmpty {
                    Text(row.roman)
                        .font(.system(size: 14.5, weight: .medium))
                        .multilineTextAlignment(textAlignment)
                        .foregroundStyle(Color.white.opacity((isCurrent || isBrowsing) ? 0.72 : 0.42))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: scaleAnchor)))
                        .animation(.easeOut(duration: 0.32), value: isCurrent)
                }

                if showTranslation && !row.translation.isEmpty {
                    Text(row.translation)
                        .font(.system(size: LyricsLayout.translationFontSize, weight: .semibold))
                        .multilineTextAlignment(textAlignment)
                        .foregroundStyle(Color.white.opacity((isCurrent || isBrowsing) ? 0.78 : 0.48))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: scaleAnchor)))
                        .animation(.easeOut(duration: 0.35), value: isCurrent)
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: showTranslation)
            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: showRoman)
        }
    }

    // MARK: 随距离变化的外观

    private var scale: CGFloat {
        if row.isInterlude { return isCurrent ? 1 : 0.5 }
        if isCurrent { return 1.0 }
        if isBrowsing { return 0.97 }
        return 0.95
    }

    private var rowOpacity: Double {
        if row.isInterlude { return isCurrent ? 1 : 0 }
        if isCurrent { return row.isSecondaryVoice ? 0.94 : 1 }
        if isBrowsing { return 0.92 }
        // Apple Music：避免「文字 0.32 × 整行 0.34 = 0.11」双重叠暗导致发灰看不清，
        // 保持通透的半透明白层次。
        if relative < 0 {
            return relative == -1 ? 0.48 : 0.26
        }
        return max(0.46, 0.88 - 0.08 * Double(relative - 1))
    }

    private var blurRadius: CGFloat {
        if row.isInterlude || isCurrent || isBrowsing || reduceMotion { return 0 }
        let dist = abs(relative)
        if relative < 0 {
            return min(0.8 + 0.65 * CGFloat(dist - 1), 2.6)
        }
        return min(0.5 + 0.45 * CGFloat(dist - 1), 2.2)
    }

    private var cascadeDelay: Double {
        guard staggered, !reduceMotion else { return 0 }
        if relative >= 0 {
            return LyricsMotionEngine.cascadeDelay(forRank: relative)
        }
        // 已唱完行率先收束，保持波浪连贯
        return 0
    }
}

/// 比较时忽略 `onTap`：闭包没法比较，带着它 SwiftUI 就认为每一行的输入「每次都变了」，
/// 手指每动一下，屏幕上所有行（包括当前行的换行布局）都会重新求值。
extension LyricRowView: Equatable {
    static func == (lhs: LyricRowView, rhs: LyricRowView) -> Bool {
        lhs.row == rhs.row
            && lhs.relative == rhs.relative
            && lhs.isActive == rhs.isActive
            && lhs.isBrowsing == rhs.isBrowsing
            && lhs.staggered == rhs.staggered
            && lhs.reduceMotion == rhs.reduceMotion
            && lhs.showTranslation == rhs.showTranslation
            && lhs.showRoman == rhs.showRoman
            && lhs.player === rhs.player
            && lhs.offset == rhs.offset
    }
}

/// 只用来量高度的版本：版式必须和 `LyricRowView` 的内容完全一致（字号、间距、换行布局 / 原生 LRC），
/// 但不带扫光、动画这些，量完就拆。
private struct LyricRowMetrics: View {
    let row: LyricRow
    let showTranslation: Bool
    let showRoman: Bool

    private var horizontalAlignment: HorizontalAlignment { row.isSecondaryVoice ? .trailing : .leading }
    private var frameAlignment: Alignment { row.isSecondaryVoice ? .topTrailing : .topLeading }
    private var textAlignment: TextAlignment { row.isSecondaryVoice ? .trailing : .leading }

    var body: some View {
        if row.isInterlude {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, LyricsLayout.padH)
                .padding(.vertical, LyricsLayout.padV(for: row, showsSubtitle: showTranslation || showRoman))
        } else {
            VStack(alignment: horizontalAlignment, spacing: 8) {
                if row.hasWordTiming {
                    LyricFlowLayout(
                        spaceWidth: LyricsLayout.wordSpaceWidth,
                        lineSpacing: LyricsLayout.wordLineSpacing,
                        alignment: horizontalAlignment
                    ) {
                        ForEach(Array(row.tokens.enumerated()), id: \.offset) { _, token in
                            Text(token.text)
                                .lineLimit(1)
                                .layoutValue(
                                    key: LyricFlowItem.self,
                                    value: LyricFlowInfo(spaceAfter: token.spaceAfter, breakAfter: token.breakAfter)
                                )
                        }
                    }
                    .font(.system(size: LyricsLayout.fontSize(for: row), weight: LyricsLayout.fontWeight(for: row)))
                    .tracking(LyricsLayout.fontTracking)
                } else {
                    Text(row.plainText)
                        .font(.system(size: LyricsLayout.fontSize(for: row), weight: LyricsLayout.fontWeight(for: row)))
                        .tracking(LyricsLayout.fontTracking)
                        .multilineTextAlignment(textAlignment)
                        .lineSpacing(LyricsLayout.wordLineSpacing)
                }

                if showRoman && !row.roman.isEmpty {
                    Text(row.roman)
                        .font(.system(size: 14.5, weight: .medium))
                        .multilineTextAlignment(textAlignment)
                }

                if showTranslation && !row.translation.isEmpty {
                    Text(row.translation)
                        .font(.system(size: LyricsLayout.translationFontSize, weight: .semibold))
                        .multilineTextAlignment(textAlignment)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, LyricsLayout.padH)
            .padding(.vertical, LyricsLayout.padV(for: row, showsSubtitle: showTranslation || showRoman))
            .frame(maxWidth: .infinity, alignment: frameAlignment)
        }
    }
}

// MARK: - 一个字

private struct LyricWordView: View, Equatable {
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
        // 长音权重（0...1）：超过 0.45 秒的拖腔字用平滑的亮度柔光（256 级 alpha，无像素网格阶梯感）表达余韵
        let sustain = min(max((duration - 0.45) / 0.9, 0), 1)
        let singingPulse = sin(p * .pi)
        // 仅在「正在扫过当前字」期间点亮柔光；半径在整行激活期间保持恒定，
        // 避免字中段 glowRadius 在 0↔8 间突变触发离屏阴影缓冲重建卡顿。
        let glowOpacity = (active && withFill && !reduceMotion && p > 0.001 && p < 0.999)
            ? (0.18 + 0.28 * sustain) * singingPulse
            : 0
        let glowRadius: CGFloat = (active && withFill && !reduceMotion) ? 7 : 0

        // 几何上浮只在前 0.38 秒内流畅完成，绝不把 2pt 位移摊到 2~3 秒长音上导致「每秒跳 1 个像素」的顿挫感；
        // 所有字上浮终点统一为 -2.0pt，长音期间靠扫光与柔光平滑过渡，基线纹丝不动、零锯齿抖动。
        let liftSpan = min(max(duration, 0.12), 0.38)
        let liftP = duration > 0.001 ? min(max((p * duration) / liftSpan, 0), 1) : (p >= 0.5 ? 1 : 0)
        let liftEased = liftP * liftP * (3 - 2 * liftP)
        let liftY: CGFloat = (active && !reduceMotion) ? -2.0 * CGFloat(liftEased) : 0

        Text(text)
            .lineLimit(1)
            .foregroundStyle(Color.white.opacity(active ? 0.38 : 0.50))
            .overlay(alignment: .leading) {
                if withFill {
                    // 保持单一稳定视图结构，绝不在扫光中途切换 if/else 导致 CALayer 销毁重建掉帧。
                    Text(text)
                        .lineLimit(1)
                        .foregroundStyle(Color.white)
                        .mask { SoftEdgeMask(progress: p) }
                        .shadow(color: .white.opacity(glowOpacity), radius: glowRadius, x: 0, y: 0)
                        .opacity(active ? 1 : 0)
                        .animation(.easeInOut(duration: 0.32), value: active)
                }
            }
            .offset(y: liftY)
            .animation(.easeInOut(duration: 0.32), value: active)
    }
}

/// 带居中羽化边缘的从左到右揭开。
///
/// 以前 `edge = p * (1 + 0.42)` 会让羽化前沿提前跑出 42%，拉长音唱到 70% 时整字就提前亮满，
/// 视觉上明显「超过人声」。改为以 `p` 为中心做对称窄羽化（`feather = 0.24`），
/// 并在两端自然收口，拉长音全程紧咬人声不超前。
private struct SoftEdgeMask: View {
    let progress: Double
    var feather: Double = 0.24

    var body: some View {
        // 始终保持单一 LinearGradient 视图类型：绝不在 0 / 0...1 / 1 之间切换 Color 与 LinearGradient，
        // 彻底消除每个字起唱与唱完瞬间销毁重建 CALayer 遮罩带来的微掉帧。
        let p = min(max(progress, 0), 1)
        let half = feather * 0.5
        let solid: Double = p <= 0.001 ? 0 : (p >= 0.999 ? 1 : min(max(p - half, 0), 1))
        let clear: Double = p <= 0.001 ? 0 : (p >= 0.999 ? 1 : min(max(p + half, 0), 1))
        let leadingColor: Color = p <= 0.001 ? .clear : .white
        let trailingColor: Color = p >= 0.999 ? .white : .clear

        LinearGradient(
            stops: [
                .init(color: leadingColor, location: 0),
                .init(color: leadingColor, location: solid),
                .init(color: trailingColor, location: clear),
                .init(color: trailingColor, location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

// MARK: - 间奏

/// 间奏 / 前奏三点（Apple Music 质感）：
/// 1. 进场：三颗点带 80ms 错峰轻弹出现，不生硬；
/// 2. 过程：按时间依次从雾白点亮到纯白（直观感知还剩多久开口），叠加柔和的相位波浪呼吸；
/// 3. 临唱收束：下一句开始前 0.65s 先轻微蓄力膨胀提示「准备开唱」，最后 0.4s 柔和缩隐让位。
private struct InterludeDots: View {
    let row: LyricRow
    let isCurrent: Bool
    let player: AudioPlayer
    let offset: TimeInterval

    private static func backOut(_ t: Double) -> Double {
        let p = min(max(t, 0), 1)
        let c1 = 1.70158
        let c3 = c1 + 1
        let inv = p - 1
        return 1 + c3 * inv * inv * inv + c1 * inv * inv
    }

    /// 临唱前 0.65s 蓄力轻膨 → 最后 0.40s 柔和收束淡出（抽成纯函数避免 @ViewBuilder 误判 if/else）。
    private static func exitEnvelope(remaining: TimeInterval, total: TimeInterval) -> (scale: Double, opacity: Double) {
        let exitWindow = min(0.65, total * 0.45)
        let anticSpan = exitWindow * 0.38
        let shrinkSpan = max(exitWindow - anticSpan, 0.05)

        if remaining < shrinkSpan {
            let u = min(max(remaining / shrinkSpan, 0), 1)
            let smooth = u * u * (3 - 2 * u)
            return (0.32 + 0.82 * smooth, smooth)
        } else if remaining < exitWindow {
            let u = min(max((exitWindow - remaining) / max(anticSpan, 0.05), 0), 1)
            let swell = sin(u * .pi * 0.5)
            return (1.0 + 0.14 * swell, 1.0)
        }
        return (1.0, 1.0)
    }

    var body: some View {
        let _ = isCurrent ? player.elapsed : 0

        TimelineView(.animation(paused: !(isCurrent && player.isPlaying))) { _ in
            let time = player.playbackTime() + offset
            let total = max(row.end - row.start, 0.1)
            let elapsedInRow = max(time - row.start, 0)
            let fraction = min(max(elapsedInRow / total, 0), 1)
            let remaining = max(row.end - time, 0)
            let exit = Self.exitEnvelope(remaining: remaining, total: total)

            HStack(spacing: 11) {
                ForEach(0..<3, id: \.self) { index in
                    // 错峰弹性进场（每颗点晚 80ms）
                    let dotEnterT = min(max((elapsedInRow - Double(index) * 0.08) / 0.36, 0), 1)
                    let dotEnterScale = Self.backOut(dotEnterT)
                    let dotEnterOpacity = min(max(dotEnterT * 1.4, 0), 1)

                    // 顺序进度点亮（smoothstep）
                    let raw = min(max(fraction * 3.0 - Double(index), 0), 1)
                    let lit = raw * raw * (3 - 2 * raw)

                    // 去掉 1~2pt 的上下 offset 位移（小圆点慢速纵向移动会被像素网格吸附成一格一格的顿挫）；
                    // 改为水平基线纹丝不动 + 纯缩放呼吸与柔和亮度波浪，配合 drawingGroup 做 Metal 亚像素抗锯齿。
                    let phase = time * 2.0 * .pi / 2.0 - Double(index) * 0.65
                    let wave = sin(phase)
                    let breathe = 1.0 + (0.06 + 0.11 * lit) * wave

                    let dotScale = max(0.01, dotEnterScale * (0.86 + 0.18 * lit) * breathe)
                    let dotOpacity = min(max(dotEnterOpacity * (0.24 + 0.72 * lit + 0.06 * wave), 0), 1)

                    Circle()
                        .fill(Color.white)
                        .opacity(dotOpacity)
                        .frame(width: 12, height: 12)
                        .shadow(color: .white.opacity(0.18 * lit), radius: 3 * lit, x: 0, y: 0)
                        .scaleEffect(dotScale)
                }
            }
            .scaleEffect(exit.scale, anchor: .center)
            .opacity(exit.opacity)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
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
    var spaceWidth: CGFloat = 8
    var lineSpacing: CGFloat = 8
    var alignment: HorizontalAlignment = .leading

    struct Cache {
        var sizes: [CGSize] = []
        var baselines: [CGFloat] = []
        var lastWidth: CGFloat?
        var lastAlignment: HorizontalAlignment?
        var cachedSize: CGSize = .zero
        var cachedFrames: [CGRect] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        var cache = Cache()
        measure(subviews: subviews, into: &cache)
        return cache
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        // 120Hz 扫光只变 progress，不改字号和文字内容；仅在 token 数量变化时重新量尺寸。
        if cache.sizes.count != subviews.count {
            measure(subviews: subviews, into: &cache)
            cache.lastWidth = nil
        }
    }

    private func measure(subviews: Subviews, into cache: inout Cache) {
        var sizes: [CGSize] = []
        var baselines: [CGFloat] = []
        sizes.reserveCapacity(subviews.count)
        baselines.reserveCapacity(subviews.count)
        for subview in subviews {
            let dims = subview.dimensions(in: .unspecified)
            sizes.append(CGSize(width: dims.width, height: dims.height))
            baselines.append(dims[.firstTextBaseline])
        }
        cache.sizes = sizes
        cache.baselines = baselines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arrange(width: proposal.width, subviews: subviews, cache: &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let result = arrange(width: bounds.width, subviews: subviews, cache: &cache)
        for (index, frame) in result.frames.enumerated() where index < subviews.count {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> (size: CGSize, frames: [CGRect]) {
        if cache.sizes.count != subviews.count {
            measure(subviews: subviews, into: &cache)
            cache.lastWidth = nil
        }

        if let lastW = cache.lastWidth,
           cache.lastAlignment == alignment,
           cache.cachedFrames.count == subviews.count,
           (width == nil && !lastW.isFinite) || (width != nil && abs((width ?? 0) - lastW) < 0.5) {
            return (cache.cachedSize, cache.cachedFrames)
        }

        let limit = width ?? .infinity
        let sizes = cache.sizes
        let baselines = cache.baselines
        var frames = Array(repeating: CGRect.zero, count: subviews.count)

        // 先按视觉行分组，再统一做基线对齐与对唱右对齐
        struct PlacedToken {
            let index: Int
            let x: CGFloat
            let width: CGFloat
            let height: CGFloat
            let baseline: CGFloat
        }
        struct VisualRow {
            var tokens: [PlacedToken]
            var contentWidth: CGFloat
            var ascent: CGFloat
            var descent: CGFloat
            var height: CGFloat { ascent + descent }
        }

        var visualRows: [VisualRow] = []
        var currentTokens: [PlacedToken] = []
        var x: CGFloat = 0
        var rowContentWidth: CGFloat = 0
        var rowAscent: CGFloat = 0
        var rowDescent: CGFloat = 0
        var maxX: CGFloat = 0
        var index = 0

        func flushRow() {
            guard !currentTokens.isEmpty else { return }
            visualRows.append(VisualRow(
                tokens: currentTokens,
                contentWidth: rowContentWidth,
                ascent: rowAscent,
                descent: rowDescent
            ))
            maxX = max(maxX, rowContentWidth)
            currentTokens.removeAll(keepingCapacity: true)
            x = 0
            rowContentWidth = 0
            rowAscent = 0
            rowDescent = 0
        }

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
                flushRow()
            }

            // 超长无空格单词兜底：按比例压缩到行宽以内，配合 minimumScaleFactor 防止右侧裁切
            let scale: CGFloat = (limit.isFinite && unitWidth > limit && unitWidth > 0)
                ? (limit / unitWidth)
                : 1

            var cursor = x
            for i in index...end {
                let tokenWidth = sizes[i].width * scale
                let tokenHeight = sizes[i].height
                let baseline = baselines[i]
                currentTokens.append(PlacedToken(
                    index: i,
                    x: cursor,
                    width: tokenWidth,
                    height: tokenHeight,
                    baseline: baseline
                ))
                cursor += tokenWidth
                rowAscent = max(rowAscent, baseline)
                rowDescent = max(rowDescent, max(tokenHeight - baseline, 0))
            }
            rowContentWidth = cursor
            x = cursor + trailing
            index = end + 1
        }
        flushRow()

        let totalWidth = limit.isFinite ? limit : maxX
        var y: CGFloat = 0
        for (rowIdx, row) in visualRows.enumerated() {
            let offsetX: CGFloat = (alignment == .trailing && limit.isFinite)
                ? max(totalWidth - row.contentWidth, 0)
                : 0
            for item in row.tokens {
                let itemY = y + (row.ascent - item.baseline)
                frames[item.index] = CGRect(
                    x: offsetX + item.x,
                    y: itemY,
                    width: item.width,
                    height: item.height
                )
            }
            y += row.height
            if rowIdx + 1 < visualRows.count {
                y += lineSpacing
            }
        }

        let finalSize = CGSize(width: totalWidth, height: y)
        cache.lastWidth = limit
        cache.lastAlignment = alignment
        cache.cachedSize = finalSize
        cache.cachedFrames = frames
        return (finalSize, frames)
    }
}
