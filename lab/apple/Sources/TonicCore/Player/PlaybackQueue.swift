import Foundation

/// 播放队列（纯值类型，不碰 AVFoundation）。
///
/// 为什么要单独抽出来：播放模式 + 随机顺序 + 边界条件（放到底、上一首、切模式时
/// 保持当前歌不跳）是**最容易写错又最难手测**的部分。做成纯逻辑就能直接在单测里
/// 跑几十种组合，不必真的出声。
///
/// 内部用 `order: [Int]` 保存播放顺序（存的是 `songs` 的下标）：
/// - 顺序 / 循环模式：`order == Array(songs.indices)`
/// - 随机模式：`order` 是打乱后的下标，`position` 是当前在 `order` 里的位置
///
/// 这样切模式时只要重建 `order` 并把 `position` 对到当前歌，歌单本身不会乱。
public struct PlaybackQueue: Sendable, Equatable {
    public private(set) var songs: [Song]
    public private(set) var order: [Int]
    public private(set) var position: Int
    public private(set) var mode: PlaybackMode

    public init(songs: [Song] = [], mode: PlaybackMode = .sequential) {
        self.songs = songs
        self.mode = mode
        self.order = Array(songs.indices)
        self.position = songs.isEmpty ? -1 : 0
        if mode == .shuffle {
            self.order.shuffle()
        }
    }

    public var current: Song? {
        guard position >= 0, position < order.count else { return nil }
        let index = order[position]
        guard songs.indices.contains(index) else { return nil }
        return songs[index]
    }

    public var isEmpty: Bool { songs.isEmpty }

    public func contains(songID: String) -> Bool {
        songs.contains { $0.id == songID }
    }

    /// 换一批歌（搜索结果、歌单、列表），从指定位置开始播。
    public mutating func replace(with songs: [Song], startingAt index: Int = 0) {
        self.songs = songs
        rebuildOrder()
        guard !order.isEmpty else {
            position = -1
            return
        }
        let clamped = min(max(index, 0), songs.count - 1)
        position = order.firstIndex(of: clamped) ?? 0
    }

    /// 插队到「下一首播放」：紧接在当前正在播的歌后面；若队列为空则直接作为当前曲目。
    public mutating func insertNext(_ song: Song) {
        if songs.isEmpty || position < 0 {
            songs = [song]
            order = [0]
            position = 0
            return
        }
        let targetSlot = min(position + 1, order.count)
        if let existingIndex = songs.firstIndex(where: { $0.id == song.id }) {
            // 如果已经在队列里且不是当前这首，挪到下一首位置避免重复
            if let existingSlot = order.firstIndex(of: existingIndex) {
                if existingSlot == position { return }
                order.remove(at: existingSlot)
                if existingSlot < position {
                    position -= 1
                }
                let adjustedSlot = min(position + 1, order.count)
                order.insert(existingIndex, at: adjustedSlot)
                return
            }
        }
        songs.append(song)
        let index = songs.count - 1
        order.insert(index, at: targetSlot)
    }

    /// 追加一首到末尾（随机模式下仅插到当前位置之后，避免当前正在播放的索引错位）。
    public mutating func append(_ song: Song) {
        songs.append(song)
        let index = songs.count - 1
        if mode == .shuffle && !order.isEmpty && position >= 0 {
            let start = min(position + 1, order.count)
            order.insert(index, at: Int.random(in: start...order.count))
        } else if mode == .shuffle {
            order.insert(index, at: Int.random(in: 0...order.count))
        } else {
            order.append(index)
        }
        if position < 0 {
            position = order.isEmpty ? -1 : 0
        }
    }

    @discardableResult
    public mutating func jump(to songID: String) -> Song? {
        guard let index = songs.firstIndex(where: { $0.id == songID }),
              let slot = order.firstIndex(of: index) else { return nil }
        position = slot
        return current
    }

    /// 下一首。
    ///
    /// - `force == false`：单曲循环时原地不动（自动播放到底的行为）
    /// - `force == true`：用户主动点「下一首」，即使单曲循环也要换（否则按钮像坏了）
    /// - 顺序播放到底返回 nil，交给调用方决定停不停
    @discardableResult
    public mutating func advance(force: Bool = false) -> Song? {
        guard !order.isEmpty else { return nil }
        if mode == .repeatOne && !force { return current }

        switch mode {
        case .sequential:
            guard position + 1 < order.count else { return nil }
            position += 1
        case .repeatAll, .repeatOne, .shuffle:
            position = (position + 1) % order.count
        }
        return current
    }

    @discardableResult
    public mutating func retreat(force: Bool = false) -> Song? {
        guard !order.isEmpty else { return nil }
        if mode == .repeatOne && !force { return current }

        if position > 0 {
            position -= 1
        } else if mode == .repeatAll || mode == .shuffle {
            position = order.count - 1
        }
        return current
    }

    /// 切模式时保持「当前这首歌」不动，只重建播放顺序。
    public mutating func setMode(_ newMode: PlaybackMode) {
        guard newMode != mode else { return }
        let currentID = current?.id
        mode = newMode
        rebuildOrder()

        if let currentID,
           let index = songs.firstIndex(where: { $0.id == currentID }),
           let slot = order.firstIndex(of: index) {
            position = slot
        } else if order.isEmpty {
            position = -1
        } else {
            position = min(max(position, 0), order.count - 1)
        }
    }

    public mutating func removeAll(keepingMode: Bool = true) {
        songs = []
        order = []
        position = -1
        if !keepingMode {
            mode = .sequential
        }
    }

    private mutating func rebuildOrder() {
        order = Array(songs.indices)
        if mode == .shuffle {
            order.shuffle()
        }
    }
}
