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
    /// 手指落下时的 `browseOffset`；之后内容位置 = 它 + 手指位移，1:1 跟手。
    @State private var dragBase: CGFloat?
    /// 手指这一次按下之后，是否已经确定在「竖着滑歌词」（而不是点按 / 横向翻页）。
    @State private var didEngage = false
    /// 松手后的惯性。自己逐帧写 `browseOffset`，而不是交给 `withAnimation`：
    /// 这样任何时候 `browseOffset` 都等于画面上看到的位置，手指再按下去能精确接住。
    @State private var momentumTask: Task<Void, Never>?
    @State private var isBrowsing = false
    /// 手指按着（或刚松手在做惯性）时为 true：位置变化一律不加动画，1:1 跟手。
    @State private var isDragging = false
    @State private var resumeTask: Task<Void, Never>?
    /// 滚轮停下 150ms 后把「跟手模式」关掉（触控板一次滑动会连发很多个事件）。
    @State private var wheelIdle: Task<Void, Never>?
    /// 这次换行要不要做级联延迟（跳得太远时关掉，不然整屏慢慢「放波浪」）。
    @State private var staggered = true
    @State private var staggerReset: Task<Void, Never>?
    /// 已经为哪一份歌词重置过状态。重置放在 `follow()` 开头而不是 `onChange(of: identity)`：
    /// 后者和 `.task(id:)` 谁先谁后没有保证，晚了会把 `follow` 刚设好的 `currentIndex` 又清成 nil。
    @State private var preparedIdentity: UUID?
    /// 手指是否按在歌词上。`DragGesture` 被打断（横向翻页抢走、系统手势、来电）时不会调 `onEnded`，
    /// 靠它的 `@GestureState` 归零来发现「手指没了但没收到松手」。
    @GestureState private var touching = false
    /// 这次按下是不是为了「按停惯性」。是的话抬手时不能当成点击——否则用户只是想让歌词停下来，
    /// 却被当成点了某一句，整首歌跳过去。每次按下都会重新算，不会残留到下一次。
    @State private var touchStoppedMomentum = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let anchorRatio: CGFloat = 0.22
    private static let sidePadding: CGFloat = 30
    private static let rowSpacing: CGFloat = 26
    /// 换行时下面的行是否一行一行跟上来。关掉就是整块一起平移。
    private static let cascadePositions = true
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
            .background(alignment: .topLeading) { measurementLayer(width: width) }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .mask(edgeFade)
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture)
            .background { scrollCatcher }
            .task(id: timeline.identity) { await follow() }
            .onChange(of: geo.size.width) { heights = [:] }
            .onChange(of: touching) {
                if !touching { recoverIfGestureCancelled() }
            }
            .onDisappear {
                resumeTask?.cancel()
                wheelIdle?.cancel()
                momentumTask?.cancel()
                // 翻页走开（或被系统打断）时，如果正停在「翻看」状态：取消的任务不会再替我们收尾，
                // 回来就会卡在翻看位置、而且没有回位倒计时。这里直接复位，不做动画。
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    momentumTask = nil
                    isDragging = false
                    isBrowsing = false
                    anchorIndex = nil
                    browseOffset = 0
                    dragBase = nil
                    didEngage = false
                }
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
        // 换行时「一行接着一行」往上跟（Apple Music 的波浪）：
        // 上一行（cur - 1）先挪走，当前行晚一拍顶上来，下面的行依次跟上。
        // 只对「当前行变了」这一种位移生效，行高校正、回位都不带延迟。
        let stepOrigin = max(cur - 1, 0)
        let delay = (Self.cascadePositions && staggered && !isBrowsing && !reduceMotion && row.id > stepOrigin)
            ? min(Double(row.id - stepOrigin), 8) * 0.055
            : 0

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
                .equatable()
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
        // 行高从估算值换成实测值时 `screenY` 也会变，只认 `currentIndex` 的话那几段位移是瞬移。
        //
        // 用 `.transaction` 而不是 `.animation(_, value:)`：后者会盖掉外面 `withAnimation` 给的曲线，
        // 惯性的 easeOut、回位的 resumeSpring 就成了死代码，全被统一成 moveSpring。
        // 这里只在「事务里还没有动画」时才补默认弹簧，显式动画原样保留。
        .transaction(value: screenY) { transaction in
            if isDragging {
                transaction.animation = nil  // 手指按着：1:1 跟手
                return
            }
            if transaction.disablesAnimations { return }
            if transaction.animation == nil {
                transaction.animation = reduceMotion
                    ? .easeInOut(duration: 0.2)
                    : Self.moveSpring.delay(delay)
            }
        }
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
                        .frame(width: width, alignment: .topLeading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                            if abs((heights[row.id] ?? 0) - newHeight) > 0.5 {
                                heights[row.id] = newHeight
                            }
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
            browseOffset = 0
            anchorIndex = nil
            isBrowsing = false
            dragBase = nil
            didEngage = false
            momentumTask?.cancel()
            momentumTask = nil
            isDragging = false
            currentIndex = nil
        }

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
        staggerReset?.cancel()
        if staggered {
            // 波浪只属于「换行」这一下，过一会儿关掉，免得之后的行高校正也带上延迟
            staggerReset = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                staggered = false
            }
        }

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
        // minimumDistance 设成 0：手指一落下就要知道，而不是等滑出 8pt 才知道。
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                if dragBase == nil {
                    // 手指落下：立刻接管。取消回位倒计时（不然手指按着不动的几秒里倒计时到了，
                    // 歌词会在手指下面自己弹回去），也停掉惯性——惯性是逐帧写 browseOffset 的，
                    // 所以这里读到的就是此刻画面上的位置，不会跳。
                    touchStoppedMomentum = momentumTask != nil
                    resumeTask?.cancel()
                    stopMomentum()
                    dragBase = browseOffset
                }

                if !didEngage {
                    // 还没滑起来：可能只是点一下。横向拖动是左右翻页（歌词页在分页 ScrollView 里），
                    // 不能顺手把歌词当成在滚动。
                    guard abs(value.translation.height) >= 8,
                          abs(value.translation.height) >= abs(value.translation.width) else { return }
                    didEngage = true
                    isDragging = true
                    withAnimation(.easeOut(duration: 0.25)) {
                        isBrowsing = true
                        // 只在还没钉住的时候钉。已经在翻看（上一次松手后 3 秒内再次拖动）时必须沿用旧的：
                        // 重新钉到「现在的当前行」会让参照行变了而 browseOffset 没变，整页跳一截。
                        if anchorIndex == nil {
                            anchorIndex = currentIndex ?? 0
                        }
                    }
                }

                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    browseOffset = clampBrowse((dragBase ?? 0) + value.translation.height)
                }
            }
            .onEnded { value in
                let engaged = didEngage
                dragBase = nil
                didEngage = false

                guard engaged else {
                    // 只是点了一下 / 横向翻页。如果之前正处在翻看状态，倒计时在手指落下时被取消了，补回来。
                    if isBrowsing { scheduleResume() }
                    return
                }
                startMomentum(velocity: value.velocity.height)
            }
    }

    /// 手势被打断（没有 `onEnded`）时的收尾：和「没滑起来就松手」一样，补上回位倒计时。
    /// 等一小会儿再判断：正常松手时 `onEnded` 和 `touching` 归零谁先谁后没有保证，
    /// 先让 `onEnded` 把惯性启动起来（它会把 `dragBase` 清掉），还没清的才是真被打断。
    private func recoverIfGestureCancelled() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard dragBase != nil, !touching else { return }
            dragBase = nil
            didEngage = false
            isDragging = false
            if isBrowsing { scheduleResume() }
        }
    }

    /// 松手后顺着手指的速度滑一段，指数衰减。
    private func startMomentum(velocity: CGFloat) {
        momentumTask?.cancel()
        // 惯性期间不能让回位倒计时跑出来，否则会在滑动中途突然弹回去
        resumeTask?.cancel()
        guard abs(velocity) > 60 else {
            isDragging = false
            scheduleResume()
            return
        }

        momentumTask = Task { @MainActor in
            var v = velocity  // pt/s，正数 = 内容往下
            var last = Date.timeIntervalSinceReferenceDate
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }

                let now = Date.timeIntervalSinceReferenceDate
                let dt = min(now - last, 0.05)
                last = now

                v *= CGFloat(exp(-dt * 3.2))
                let target = browseOffset + v * CGFloat(dt)
                let next = clampBrowse(target)

                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { browseOffset = next }

                // 滑到头 / 速度衰减到几乎停下
                if next != target || abs(v) < 20 { break }
            }
            guard !Task.isCancelled else { return }
            momentumTask = nil
            isDragging = false
            scheduleResume()
        }
    }

    private func stopMomentum() {
        momentumTask?.cancel()
        momentumTask = nil
        isDragging = false
    }

    /// macOS 滚轮 / 触控板。滚的时候也要 1:1，滚完一小会儿再交还给弹簧。
    private func browse(by delta: CGFloat) {
        resumeTask?.cancel()
        momentumTask?.cancel()
        momentumTask = nil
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
        // 这次按下只是为了按停惯性：不算点歌词
        if touchStoppedMomentum {
            touchStoppedMomentum = false
            return
        }
        resumeTask?.cancel()
        stopMomentum()
        staggered = false
        // 直接把当前行设成点的这一行，位移立刻朝它走；不等 follow 循环下一轮才发现
        // （那样会先朝旧的当前行动一下，再被拽过去）。
        withAnimation(Self.resumeSpring) {
            isBrowsing = false
            anchorIndex = nil
            browseOffset = 0
            currentIndex = row.id
        }
        // 多送 50ms：seek 的时间精度是 1/600 秒，落点可能比这一行的开始早一点点，
        // 那样高亮会先落回上一行、过一会儿再跳回来。
        player.seek(to: max(timeline.playbackTime(forLyricTime: row.start) + 0.05, 0))
    }

    @ViewBuilder
    private var scrollCatcher: some View {
        #if os(macOS)
        ScrollWheelCatcher { browse(by: $0) }
        #else
        Color.clear
        #endif
    }

    /// 上下边缘渐隐蒙版，和 Apple Music 一样：顶部留出呼吸感，底部从约 2/3 处开始柔和淡出，
    /// 不会在屏幕底边 / 悬浮按钮处硬生生切掉一截。
    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.10),
                .init(color: .black, location: 0.68),
                .init(color: .black.opacity(0.45), location: 0.85),
                .init(color: .clear, location: 0.97)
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        return max(0.22, 1 - 0.18 * Double(abs(relative)))
    }

    private var blurRadius: CGFloat {
        if row.isInterlude || isCurrent || isBrowsing || reduceMotion { return 0 }
        return min(1.2 + 0.9 * CGFloat(abs(relative) - 1), 5.5)
    }

    private var cascadeDelay: Double {
        (staggered && !reduceMotion && relative >= 0) ? min(Double(relative + 1), 8) * 0.055 : 0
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
            Color.clear.frame(maxWidth: .infinity, minHeight: 44)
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
                        .fill(Color.primary)
                        .opacity(0.3 + 0.7 * lit)
                        .frame(width: 11, height: 11)
                        // 亮起时略微变大，和呼吸叠加
                        .scaleEffect((0.9 + 0.1 * lit) * breathe)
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
