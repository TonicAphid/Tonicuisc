import SwiftUI
import TonicCore
#if os(macOS)
import AppKit
#endif

/// 动态歌词，照着 Apple Music 做。
///
/// **滚动：整块内容一起走，按行递进**
/// 不用 `ScrollView` + `scrollTo`——那是整块内容一起动，做不出 Apple Music 的效果。
/// 这里每一行按「自己的高度累加出来的位置」单独 `.offset`，但所有行的位移共用
/// **同一条**弹簧（都跟 `screenY` 走），所以换行时是一整片平滑地往上挪；
/// 缩放的级联波浪留在字级别（`LyricRowView` 里按 `relative` 加的延迟）。
/// 代价是原生滚动没了：iOS 用拖拽 + 惯性，macOS 接滚轮 / 触控板事件，手感自己补。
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
/// - 逐帧重算只发生在当前这一行，暂停时 `TimelineView` 不调度。
struct LyricsScroller: View {
    let timeline: LyricsTimeline
    let player: AudioPlayer

    @State private var currentIndex: Int?
    /// 每行实测高度（行 id → 高度）。没测过的先用估计值——只有「相邻行位置之差」才有用，
    /// 而相邻的行总是屏幕内被渲染、被测过的，所以远处估不准没关系。
    @State private var heights: [Int: CGFloat] = [:]
    /// 用户手动滑动造成的偏移；0 = 完全跟随播放。
    @State private var browseOffset: CGFloat = 0
    /// 开始翻看时钉住的那一行：浏览期间屏幕不跟播放走，松手后再统一回位。
    ///
    /// 不能靠「播放换行时把位移补进 browseOffset」来抵消——补的时候拖拽手势还在用
    /// 起始值 + 总位移重算 offset，两边各算各的，拖动时会突然回跳一截（就是「打架」）。
    /// 钉住锚点后，浏览期间只有手指能改变位置，播放只更新高亮，两股力不再同时写位置。
    @State private var anchorIndex: Int?
    @State private var dragBase: CGFloat?
    /// 上一次 onChanged 的总位移，用来取本次增量。
    @State private var lastTranslation: CGFloat = 0
    @State private var isBrowsing = false
    /// 手指按着（或刚松手在做惯性）时为 true：位置变化一律不加动画，1:1 跟手。
    @State private var isDragging = false
    @State private var resumeTask: Task<Void, Never>?
    /// 滚轮停下 150ms 后把「跟手模式」关掉（触控板一次滑动会连发很多个事件）。
    @State private var wheelIdle: Task<Void, Never>?
    /// 这次换行要不要做级联延迟（跳得太远时关掉，不然整屏慢慢「放波浪」）。
    @State private var staggered = true

