import Foundation
import Observation
import TonicCore

/// 歌词加载。
///
/// 后端的 `/api/lyric?format=enhanced` 是「有结论才返回」：没抓完时 `ready: false`，
/// 所以这里要轮询，最多等 20 秒，拿不到就显示「暂无歌词」，不阻塞播放页。
///
/// 拿到之后不再保留原始行，而是整理成 `LyricsTimeline`：offset、逐字单元、间奏都在里面算好，
/// 视图只负责画。
@MainActor
@Observable
final class LyricsModel {
    enum State: Equatable {
        case idle
        case loading
        case ready
        case unavailable(String)
    }

    private(set) var timeline: LyricsTimeline = .empty
    private(set) var state: State = .idle
    private(set) var songID: String?

    var api: TonicAPI
    private let cache: LyricsCache
    /// 歌词加载就绪回调（供会话层立刻刷新锁屏 / 控制中心当前句，后台切歌也能秒出词）。
    var onReady: (@MainActor () -> Void)?

    private var task: Task<Void, Never>?
    /// 上一次是「请求失败」（网络 / 服务端错误），而不是「确实没有歌词」。
    /// 失败的歌下次进播放页应该重试，而不是一直停在「歌词加载失败」。
    private var lastLoadFailed = false

    init(api: TonicAPI, cache: LyricsCache = .shared) {
        self.api = api
        self.cache = cache
    }

    func load(songID: String) {
        if self.songID == songID, !lastLoadFailed { return }
        task?.cancel()
        self.songID = songID
        lastLoadFailed = false
        timeline = .empty
        state = .loading
        task = Task { [weak self] in
            await self?.fetch(songID: songID)
        }
    }

    /// 后台预取队列下一首歌的歌词落盘，切歌时实现 0ms 秒开。
    func prefetch(songID: String) {
        guard self.songID != songID else { return }
        Task { [api, cache] in
            if await cache.load(for: songID) != nil { return }
            if let lyrics = try? await api.lyrics(for: songID), lyrics.ready, !lyrics.lines.isEmpty {
                await cache.save(lyrics, for: songID)
            }
        }
    }

    /// 换服务器时调用：旧地址上的歌词、轮询任务都作废。
    func reset() {
        task?.cancel()
        task = nil
        songID = nil
        lastLoadFailed = false
        timeline = .empty
        state = .idle
    }

    /// 当前这一句的纯文本（控制中心 / CarPlay 第二行用）。
    ///
    /// 间奏返回 nil —— 那里本来就没字，控制中心显示三个点更奇怪。
    /// token 之间的空格按 `spaceAfter` 补，和歌词页渲染保持一致
    /// （英文逐词歌词不补空格会粘成一串）。
    func currentLine(at time: TimeInterval) -> String? {
        guard state == .ready,
              let index = timeline.index(at: time),
              timeline.rows.indices.contains(index) else {
            return nil
        }
        let row = timeline.rows[index]
        guard !row.isInterlude else { return nil }

        var text = ""
        for token in row.tokens {
            text += token.text
            if token.spaceAfter { text += " " }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func fetch(songID: String) async {
        // 先查本地内存 + 磁盘缓存：命中直接秒开，不再重复请求服务端，离线听歌也能显示歌词
        if let cached = await cache.load(for: songID) {
            guard !Task.isCancelled, self.songID == songID else { return }
            let built = LyricsTimeline(lyrics: cached)
            if built.hasLines {
                timeline = built
                state = .ready
                onReady?()
                return
            }
        }

        do {
            var lyrics = try await api.lyrics(for: songID)
            var attempts = 0
            // 服务端首次请求已做 1.5s 短等；若仍未就绪改用 0.7s 快速轮询，不再白等 2 秒
            while !lyrics.ready && attempts < 14 {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                lyrics = try await api.lyrics(for: songID)
                attempts += 1
            }

            guard !Task.isCancelled, self.songID == songID else { return }
            let built = LyricsTimeline(lyrics: lyrics)
            timeline = built
            if built.hasLines {
                state = .ready
                onReady?()
                await cache.save(lyrics, for: songID)
            } else {
                // 等满 20 秒服务端还是没抓完（`ready == false`）≠ 确实没有歌词：
                // 标成「可重试」，下次进播放页会重新问，而不是这首歌整个会话都没词
                lastLoadFailed = !lyrics.ready
                state = .unavailable(lyrics.ready ? "暂无歌词" : "歌词还没准备好")
            }
        } catch {
            guard !Task.isCancelled, self.songID == songID else { return }
            lastLoadFailed = true
            state = .unavailable("歌词加载失败")
        }
    }
}
