import SwiftUI
import Observation
import TonicCore

/// 一行歌词的版式常量。
///
/// 行间距不再是「行与行之间一段空白」，而是**每一行自己带上下内边距**：
/// 这样相邻两行的可点击区域是首尾相接的，点在两句之间的空隙里也算点中，
/// 按下时的底色（Apple Music 的圆角高亮）也有地方画。
/// `LyricRowView`、`LyricRowMetrics`、`LyricsScroller` 三处必须用同一组数，否则量出来的高度和画出来的对不上。
enum LyricsLayout {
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
    /// 每行实测高度（行 id → 高度）。按「译文/拼音开关组合」分别缓存，切换译文瞬间 0ms 命中不再全量重测卡顿 250ms。
    @State private var heights: [Int: CGFloat] = [:]
    @State private var heightsByMode: [Int: [Int: CGFloat]] = [:]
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
    /// 是否显示拼音 / 繁体副行。
    private let showRoman: Bool
    /// 翻译目标语言（简体中文 / 繁体中文）。
    private let translationLanguage: LyricTranslationLanguage
    /// 「拼」按钮模式（逐字 Pinyin / 底部繁体中文）。
    private let romanMode: LyricRomanMode
    /// 歌词视觉样式（普通 / 动感 / 立体 / 打字机 / 星尘 / 流沙 / 故障 / 光绘 / 翻牌 / 实时PV / 转轮 / 全息）。
    private let lyricStyle: LyricVisualStyle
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
        showRoman: Bool = false,
        translationLanguage: LyricTranslationLanguage = .simplified,
        romanMode: LyricRomanMode = .pinyin,
        lyricStyle: LyricVisualStyle = .dynamic
    ) {
        self.timeline = timeline
        self.player = player
        self._isDraggingLyrics = isDraggingLyrics
        self.isActivePage = isActivePage
        self.ignoreSystemReduceMotion = ignoreSystemReduceMotion
        self.userOffset = userOffset
        self.showTranslation = showTranslation
        self.showRoman = showRoman
        self.translationLanguage = translationLanguage
        self.romanMode = romanMode
        self.lyricStyle = lyricStyle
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
                let anchorID: Int? = isBrowsing
                    ? nearestRowIndex(to: motion.scrollPosition, tops: currentTops())
                    : currentIndex
                let oldTops = currentTops()
                let anchorOffset: CGFloat? = {
                    guard let anchorID, oldTops.indices.contains(anchorID) else { return nil }
                    return oldTops[anchorID] - motion.scrollPosition
                }()
                heights = [:]
                heightsByMode = [:]
                rebuildTops()
                let newTops = currentTops()
                if let anchorID, let anchorOffset, newTops.indices.contains(anchorID) {
                    motion.reset(to: newTops[anchorID] - anchorOffset)
                }
            }
            .onChange(of: timeline.identity) {
                heights = [:]
                heightsByMode = [:]
                rebuildTops()
            }
            .onChange(of: showTranslation) {
                reanchorForSubtitleToggle()
            }
            .onChange(of: showRoman) {
                reanchorForSubtitleToggle()
            }
            .onChange(of: romanMode) {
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

    /// 当前「译文 / 拼音 / 繁体」开关组合的紧凑缓存键。
    private var subtitleModeKey: Int {
        (showTranslation ? 1 : 0) | (showRoman ? 2 : 0) | (romanMode == .traditional ? 4 : 0)
    }

    /// 切换译文 / 拼音时立刻按当前锚点行重算坐标原点并平滑收拢；
    /// 优先命中按开关组合缓存的行高，彻底消除全量重建测量层带来的 ~250ms 主线程卡顿。
    private func reanchorForSubtitleToggle() {
        let oldTops = currentTops()
        let anchorID: Int = isBrowsing
            ? nearestRowIndex(to: motion.scrollPosition, tops: oldTops)
            : (currentIndex ?? 0)
        let oldAnchorY = oldTops.indices.contains(anchorID) ? oldTops[anchorID] : motion.targetScroll

        let newKey = subtitleModeKey
        if let cached = heightsByMode[newKey], !cached.isEmpty {
            heights = cached
        } else {
            // 首次切到新模式：仅丢弃真正含译文或拼音的行高，其余行直接复用缓存，大幅减少测量工作量
            var kept: [Int: CGFloat] = [:]
            kept.reserveCapacity(heights.count)
            for row in timeline.rows where row.translation.isEmpty && row.roman.isEmpty {
                if let h = heights[row.id] {
                    kept[row.id] = h
                }
            }
            heights = kept
            heightsByMode[newKey] = kept
        }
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
        heightsByMode[subtitleModeKey, default: [:]][row.id] = newHeight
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
                    translationLanguage: translationLanguage,
                    romanMode: romanMode,
                    lyricStyle: lyricStyle,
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
                    LyricRowMetrics(
                        row: row,
                        showTranslation: showTranslation,
                        showRoman: showRoman,
                        translationLanguage: translationLanguage,
                        romanMode: romanMode
                    )
                        .frame(width: width + LyricsLayout.padH * 2, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                            recordHeight(newHeight, for: row)
                        }
                }
            }
            .id(timeline.identity)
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
            heightsByMode = [:]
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
            try? await Task.sleep(for: .milliseconds(player.isPlaying ? 40 : 120))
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
        guard !target.isInterlude, !target.isCredit else { return [rowID] }
        var group: Set<Int> = [rowID]
        var back = rowID - 1
        while back >= 0, !rows[back].isInterlude, !rows[back].isCredit,
              abs(rows[back].start - target.start) <= LyricsTimeline.simultaneousThreshold {
            group.insert(back)
            back -= 1
        }
        var forward = rowID + 1
        while forward < rows.count, !rows[forward].isInterlude, !rows[forward].isCredit,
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

        // 开头简介 / 制作名单专属自适应速度曲线（快的快、慢的慢，不重叠不抽搐）：
        // - 极快连句（< 0.35s）：无回弹紧凑滑行，紧跟节奏绝不堆叠；
        // - 中速简介（0.35s ~ 0.80s）：柔顺阻尼推进，过渡连贯；
        // - 慢速简介（>= 0.80s）：回归完整 Apple Music 级联弹簧波浪，与正文自然衔接。
        let rows = timeline.rows
        let lastActive = active.max() ?? new
        let untilNextLine: TimeInterval = {
            guard rows.indices.contains(lastActive), lastActive + 1 < rows.count else { return .infinity }
            return rows[lastActive + 1].start - rows[new].start
        }()
        let isCreditLine = rows.indices.contains(new) && rows[new].isCredit
        let isUltraRapid = isCreditLine ? (untilNextLine < 0.35) : (untilNextLine < 0.45)
        let fastTempo = !isUltraRapid && untilNextLine < 0.85
        let stepped = !reduceMotion && !isUltraRapid && new != old && abs(new - old) <= 6
        staggered = stepped
        armStaggerReset()
        currentIndex = index
        activeIndices = active

        let targetPos = tops[new]
        let visible = visibleRowIDs(tops: tops, toPos: targetPos)
        let adaptiveDuration: Double
        if isCreditLine {
            if isUltraRapid {
                adaptiveDuration = min(max(untilNextLine * 0.85, 0.14), 0.26)
            } else if untilNextLine < 0.80 {
                adaptiveDuration = min(max(untilNextLine * 0.72, 0.26), 0.42)
            } else {
                adaptiveDuration = 0.46
            }
        } else {
            adaptiveDuration = isUltraRapid
                ? min(max(untilNextLine * 0.85, 0.16), 0.28)
                : LyricsMotionEngine.moveDuration
        }
        motion.transition(
            to: targetPos,
            oldIndex: old,
            newIndex: new,
            visibleRowIDs: visible,
            stepped: stepped,
            fast: fastTempo,
            reduceMotion: reduceMotion || isUltraRapid,
            duration: adaptiveDuration,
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
            let fromIndex = nearestRowIndex(to: motion.scrollPosition, tops: tops) ?? cur
            withAnimation(.easeOut(duration: 0.25)) {
                isBrowsing = false
            }
            // 远距离回位超过 20 行时先近移到目标附近再弹簧落位，避免视口切片跨空产生短暂空白帧
            if abs(cur - fromIndex) > 20 {
                let direction: CGFloat = target >= motion.scrollPosition ? -1 : 1
                let prePosition = max(0, target + direction * min(viewportHeight * 0.6, 360))
                motion.reset(to: prePosition)
            }
            let visible = visibleRowIDs(tops: tops, toPos: target)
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
