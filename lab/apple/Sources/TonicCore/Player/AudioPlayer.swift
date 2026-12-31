import AVFoundation
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// 播放器。
///
/// 职责边界：
/// - 只负责「拿到地址 → 出声 → 把进度播报出去」；
/// - 队列顺序 / 模式全部交给 `PlaybackQueue`（纯逻辑，有单测）；
/// - 播放地址先问 `/api/url`（直连 CDN，最快出声），失败才退回 `/api/stream`
///   ——和 Flutter 端、网页播放器的兜底顺序一致。
@MainActor
@Observable
public final class AudioPlayer {
    public enum State: Equatable, Sendable {
        case idle
        case preparing
        case playing
        case paused
        case failed(String)
    }

    public enum SleepTimerMode: Equatable, Sendable {
        case off
        case endOfTrack
        case until(Date)
    }

    public private(set) var queue: PlaybackQueue
    public private(set) var sleepTimer: SleepTimerMode = .off
    public private(set) var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            syncScreenAwake()
        }
    }
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0

    /// 服务器地址 / API Key 变了以后由 `AppSession` 更新。
    public var api: TonicAPI

    /// 磁盘缓存。由 `AppSession` 注入，关掉开关只是不再往下存，已存好的照样放本地。
    public var cache: AudioCache?
    public var cacheWritesEnabled = true

    /// 已经缓冲到第几秒，进度条上的灰条用它。
    public private(set) var buffered: TimeInterval = 0

    /// 由 AppSession 注入：当前这一句歌词。控制中心 / CarPlay 的第二行显示它。
    public var lyricProvider: (@MainActor () -> String?)?
    /// 当前歌曲切换时回调：AppSession 用来持久化「关闭前最后播放的歌」。
    public var onCurrentSongChanged: (@MainActor (Song?) -> Void)?

    private let player: AVPlayer = {
        let player = AVPlayer()
        // 产品固定的输出音量上限：最高 85%，不作为用户可调项。
        player.volume = 0.85
        return player
    }()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var stallObserver: NSObjectProtocol?
    @ObservationIgnored private var stallRecoveryTask: Task<Void, Never>?
    #if os(iOS)
    /// 后台切歌/取直链时申请短暂后台任务，防止系统在网络请求半路把进程挂起导致卡死。
    @ObservationIgnored private var backgroundTransitionTask: UIBackgroundTaskIdentifier = .invalid
    #endif
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    /// 被打断前是不是在播：系统允许恢复时才自动接着放。
    @ObservationIgnored private var wasPlayingBeforeInterruption = false
    /// 上次回写控制中心的位置，用来做 3 秒一次的校正。
    @ObservationIgnored private var lastNowPlayingSync: TimeInterval = 0
    /// 上次写进控制中心的歌词，变了才重写——不然每 0.25 秒刷一次太费。
    @ObservationIgnored private var lastPushedLyric: String?
    /// 当前放的是本机文件：整首已在盘上，缓冲条直接给满。
    @ObservationIgnored private var isLocalFile = false
    /// 播放来源，从上到下依次回退：本机缓存 → 直链 → 服务端缓存 → 中转。
    ///
    /// 服务端缓存（`/api/cache`）排在直链（CDN）后面：家用 / 小带宽服务器的出口远慢于
    /// 音源 CDN，优先拉 `/api/cache` 会让每首已缓存的歌都卡好几秒才出声。直链失败时
    /// 再用服务端缓存兜底，既不浪费服务器带宽，也能在 CDN 抽风/过期时保底播放。
    private enum SourceKind: Int {
        case local, direct, serverCache, relay
    }
    /// 当前这个 item 用的是哪一种来源，失败时据此决定退到哪一级。
    @ObservationIgnored private var sourceKind: SourceKind = .local
    /// 监听当前 item 的 `status`：`AVPlayer` 对 403 / 401 / 文件损坏的表现是「静默不出声」，
    /// 不主动看的话界面会一直停在「准备中」。
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    /// 实时监听 AVPlayer.timeControlStatus：出声或缓冲恢复的瞬间立刻同步状态，
    /// 不必等 0.25 秒一次的 periodicTimeObserver 轮询（消除开头 250ms 歌词滞后）。
    @ObservationIgnored private var timeControlObservation: NSKeyValueObservation?
    /// 当前这首歌的「边播边存」加载器：播放器和缓存共用一条下载。
    /// `AVAssetResourceLoader` 对代理只是弱引用，所以得自己强持有；换歌 / 停止时必须 `invalidate`。
    @ObservationIgnored private var streamLoader: StreamingCacheLoader?
    /// 当前 item 是不是走的 `streamLoader`——失败时要先退回普通播放，再按来源逐级回退。
    @ObservationIgnored private var usedStreamLoader = false
    /// 下一首预取的直链缓存（5 分钟有效）：切歌时省掉一次 /api/url 往返，弱网切歌快很多。
    @ObservationIgnored private var prefetchedSource: (songID: String, source: PlaybackSource, at: Date)?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private let networkCondition = NetworkCondition()
    /// 蜂窝 / 个人热点 / 低数据模式下要不要也缓存。默认不缓存：
    /// 缓存要把整首拉下来，而用户在流量网络下可能只听十几秒就切走。
    public var cacheOnMeteredNetwork = false
    private var loadTask: Task<Void, Never>?
    /// 本轮已经听了多少秒，切歌 / 暂停时上报给 `/api/listen`。
    private var listenedSeconds: TimeInterval = 0
    /// 距离上次主动上报累计了多少秒：播放中每 20 秒补报一次，
    /// 这样听歌热力图不用等切歌/暂停也能看到进度（服务端限速是 60 次/分钟，够用）。
    private var unreportedSeconds: TimeInterval = 0
    /// 还在路上的 seek 的目标位置（秒）；nil 表示没有 seek 在飞。
    ///
    /// 为什么不靠 `player.seek` 的完成回调来清这个状态：那个回调要等解码器在新位置上
    /// 重新就绪，网络音源上经常比声音真正跳过去晚几百毫秒。这段窗口里如果让读数一直
    /// 冻在目标上，听感就是「点歌词跳过去之后，歌词慢半拍」。
    /// 所以改成读数自己判断落点：`currentTime()` 一旦接近目标就立刻改用真实时间。
    @ObservationIgnored private var seekTarget: TimeInterval?
    /// 兜底期限：seek 迟迟没有回音时，过了这个时间就不再压着读数。
    @ObservationIgnored private var seekDeadline: TimeInterval = 0
    /// 音频会话是否已激活：避免每次暂停/恢复都同步调用 AVAudioSession IPC 卡住主线程。
    @ObservationIgnored private var audioSessionActive = false
    /// 柔音淡入淡出任务（暂停/恢复 150ms 音量过渡，避免数字咔哒声）。
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
    /// 正在执行暂停淡出期间忽略 AVPlayer 的 `.playing` 状态回写，防止暂停键闪一下。
    @ObservationIgnored private var isFadingOut = false
    /// 每次切歌（含重播同 ID）递增的播放代际号：
    /// 隔离弱网加载中上一首晚到的结束 / 失败 / 进度回调，确保绝不会错跳新歌。
    @ObservationIgnored private var playbackGeneration: UInt64 = 0
    /// 当前累计听歌时长实际归属的歌曲 ID（切歌前先结算，避免记错到新歌上）。
    @ObservationIgnored private var activeSongID: String?
    /// 当前播放代际是否已写入过 `/api/library/history`（音源回退复用同一代际，不重复计数）。
    @ObservationIgnored private var historyReportedGeneration: UInt64?
    /// 实时六频段音频能量表（驱动列表当前播放曲目的六根真实动态音柱，不触发 @Observable 重绘）。
    @ObservationIgnored private let spectrumMeter = AudioSpectrumMeter()

    /// 判定「seek 已经落地」的容差（秒）。比一帧长、比一拍的时值短。
    private static let seekSettleTolerance: TimeInterval = 0.35

    /// 注意：**不要**给这个 init 加 `nonisolated`。
    ///
    /// `@Observable` 会把存储属性改写成带 `withMutation` 的计算属性，非隔离的 init 里
    /// `self.api = api` 会被判成「跨 actor 修改存储属性」直接编译失败（CI 第一次构建
    /// 就栽在这）。同理，`deinit` 里也碰不得这些属性——清理统一走 `teardown()`。
    public init(api: TonicAPI, mode: PlaybackMode = .sequential) {
        self.api = api
        self.queue = PlaybackQueue(mode: mode)
    }

    // 没有 deinit：它碰不到任何 @MainActor 属性。
    // 播放器的生命周期跟着 AppSession 走，换服务器时会显式调 `teardown()`；
    // 真要随实例销毁，AVPlayer 在 dealloc 时也会自己摘掉时间观察者。

    // MARK: - 派生状态

    public var current: Song? { queue.current }
    public var mode: PlaybackMode { queue.mode }
    public var isPlaying: Bool { state == .playing }
    public var isPreparing: Bool { state == .preparing }

    /// 睡眠定时剩余秒数（仅倒计时模式有效）。
    public var sleepTimerRemainingSeconds: Int? {
        guard case .until(let deadline) = sleepTimer else { return nil }
        return max(Int(ceil(deadline.timeIntervalSinceNow)), 0)
    }

    public var isSleepTimerActive: Bool {
        sleepTimer != .off
    }

    /// 播放中不要自动锁屏：不然盯着歌词看，看着看着就黑屏了。
    ///
    /// 只跟「在不在播」走：暂停 / 停止立刻交还给系统，该锁就锁；
    /// 进后台时这个开关本来就不生效，系统照常锁屏，不会平白耗电。
    private func syncScreenAwake() {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = isPlaying
        #endif
    }

    /// 此刻的精确播放时间。
    ///
    /// `elapsed` 只每 0.25 秒更新一次——拿它驱动歌词，行会晚到最多 250ms，逐字高亮也会一格一格跳。
    /// 需要逐帧读数的地方（歌词）直接问 `AVPlayer`，它是连续的。
    ///
    /// seek 在飞的时候：读数先报目标位置（否则进度 / 歌词会往回弹一下），
    /// 一旦真实位置追上目标就立刻交还给 `AVPlayer`——不再等 seek 回调。
    public func playbackTime() -> TimeInterval {
        guard player.currentItem != nil else { return elapsed }
        let seconds = player.currentTime().seconds
        let live = seconds.isFinite && seconds >= 0 ? seconds : elapsed
        guard let target = seekTarget else { return live }

        if abs(live - target) <= Self.seekSettleTolerance
            || Date().timeIntervalSinceReferenceDate >= seekDeadline {
            seekTarget = nil
            return live
        }
        return target
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(elapsed / duration, 0), 1)
    }

    /// 缓冲进度（灰条）。播本地文件时就是 100%。
    public var bufferedProgress: Double {
        guard duration > 0 else { return 0 }
        return min(max(buffered / duration, 0), 1)
    }

    public var modeSymbol: String {
        switch mode {
        case .sequential: return "arrow.right"
        case .repeatAll: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    // MARK: - 生命周期

    /// 装上时间观察者和锁屏控制。App 启动时调一次。
    public func activate() {
        guard timeObserver == nil else { return }

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            // 观察者被派发到主队列，这里断言一下让并发检查放过：UI 状态只能在主线程改。
            MainActor.assumeIsolated {
                self?.handleTick(time)
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncTransportState()
            }
        }

        NowPlayingCenter.configure(
            play: { [weak self] in self?.resume() },
            pause: { [weak self] in self?.pause() },
            next: { [weak self] in self?.next() },
            previous: { [weak self] in self?.previous() },
            seek: { [weak self] position in self?.seek(to: position) }
        )

        #if os(iOS)
        // 来电 / 别的 App 抢走音频：系统会自己停掉播放，但我们的 state 不会跟着变，
        // 界面就一直显示「正在播放」。这里把两边对上，并在系统允许时恢复。
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                self?.handleInterruption(note)
            }
        }
        #endif
    }

    // MARK: - 播放入口

    /// App 启动时恢复上次关闭前正在听的歌：放进底部播放栏待命，进度归零、不自动出声。
    public func restoreLastSong(_ song: Song) {
        guard queue.current == nil else { return }
        queue.replace(with: [song], startingAt: 0)
        elapsed = 0
        duration = TimeInterval(max(song.durationSeconds, 0))
        buffered = 0
        state = .paused
    }

    /// 播一首歌。`songs` 传了就整批换进队列（搜索结果 / 列表整页），否则只插这一首。
    public func play(_ song: Song, in songs: [Song]? = nil) {
        flushListen()
        if let songs, !songs.isEmpty {
            let index = songs.firstIndex { $0.id == song.id } ?? 0
            queue.replace(with: songs, startingAt: index)
        } else if queue.current?.id == song.id {
            togglePlayPause()
            return
        } else if queue.contains(songID: song.id) {
            queue.jump(to: song.id)
        } else {
            queue.append(song)
            queue.jump(to: song.id)
        }
        startCurrent()
    }

    public func togglePlayPause() {
        switch state {
        case .playing:
            pause()
        case .paused where player.currentItem != nil:
            resume()
        default:
            if queue.current != nil { startCurrent() }
        }
    }

    public func next() {
        flushListen()
        guard queue.advance(force: true) != nil else { return }
        startCurrent()
    }

    public func previous() {
        // 以前这里有个「播过 3 秒就先跳回开头」的常规做法，实际用起来很气人：
        // 想切上一首，结果这首歌从头又来一遍。改成永远走上一首。
        flushListen()
        guard queue.retreat(force: true) != nil else { return }
        startCurrent()
    }

    /// 将歌曲插队到「下一首播放」；若当前未在播放则直接开始播放。
    public func playNext(_ song: Song) {
        if queue.current == nil {
            play(song, in: [song])
            return
        }
        queue.insertNext(song)
        prefetchNextDirectSource()
    }

    /// 追加歌曲到当前播放列表末尾；若当前未在播放则直接开始播放。
    public func appendToQueue(_ song: Song) {
        if queue.current == nil {
            play(song, in: [song])
            return
        }
        queue.append(song)
    }

    /// 开启睡眠定时（N 分钟后柔音淡出暂停）。
    public func setSleepTimer(minutes: Int) {
        guard minutes > 0 else {
            sleepTimer = .off
            return
        }
        sleepTimer = .until(Date().addingTimeInterval(TimeInterval(minutes * 60)))
    }

    /// 播完当前这一首后自动暂停。
    public func setSleepTimerEndOfTrack() {
        sleepTimer = .endOfTrack
    }

    /// 取消睡眠定时。
    public func cancelSleepTimer() {
        sleepTimer = .off
    }

    public func setMode(_ mode: PlaybackMode) {
        queue.setMode(mode)
    }

    public func cycleMode() {
        let all = PlaybackMode.allCases
        guard let index = all.firstIndex(of: queue.mode) else { return }
        setMode(all[(index + 1) % all.count])
    }

    public func seek(to time: TimeInterval) {
        guard player.currentItem != nil else { return }
        let seconds = max(time, 0)
        seekTarget = seconds
        seekDeadline = Date().timeIntervalSinceReferenceDate + 1.2
        elapsed = seconds
        // 精确 seek：音源多是 VBR，带容差会落到附近的包边界上，声音和报出来的时间对不上。
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    /// 读取当前音频的实时六频段能量（范围 `0...1`），仅在播放中由音柱视图轮询。
    public func currentAudioLevels() -> (Float, Float, Float, Float, Float, Float)? {
        guard isPlaying else { return nil }
        return spectrumMeter.currentLevels()
    }

    public func stop() {
        spectrumMeter.reset()
        fadeTask?.cancel()
        fadeTask = nil
        isFadingOut = false
        player.volume = 1.0
        loadTask?.cancel()
        loadTask = nil
        streamLoader?.invalidate()
        streamLoader = nil
        statusObservation = nil
        clearStallObserver()
        endBackgroundTransition()
        flushListen()
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue.removeAll()
        state = .idle
        elapsed = 0
        duration = 0
        buffered = 0
        NowPlayingCenter.clear()
    }

    /// 换服务器时调用：把观察者一起拆掉，避免旧 player 还挂在 RunLoop 上。
    public func teardown() {
        flushListen()
        playbackGeneration &+= 1
        activeSongID = nil
        historyReportedGeneration = nil
        loadTask?.cancel()
        loadTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetchedSource = nil
        fadeTask?.cancel()
        fadeTask = nil
        isFadingOut = false
        streamLoader?.invalidate()
        streamLoader = nil
        statusObservation = nil
        timeControlObservation = nil
        clearStallObserver()
        endBackgroundTransition()
        spectrumMeter.reset()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        state = .idle
        elapsed = 0
        duration = 0
        buffered = 0
        NowPlayingCenter.clear()
        buffered = 0
        NowPlayingCenter.clear()
    }

    // MARK: - 内部

    private func resume() {
        guard player.currentItem != nil else { return }
        fadeTask?.cancel()
        fadeTask = nil
        isFadingOut = false
        activateAudioSession()
        player.volume = 0
        player.play()
        state = .playing
        updateNowPlaying()
        // 150ms 柔音淡入，消除数字音频突兀起音
        fadeTask = Task { @MainActor [weak self] in
            let steps = 6
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(25))
                guard !Task.isCancelled, let self else { return }
                self.player.volume = Float(step) / Float(steps)
            }
            self?.player.volume = 1.0
        }
    }

    private func pause(fade: Bool = true) {
        fadeTask?.cancel()
        fadeTask = nil
        state = .paused
        flushListen()
        updateNowPlaying()
        guard fade, player.volume > 0.05 else {
            isFadingOut = false
            player.pause()
            player.volume = 1.0
            return
        }
        isFadingOut = true
        let startVolume = player.volume
        fadeTask = Task { @MainActor [weak self] in
            let steps = 6
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(25))
                guard !Task.isCancelled, let self else { return }
                self.player.volume = startVolume * Float(steps - step) / Float(steps)
            }
            guard !Task.isCancelled, let self else { return }
            self.isFadingOut = false
            self.player.pause()
            self.player.volume = 1.0
        }
    }

    /// - Parameter minimum: 从哪一级来源开始试。第一次是 `.local`；
    ///   某一级放不出来时，`handleItemFailure` 会用 `isFallback: true` 重新进来并复用同一播放代际。
    private func startCurrent(
        from minimum: SourceKind = .local,
        allowStreamLoader: Bool = true,
        isFallback: Bool = false
    ) {
        guard let song = queue.current else {
            stop()
            return
        }

        loadTask?.cancel()
        loadTask = nil
        if !isFallback {
            flushListen()
            playbackGeneration &+= 1
            activeSongID = song.id
            historyReportedGeneration = nil
            // 立即让上一首的观察者与媒体项失效，杜绝弱网取址期间旧歌播完把新歌跳过
            invalidateCurrentMediaItem()
            onCurrentSongChanged?(song)
            elapsed = 0
            duration = TimeInterval(max(song.durationSeconds, 0))
            buffered = 0
        }
        let generation = playbackGeneration
        fadeTask?.cancel()
        fadeTask = nil
        isFadingOut = false
        player.volume = 1.0
        beginBackgroundTransition()
        seekTarget = nil
        state = .preparing

        loadTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.playbackGeneration == generation else { return }

            // ① 本机：存过就直接放文件，弱网 / 断网都不怕（顺带剔除 6 秒短提示音坏缓存）
            if minimum.rawValue <= SourceKind.local.rawValue,
               let cache = self.cache,
               let local = await cache.file(for: song.id, ext: song.ext, expectedDuration: song.durationSeconds) {
                guard !Task.isCancelled, self.playbackGeneration == generation else { return }
                self.load(local, headers: [:], kind: .local, generation: generation)
                return
            }
            guard !Task.isCancelled, self.playbackGeneration == generation else { return }

            let key = self.api.apiKey ?? ""

            // ② 直链：CDN 直连，带宽高、起播最快（优先复用切歌前预取好的直链，省掉一次往返）
            var source: PlaybackSource?
            if minimum.rawValue <= SourceKind.direct.rawValue {
                if let cached = self.prefetchedSource,
                   cached.songID == song.id,
                   Date().timeIntervalSince(cached.at) < 240 {
                    source = cached.source
                    self.prefetchedSource = nil
                } else {
                    do {
                        source = try await self.api.playbackSource(for: song.id)
                    } catch is CancellationError {
                        return
                    } catch {
                        // 直链拿不到（音源过期 / CDN 403）就退回服务端缓存 / 中转
                        Log.player.info("直链不可用，继续回退：\(error.localizedDescription, privacy: .public)")
                    }
                }
            }

            guard !Task.isCancelled, self.playbackGeneration == generation else { return }

            if let source {
                self.load(
                    source.url, headers: source.headers, kind: .direct,
                    ext: source.ext.isEmpty ? song.ext : source.ext,
                    allowStreamLoader: allowStreamLoader,
                    generation: generation
                )
                if self.cacheWritesEnabled {
                    // 让服务端也存一份：以后直链彻底挂掉时可以兜底
                    let api = self.api
                    Task.detached(priority: .utility) {
                        await api.warmServerCache(songID: song.id)
                    }
                }
                return
            }

            // ③ 服务端缓存：直链不可用时，直接放服务端存好的整首（不用等中转重新拉）
            if minimum.rawValue <= SourceKind.serverCache.rawValue, !key.isEmpty {
                let cached = await self.api.isServerCached(songID: song.id)
                if cached {
                    guard !Task.isCancelled, self.playbackGeneration == generation else { return }
                    let url = self.api.cachedStreamURL(for: song.id)
                    let headers = ["X-API-Key": key]
                    self.load(
                        url, headers: headers, kind: .serverCache,
                        ext: song.ext, allowStreamLoader: allowStreamLoader,
                        generation: generation
                    )
                    return
                }
            }

            guard !Task.isCancelled, self.playbackGeneration == generation else { return }

            // ④ 中转
            if let fallback = self.api.streamURL(for: song.id) {
                var headers: [String: String] = [:]
                if !key.isEmpty {
                    headers["X-API-Key"] = key
                }
                self.load(fallback, headers: headers, kind: .relay, generation: generation)
            } else {
                self.state = .failed("无法获取播放地址")
            }
        }
    }

    /// 立即摘掉旧媒体项与所有观察者，防止切歌异步加载期间旧歌继续出声或触发播完/报错回调。
    private func invalidateCurrentMediaItem() {
        streamLoader?.invalidate()
        streamLoader = nil
        statusObservation = nil
        clearStallObserver()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        spectrumMeter.reset()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    /// 当前 item 放不出来：退到下一级来源重试；已经是最后一级了才报失败。
    ///
    /// 最常见的两种：本机缓存文件是半截 / 损坏的（要把它删掉，否则下次又先命中它），
    /// 以及直链过期 / 403（该退回中转，而不是让界面一直转圈）。
    private func handleItemFailure(_ message: String?, item: AVPlayerItem? = nil, generation: UInt64? = nil) {
        if let generation, generation != playbackGeneration { return }
        if let item, item !== player.currentItem { return }
        guard player.currentItem?.status == .failed, let song = queue.current else { return }
        let failedKind = sourceKind
        let activeGen = playbackGeneration
        Log.player.error("播放失败（\(String(describing: failedKind), privacy: .public)）：\(message ?? "未知错误", privacy: .public)")

        // 走的是「边播边存」加载器：先怀疑它。同一来源不经过它重试一次，
        // 缓存的问题不该让这首歌放不出来。
        if usedStreamLoader {
            Task { [weak self] in
                guard let self, self.playbackGeneration == activeGen, self.queue.current?.id == song.id else { return }
                self.startCurrent(from: failedKind, allowStreamLoader: false, isFallback: true)
            }
            return
        }

        let next: SourceKind?
        switch failedKind {
        case .local: next = .direct
        case .direct: next = .serverCache
        case .serverCache: next = .relay
        case .relay: next = nil
        }

        guard let next else {
            state = .failed("播放失败：\(message ?? "音源不可用")")
            updateNowPlaying()
            return
        }

        let cache = self.cache
        Task { [weak self] in
            if failedKind == .local {
                await cache?.remove(songID: song.id)
            }
            // 失败的这段时间里用户可能已经切歌了，别把新歌顶掉
            guard let self, self.playbackGeneration == activeGen, self.queue.current?.id == song.id else { return }
            self.startCurrent(from: next, isFallback: true)
        }
    }

    private func load(
        _ url: URL,
        headers: [String: String],
        kind: SourceKind,
        ext: String = "",
        allowStreamLoader: Bool = true,
        generation: UInt64
    ) {
        guard generation == playbackGeneration else { return }
        // `AVURLAssetHTTPHeaderFieldsKey` 是 AVFoundation 没写进文档、但社区通用多年的键。
        // 音源 CDN 常校验 Referer，不带就是 403。等以后要做下载 / 缓存时，
        // 这里的边界正好换成自建 `AVAssetResourceLoaderDelegate`。
        //
        // `PreferPreciseDurationAndTiming`：
        // - 本地文件：开着（扫盘 <5ms），保证 VBR MP3 / FLAC 跳转完全精准；
        // - 远程弱网流：必须关闭！开着时 AVFoundation 会在开播前通过网络全量扫描 MP3 帧，
        //   弱网下会把首播拖慢 5~15 秒。精准跳转已由 `player.seek(toleranceBefore:.zero)` 兜底。
        var options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL]

        streamLoader?.invalidate()
        streamLoader = nil
        usedStreamLoader = false

        // 边播边存：只有会走网络、缓存开着、不是计费网络（或用户明确允许）时才接管。
        // 接管之后播放器和缓存共用一条下载，不再有「同一首歌拉两遍」。
        let wantsStreamLoader = allowStreamLoader
            && cacheWritesEnabled
            && !url.isFileURL
            && (kind == .direct || kind == .serverCache)
            && (cacheOnMeteredNetwork || !networkCondition.isMetered)

        let asset: AVURLAsset
        if wantsStreamLoader,
           let cache,
           let songID = queue.current?.id,
           let streamingURL = StreamingCacheLoader.streamingURL(for: url) {
            let loader = StreamingCacheLoader(
                originalURL: url, headers: headers, songID: songID, ext: ext, cache: cache
            )
            asset = AVURLAsset(url: streamingURL, options: options)
            asset.resourceLoader.setDelegate(loader, queue: loader.queue)
            streamLoader = loader
            usedStreamLoader = true
        } else {
            if !headers.isEmpty {
                options["AVURLAssetHTTPHeaderFieldsKey"] = headers
            }
            asset = AVURLAsset(url: url, options: options)
        }

        isLocalFile = url.isFileURL
        sourceKind = kind
        let item = AVPlayerItem(asset: asset)
        if !url.isFileURL {
            // 弱网起播只要求 6 秒前向缓冲（比 20 秒起播快 3 倍），网速好时 AVPlayer 与 pump 仍会自动继续缓冲整首
            item.preferredForwardBufferDuration = 6
        }
        observeEnd(of: item, generation: generation)
        observeStall(of: item, generation: generation)
        statusObservation = item.observe(\.status, options: [.new]) { [weak self, weak item] observed, _ in
            guard observed.status == .failed else { return }
            let message = observed.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleItemFailure(message, item: item, generation: generation)
            }
        }
        player.replaceCurrentItem(with: item)
        spectrumMeter.attach(to: item) { [weak self, weak item] in
            guard let self, let item else { return false }
            return self.player.currentItem === item
        }
        activateAudioSession()
        player.play()
        // 不要直接置 .playing：这时候还在缓冲，控制中心会以为已经在放，
        // 进度条自己往前走一截，和真实声音对不上。等 timeControlStatus 变 playing 再说。
        state = .preparing
        buffered = 0
        lastNowPlayingSync = 0
        updateNowPlaying()
        endBackgroundTransition()
        prefetchNextDirectSource()
        Log.player.info("开始播放（来源：\(String(describing: kind), privacy: .public)）")
    }

    /// 预热队列下一首的直链地址（不拉音频字节，只省掉切歌时的 `/api/url` 往返）。
    private func prefetchNextDirectSource() {
        prefetchTask?.cancel()
        let nextPos = queue.position + 1
        guard nextPos >= 0, nextPos < queue.order.count else { return }
        let songIndex = queue.order[nextPos]
        guard queue.songs.indices.contains(songIndex) else { return }
        let nextSong = queue.songs[songIndex]
        if let cached = prefetchedSource, cached.songID == nextSong.id, Date().timeIntervalSince(cached.at) < 180 {
            return
        }
        let api = self.api
        let cache = self.cache
        prefetchTask = Task { [weak self] in
            // 稍微延后 1.5 秒，绝不抢当前歌的首播带宽
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            if let cache, await cache.file(for: nextSong.id, ext: nextSong.ext) != nil {
                return
            }
            guard let source = try? await api.playbackSource(for: nextSong.id), !Task.isCancelled else { return }
            self?.prefetchedSource = (nextSong.id, source, Date())
        }
    }

    private func observeStall(of item: AVPlayerItem, generation: UInt64) {
        clearStallObserver()
        stallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, self.playbackGeneration == generation, self.player.currentItem === item else { return }
                self.handlePlaybackStall(generation: generation)
            }
        }
    }

    private func clearStallObserver() {
        stallRecoveryTask?.cancel()
        stallRecoveryTask = nil
        if let stallObserver {
            NotificationCenter.default.removeObserver(stallObserver)
            self.stallObserver = nil
        }
    }

    /// 后台网络抖动导致播放卡住时，短暂等待缓冲恢复后自动轻推 `play()`，避免永久静默卡死。
    private func handlePlaybackStall(generation: UInt64) {
        guard state == .playing || state == .preparing else { return }
        stallRecoveryTask?.cancel()
        stallRecoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self, !Task.isCancelled, self.playbackGeneration == generation else { return }
            guard self.state == .playing || self.state == .preparing,
                  self.player.currentItem != nil,
                  self.player.timeControlStatus != .playing else { return }
            self.activateAudioSession()
            self.player.play()
        }
    }

    private func beginBackgroundTransition() {
        #if os(iOS)
        endBackgroundTransition()
        backgroundTransitionTask = UIApplication.shared.beginBackgroundTask(withName: "TonicuiscTrackTransition") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundTransition()
            }
        }
        #endif
    }

    private func endBackgroundTransition() {
        #if os(iOS)
        guard backgroundTransitionTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTransitionTask)
        backgroundTransitionTask = .invalid
        #endif
    }

    /// 每次点播 / 自动连播仅在首次真正出声（`.playing`）时写入一次历史，音源回退不重复计数。
    private func reportHistoryIfNeeded() {
        let gen = playbackGeneration
        guard historyReportedGeneration != gen, let songID = activeSongID ?? queue.current?.id else { return }
        historyReportedGeneration = gen
        let api = self.api
        Task.detached(priority: .utility) {
            try? await api.addToLibrary(.history, songID: songID)
        }
    }

    private func observeEnd(of item: AVPlayerItem, generation: UInt64) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, self.playbackGeneration == generation, self.player.currentItem === item else { return }
                self.handlePlaybackEnd()
            }
        }
    }

    private func handlePlaybackEnd() {
        flushListen()
        if sleepTimer == .endOfTrack {
            sleepTimer = .off
            player.pause()
            player.volume = 1.0
            state = .paused
            elapsed = duration
            updateNowPlaying()
            return
        }
        if queue.advance() != nil {
            startCurrent()
        } else {
            // 顺序播放到底：停在最后一首的末尾，不自动清空队列。
            player.pause()
            state = .paused
            elapsed = duration
            updateNowPlaying()
        }
    }

    private func handleTick(_ time: CMTime) {
        syncTransportState()
        updateBuffered()

        let seconds = time.seconds
        guard seconds.isFinite, seconds >= 0 else { return }

        if let target = seekTarget {
            // seek 还没落地：这一拍报的还是旧位置，直接丢掉。
            // 「到没到」和 `playbackTime()` 用同一套判断，两边不能各说各话。
            let settled = abs(seconds - target) <= Self.seekSettleTolerance
                || Date().timeIntervalSinceReferenceDate >= seekDeadline
            guard settled else { return }
            seekTarget = nil
        }

        let delta = seconds - elapsed
        if delta > 0, delta < 2 {
            listenedSeconds += delta
            unreportedSeconds += delta
            // 播满 20 秒就补报一次：热力图 / 统计不必等到暂停或者切歌才动
            if unreportedSeconds >= 20 {
                flushListen()
            }
        }
        elapsed = seconds

        if let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
            duration = itemDuration
        }

        // 睡眠定时倒计时到期：柔音淡出暂停并归零定时
        if case .until(let deadline) = sleepTimer, Date() >= deadline {
            sleepTimer = .off
            if isPlaying {
                pause(fade: true)
            }
        }

        // 歌词变了立刻回写（控制中心 / CarPlay 那行要跟得上），顺带每 3 秒
        // 用真实位置校正一次——缓冲卡住时系统会按 rate 自己插值把进度条往前推。
        let lyric = currentLyric()
        if lyric != lastPushedLyric || seconds - lastNowPlayingSync >= 3 {
            lastNowPlayingSync = seconds
            updateNowPlaying()
        }
    }

    /// 只在「播放中 + 有歌词」时返回当前句。
    private func currentLyric() -> String? {
        guard isPlaying, let lyricProvider else { return nil }
        let text = lyricProvider()?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty ?? true) ? nil : text
    }

    /// 以 AVPlayer 的 `timeControlStatus` 为准校正 UI 状态。
    ///
    /// 这同时兜住了「系统把播放暂停了但 App 不知道」：来电、Siri、别的 App 抢音频时，
    /// AVPlayer 自己会停，状态变成 .paused，这里把 state 跟上。
    private func syncTransportState() {
        switch player.timeControlStatus {
        case .playing where state != .playing && !isFadingOut:
            state = .playing
            reportHistoryIfNeeded()
            updateNowPlaying()
        case .paused where state == .playing:
            state = .paused
            flushListen()
            updateNowPlaying()
        default:
            break
        }
    }

    private func updateBuffered() {
        guard let item = player.currentItem else {
            buffered = 0
            return
        }
        // 本机文件整首都在盘上，`loadedTimeRanges` 有时报不全，别让灰条空着
        if isLocalFile {
            buffered = max(duration, buffered)
            return
        }
        let end = item.loadedTimeRanges
            .map(\.timeRangeValue.end.seconds)
            .filter { $0.isFinite }
            .max() ?? 0
        if end > buffered {
            buffered = end
        }
    }

    /// 上报听歌时长（绑定实际播放过的歌曲 ID）。服务端按设备限速，失败就算了——统计不该影响播放。
    private func flushListen() {
        let seconds = Int(listenedSeconds.rounded())
        listenedSeconds = 0
        unreportedSeconds = 0
        guard seconds >= 5, let songID = activeSongID ?? queue.current?.id else { return }
        let api = self.api
        Task.detached(priority: .utility) {
            try? await api.reportListen(songID: songID, seconds: seconds)
        }
    }

    /// 主动把最新元数据与当前歌词同步到锁屏 / 控制中心（歌词异步加载就绪时由会话层调用）。
    public func refreshNowPlaying() {
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        let song = queue.current
        let lyric = currentLyric()
        lastPushedLyric = lyric

        // 有歌词：第一行「歌名 - 作者」，第二行是当前唱到的那句。
        // 没歌词 / 暂停：就回到常规的歌名 + 作者。
        let title: String?
        let artist: String?
        if let lyric {
            let head = [song?.name, song?.singers]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " - ")
            title = head.isEmpty ? song?.name : head
            artist = lyric
        } else {
            title = song?.name
            artist = song?.singers
        }

        NowPlayingCenter.update(
            title: title,
            artist: artist,
            album: song?.album,
            elapsed: elapsed,
            duration: duration,
            isPlaying: isPlaying,
            artworkURL: queue.current?.coverURL
        )
    }

    #if os(iOS)
    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

        switch type {
        case .began:
            audioSessionActive = false
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                pause()
                Log.player.info("音频被打断，已暂停")
            }
        case .ended:
            let options = (info[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            if options.contains(.shouldResume), wasPlayingBeforeInterruption {
                resume()
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }
    #endif

    private func activateAudioSession() {
        #if os(iOS)
        guard !audioSessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // .playback：静音键拨下也出声，并且允许后台播放（Info.plist 的 UIBackgroundModes）。
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            audioSessionActive = true
        } catch {
            Log.player.error("音频会话激活失败：\(error.localizedDescription, privacy: .public)")
        }
        #endif
    }
}