    private static let anchorRatio: CGFloat = 0.22
    private static let sidePadding: CGFloat = 30
    private static let rowSpacing: CGFloat = 26
    private static let moveSpring = Animation.spring(response: 0.55, dampingFraction: 0.86)
    private static let resumeSpring = Animation.spring(response: 0.7, dampingFraction: 0.9)

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width - Self.sidePadding * 2, 1)
            let tops = rowTops()
            // 浏览时钉在 anchorIndex，平时跟着 currentIndex。
            // 换歌的瞬间旧索引可能比新歌词的行数还大，夹一下免得越界。
            let cur = min(anchorIndex ?? currentIndex ?? 0, max(tops.count - 1, 0))

            ZStack(alignment: .topLeading) {
                ForEach(timeline.rows) { row in
                    rowView(row, tops: tops, cur: cur, width: width, height: geo.size.height)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .mask(edgeFade)
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture)
            .background { scrollCatcher }
            .task(id: timeline.identity) { await follow() }
            .onChange(of: timeline.identity) {
                heights = [:]
                browseOffset = 0
                anchorIndex = nil
                isBrowsing = false
                dragBase = nil
                lastTranslation = 0
                isDragging = false
                currentIndex = nil
            }
            .onChange(of: geo.size.width) { heights = [:] }
            .onDisappear {
                resumeTask?.cancel()
                wheelIdle?.cancel()
            }
        }
    }

    // MARK: - 摆位置

    private func estimatedHeight(of row: LyricRow) -> CGFloat {
        heights[row.id] ?? (row.isInterlude ? 44 : 80)
    }

    /// 每一行顶部在「内容坐标」里的 y。
    private func rowTops() -> [CGFloat] {
        var result: [CGFloat] = []
        result.reserveCapacity(timeline.rows.count)
        var y: CGFloat = 0
        for row in timeline.rows {
            result.append(y)
            y += estimatedHeight(of: row) + Self.rowSpacing
        }
        return result
    }

    @ViewBuilder
    private func rowView(_ row: LyricRow, tops: [CGFloat], cur: Int, width: CGFloat, height: CGFloat) -> some View {
        let anchorY = height * Self.anchorRatio
        let screenY = anchorY + tops[row.id] - tops[cur] + browseOffset
        let rowHeight = estimatedHeight(of: row)
        let isVisible = screenY + rowHeight > -300 && screenY < height + 300
        let relative = row.id - (currentIndex ?? -1)

        Group {
            if isVisible {
                LyricRowView(
                    row: row,
                    relative: relative,
                    isBrowsing: isBrowsing,
                    staggered: staggered,
                    player: player,
                    offset: timeline.offset,
                    onTap: { select(row) }
                )
                .frame(width: width, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                    if abs((heights[row.id] ?? 0) - newHeight) > 0.5 {
                        heights[row.id] = newHeight
                    }
                }
            } else {
                Color.clear.frame(width: width, height: rowHeight)
            }
        }
        .offset(x: Self.sidePadding, y: screenY)
        // 动画跟着 `screenY` 本身走，而不是只跟 `currentIndex`：
        // 行高从估算值换成实测值时 `screenY` 也会变，只认 `currentIndex` 的话那几段位移
        // 是瞬移——长音里盯着看就是一卡一卡地往上跳。手指按着时关掉动画，1:1 跟手。
        .animation(isDragging ? nil : Self.moveSpring, value: screenY)
    }

    // MARK: - 跟随播放

    /// 逐帧问播放器要时间，算出当前行；变了才写 state，所以不会让整页每帧重绘。
    private func follow() async {
        var isFirst = true
        while !Task.isCancelled {
            let index = timeline.index(at: player.playbackTime())
            if isFirst || index != currentIndex {
                advance(to: index, animated: !isFirst)
                isFirst = false
            }
            try? await Task.sleep(for: .milliseconds(player.isPlaying ? 16 : 100))
        }
    }

    private func advance(to index: Int?, animated: Bool) {
        let tops = rowTops()
        guard !tops.isEmpty else {
            currentIndex = index
            return
        }
        let old = min(currentIndex ?? 0, tops.count - 1)
        let new = min(index ?? 0, tops.count - 1)

        // 用户正在翻看：位置由 anchorIndex + browseOffset 决定，播放换行只更新高亮，
        // **不写任何位置状态**。松手后 scheduleResume 会把锚点交还给 currentIndex。
        if isBrowsing {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { currentIndex = index }
            return
        }

        staggered = animated && abs(new - old) <= 3

        if animated {
            currentIndex = index
        } else {
            // 第一次（中途点进歌词页）直接停在当前行，不要动画
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { currentIndex = index }
        }
    }

    // MARK: - 手动翻看

    /// browseOffset 的合法范围：第一行最多拉到锚点，最后一行最多推到锚点。
    private func clampBrowse(_ value: CGFloat) -> CGFloat {
        let tops = rowTops()
        guard let last = tops.last else { return 0 }
        // 以钉住的锚点为准：浏览期间 currentIndex 会继续前进，用它夹会把边界算歪
        let cur = min(anchorIndex ?? currentIndex ?? 0, tops.count - 1)
        return min(max(value, tops[cur] - last), tops[cur])
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if dragBase == nil {
                    // 横向拖动是左右翻页（歌词页在分页 ScrollView 里），
                    // 不能顺手把歌词当成在滚动，否则翻页时整页歌词会先淡一下
                    guard abs(value.translation.height) >= abs(value.translation.width) else { return }
                    // 真的开始翻看歌词了，才取消之前的回位倒计时
                    resumeTask?.cancel()
                    dragBase = browseOffset
                    lastTranslation = 0
                    isDragging = true
                    withAnimation(.easeOut(duration: 0.25)) {
                        isBrowsing = true
                        // 钉住当前行：从这里开始，播放换行不再移动画面
                        anchorIndex = currentIndex ?? 0
                    }
                }
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    browseOffset = clampBrowse((dragBase ?? 0) + value.translation.height)
                }
                lastTranslation = value.translation.height
            }
            .onEnded { value in
                // 横向翻页没有开始过歌词浏览，别做惯性 / 回位
                guard dragBase != nil else { return }
                dragBase = nil
                isDragging = false
                // 惯性只看「松手之后还会多滑多少」，不能拿总位移重算——
                // 否则会把按下以来已经跟手走过的距离再算一遍，松手瞬间跳一下。
                let extra = (value.predictedEndTranslation.height - lastTranslation) * 0.8
                lastTranslation = 0
                let target = clampBrowse(browseOffset + extra)
                withAnimation(.easeOut(duration: 0.7)) { browseOffset = target }
                scheduleResume()
            }
    }

    /// macOS 滚轮 / 触控板。滚的时候也要 1:1，滚完一小会儿再交还给弹簧。
    private func browse(by delta: CGFloat) {
        resumeTask?.cancel()
        isDragging = true
        if !isBrowsing {
            withAnimation(.easeOut(duration: 0.25)) {
                isBrowsing = true
                anchorIndex = currentIndex ?? 0
            }
        }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { browseOffset = clampBrowse(browseOffset + delta) }
        wheelIdle?.cancel()
        wheelIdle = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            isDragging = false
        }
        scheduleResume()
    }

    private func scheduleResume() {
        resumeTask?.cancel()
        resumeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(Self.resumeSpring) {
                isBrowsing = false
                anchorIndex = nil
                browseOffset = 0
            }
        }
    }

    private func select(_ row: LyricRow) {
        guard !row.isInterlude else { return }
        resumeTask?.cancel()
        withAnimation(Self.resumeSpring) {
            isBrowsing = false
            anchorIndex = nil
            browseOffset = 0
        }
        player.seek(to: max(timeline.playbackTime(forLyricTime: row.start), 0))
    }

    @ViewBuilder
    private var scrollCatcher: some View {
        #if os(macOS)
        ScrollWheelCatcher { browse(by: $0) }
        #else
        Color.clear
        #endif
    }

    /// 上下边缘淡出，和 Apple Music 一样——省得歌词硬生生被裁掉一截。
    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.08),
                .init(color: .black, location: 0.88),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - 一行

