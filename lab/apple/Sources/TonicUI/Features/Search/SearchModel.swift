import Foundation
import Observation
import TonicCore

/// 搜索页状态机。
///
/// 分页策略：首屏 30 条，滑到底再要下一页（`/api/search?offset=`）。
/// 每次请求都带 `limit`，避免服务端默认值变化把首屏撑爆。
@MainActor
@Observable
public final class SearchModel {
    public enum Phase: Equatable, Sendable {
        case idle
        case searching
        case loaded
        case failed(String)
    }

    public var query: String = ""
    public private(set) var phase: Phase = .idle
    public private(set) var results: [Song] = []
    public private(set) var total = 0
    /// 服务端这次搜索耗时（秒）。
    public private(set) var elapsed: Double = 0
    public private(set) var hasMore = false
    public private(set) var isLoadingMore = false

    public var api: TonicAPI

    private var task: Task<Void, Never>?
    /// 搜索返回后在后台补 QQ 封面：搜出来先给音源图，服务端查完再原地换掉。
    private var coverTask: Task<Void, Never>?
    private var offset = 0
    private var submittedKeyword = ""
    private let pageSize = 30

    public init(api: TonicAPI) {
        self.api = api
    }

    public var isBusy: Bool { phase == .searching }

    public func submit() {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            reset()
            return
        }

        task?.cancel()
        coverTask?.cancel()
        submittedKeyword = keyword
        results = []
        offset = 0
        total = 0
        elapsed = 0
        hasMore = false
        isLoadingMore = false
        phase = .searching

        task = Task { [weak self] in
            await self?.load(keyword: keyword, reset: true)
        }
    }

    public func loadMore() {
        guard hasMore, !isLoadingMore, phase == .loaded else { return }
        let keyword = submittedKeyword
        guard !keyword.isEmpty else { return }

        isLoadingMore = true
        task = Task { [weak self] in
            await self?.load(keyword: keyword, reset: false)
        }
    }

    public func reset() {
        task?.cancel()
        task = nil
        coverTask?.cancel()
        coverTask = nil
        phase = .idle
        results = []
        total = 0
        elapsed = 0
        hasMore = false
        isLoadingMore = false
        offset = 0
        submittedKeyword = ""
    }

    private func load(keyword: String, reset: Bool) async {
        defer { isLoadingMore = false }
        do {
            let page = try await api.search(
                keyword: keyword,
                offset: reset ? 0 : offset,
                limit: pageSize
            )
            guard !Task.isCancelled else { return }

            if reset {
                results = page.items
            } else {
                // 翻页时后端可能把上一页尾巴又给回来，按 id 去重，避免列表里出现两份
                let existing = Set(results.map(\.id))
                results.append(contentsOf: page.items.filter { !existing.contains($0.id) })
            }
            offset = page.offset + page.items.count
            total = page.total
            elapsed = page.elapsed
            hasMore = page.hasMore
            phase = .loaded

            // 服务端是「搜索不等封面、后台查 QQ」：这里等它查完再原地换，
            // 不用用户再搜一遍才看到 QQ 封面。
            refreshCovers(for: results.map(\.id))
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            if reset {
                phase = .failed(error.localizedDescription)
            }
            Log.ui.error("搜索失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 用 `/api/covers` 的结论替换封面。失败无所谓：音源原图照常显示。
    private func refreshCovers(for ids: [String]) {
        coverTask?.cancel()
        guard !ids.isEmpty else { return }

        coverTask = Task { [weak self] in
            guard let self else { return }
            do {
                let covers = try await self.api.covers(ids: ids)
                guard !Task.isCancelled, self.phase == .loaded else { return }

                var changed = false
                let updated = self.results.map { song -> Song in
                    guard let raw = covers[song.id], !raw.isEmpty,
                          let url = URL(string: raw), url.scheme != nil else { return song }
                    let replaced = song.replacingCover(url)
                    if replaced != song { changed = true }
                    return replaced
                }
                if changed { self.results = updated }
            } catch let error as APIError where error == .cancelled {
                return
            } catch {
                Log.ui.error("封面补全失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
