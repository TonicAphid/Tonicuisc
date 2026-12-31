import SwiftUI
import Observation
#if os(iOS)
import QuartzCore
#endif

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
final class LyricsMotionEngine {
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
#endif