private struct LyricRowView: View {
    let row: LyricRow
    /// 相对当前行的位置：负数唱过了，0 正在唱，正数还没唱。
    let relative: Int
    let isBrowsing: Bool
    let staggered: Bool
    /// 传引用而不是传时间：这样只有「当前行」会订阅 `elapsed`，别的行不会被 0.25s 的进度叫醒。
    let player: AudioPlayer
    let offset: TimeInterval
    let onTap: () -> Void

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
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .scaleEffect(scale, anchor: .leading)
            .opacity(rowOpacity)
            .blur(radius: blurRadius)
            // 一条弹簧管住缩放 / 透明度 / 模糊；下面的行延迟一点点，和位置的级联一致
            .animation(.spring(response: 0.5, dampingFraction: 0.82).delay(cascadeDelay), value: relative)
            .animation(.easeOut(duration: 0.25), value: isBrowsing)
            .onTapGesture(perform: onTap)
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
                                active: isCurrent,
                                withFill: withFill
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
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: 随距离变化的外观

    private var scale: CGFloat {
        if row.isInterlude { return isCurrent ? 1 : 0.5 }
        return (isCurrent || isBrowsing) ? 1 : 0.92
    }

    private var rowOpacity: Double {
        if row.isInterlude { return isCurrent ? 1 : 0 }
        if isCurrent || isBrowsing { return 1 }
        return max(0.4, 1 - 0.14 * Double(abs(relative)))
    }

    private var blurRadius: CGFloat {
        if row.isInterlude || isCurrent || isBrowsing { return 0 }
        return min(0.8 + 0.7 * CGFloat(abs(relative) - 1), 4)
    }

    private var cascadeDelay: Double {
        (staggered && relative > 0) ? min(Double(relative), 8) * 0.04 : 0
    }
}

// MARK: - 一个字

private struct LyricWordView: View {
    let text: String
    let progress: Double
    let active: Bool
    /// false：纯文字，不带扫光那一层。
    let withFill: Bool

    var body: some View {
        // smoothstep：起步和收尾都柔和一点，字抬起来不会显得生硬
        let eased = progress * progress * (3 - 2 * progress)

        Text(text)
            .foregroundStyle(Color.primary.opacity(0.36))
            .overlay(alignment: .leading) {
                if withFill {
                    Text(text)
                        .foregroundStyle(Color.primary)
                        .mask { SoftEdgeMask(progress: progress) }
                        // 离开当前行时亮色整体淡出（而不是遮罩瞬间收回去）
                        .opacity(active ? 1 : 0)
                        .animation(.easeOut(duration: 0.4), value: active)
                }
            }
            // 唱到的字轻轻上浮；换行后回落
            .offset(y: active ? -2.5 * eased : 0)
            .animation(.easeOut(duration: 0.4), value: active)
    }
}

/// 带羽化边缘的从左到右揭开。
///
/// 边缘位置 = progress * (1 + feather)：progress = 0 时羽化带还在字的左边外面，
/// progress = 1 时已经整个移出右边，所以两端都不会残留半透明。
private struct SoftEdgeMask: View {
    let progress: Double
    var feather: Double = 0.35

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
            let exit = remaining < 0.6 ? max(remaining / 0.6, 0) : 1
            let breathe = 1 + 0.09 * sin(time * 2 * .pi / 2.4)

            HStack(spacing: 9) {
                ForEach(0..<3, id: \.self) { index in
                    let lit = min(max(fraction * 3 - Double(index), 0), 1)
                    Circle()
                        .fill(Color.primary)
                        .opacity(0.3 + 0.7 * lit)
                        .frame(width: 11, height: 11)
                }
            }
            .scaleEffect(breathe * (0.4 + 0.6 * exit), anchor: .leading)
            .opacity(exit)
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
