import Foundation
import Observation
import TonicCore

/// 「列表」页：三个列表的数量、内容和红心状态。
///
/// 写操作走**乐观更新**：先把界面改掉再发请求，失败了回滚。
/// 红心这种高频轻量操作，等一个来回才变色会让人以为没点上。
@MainActor
@Observable
public final class LibraryModel {
    public private(set) var summary: LibrarySummary = .empty
    public private(set) var items: [LibraryKind: [Song]] = [:]
    public private(set) var isLoading = false
    public private(set) var lastError: String?

    public var api: TonicAPI

    public init(api: TonicAPI) {
        self.api = api
    }

    public func reset() {
        summary = .empty
        items = [:]
        lastError = nil
        isLoading = false
    }

    public func items(for kind: LibraryKind) -> [Song] {
        items[kind] ?? []
    }

    public func isLiked(_ song: Song) -> Bool {
        summary.likeIDs.contains(song.id)
    }

    public func isFavorited(_ song: Song) -> Bool {
        summary.favoriteIDs.contains(song.id)
    }

    public func refreshAll() async {
        isLoading = true
        defer { isLoading = false }

        do {
            summary = try await api.librarySummary()
            lastError = nil
            for kind in LibraryKind.allCases {
                let page = try await api.libraryItems(kind)
                items[kind] = page.items
            }
        } catch let error as APIError where error == .unauthorized {
            summary = .empty
            items = [:]
            lastError = error.localizedDescription
        } catch is CancellationError {
            return
        } catch let error as APIError where error == .cancelled {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            lastError = error.localizedDescription
            Log.library.error("列表加载失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 拖拽重排「我喜欢」或「收藏」列表（乐观更新本地顺序，异步同步到服务端）。
    public func reorder(_ kind: LibraryKind, from source: IndexSet, to destination: Int) {
        guard kind != .history else { return }
        var list = items[kind] ?? []
        guard list.count > 1 else { return }
        // 手动移动切片避免在 TonicUI 额外引入 SwiftUI 依赖
        let moving = source.sorted().map { list[$0] }
        for index in source.sorted(by: >) {
            list.remove(at: index)
        }
        let adjusted = destination - source.filter { $0 < destination }.count
        let clamped = min(max(adjusted, 0), list.count)
        list.insert(contentsOf: moving, at: clamped)
        items[kind] = list

        let orderedIDs = list.map(\.id)
        let api = self.api
        Task {
            do {
                try await api.reorderLibrary(kind, songIDs: orderedIDs)
            } catch {
                Log.library.error("列表重排同步失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 红心 / 收藏。`kind` 只接受 `.like` / `.favorite`。
    public func toggle(_ kind: LibraryKind, song: Song) async {
        guard kind != .history else { return }
        let adding = !summary.contains(kind, songID: song.id)
        apply(adding: adding, kind: kind, song: song)

        do {
            if adding {
                try await api.addToLibrary(kind, songID: song.id)
            } else {
                try await api.removeFromLibrary(kind, songID: song.id)
            }
        } catch is CancellationError {
            apply(adding: !adding, kind: kind, song: song)
            return
        } catch let error as APIError where error == .cancelled {
            apply(adding: !adding, kind: kind, song: song)
            return
        } catch let error as URLError where error.code == .cancelled {
            apply(adding: !adding, kind: kind, song: song)
            return
        } catch {
            apply(adding: !adding, kind: kind, song: song)
            lastError = error.localizedDescription
            return
        }

        // 写入已成功：刷新摘要与列表失败时不回滚用户的操作结果，避免红心「闪回」
        lastError = nil
        do {
            summary = try await api.librarySummary()
            let page = try await api.libraryItems(kind)
            items[kind] = page.items
        } catch {
            Log.library.error("操作已成功，但刷新曲库失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 本地先改一份：id 集合 + 数量 + 列表内容。
    private func apply(adding: Bool, kind: LibraryKind, song: Song) {
        var counts = summary.counts
        switch kind {
        case .like:
            if adding { summary.likeIDs.insert(song.id) } else { summary.likeIDs.remove(song.id) }
            counts.like = max(0, counts.like + (adding ? 1 : -1))
        case .favorite:
            if adding { summary.favoriteIDs.insert(song.id) } else { summary.favoriteIDs.remove(song.id) }
            counts.favorite = max(0, counts.favorite + (adding ? 1 : -1))
        case .history:
            return
        }
        summary.counts = counts

        var list = items[kind] ?? []
        if adding {
            if !list.contains(where: { $0.id == song.id }) {
                list.insert(song, at: 0)
            }
        } else {
            list.removeAll { $0.id == song.id }
        }
        items[kind] = list
    }
}
