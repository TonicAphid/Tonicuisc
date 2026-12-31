import Foundation
import Testing

@testable import TonicCore

private func makeSongs(_ count: Int) -> [Song] {
    (0..<count).map { index in
        Song(id: "kuwo:\(index)", name: "歌 \(index)", singers: "歌手")
    }
}

@Suite("播放队列")
struct PlaybackQueueTests {
    @Test("顺序播放：走到最后一首就停下")
    func sequentialStopsAtEnd() {
        var queue = PlaybackQueue(songs: makeSongs(3), mode: .sequential)
        #expect(queue.current?.id == "kuwo:0")

        let second = queue.advance()
        #expect(second?.id == "kuwo:1")

        let third = queue.advance()
        #expect(third?.id == "kuwo:2")

        // 到底了：返回 nil 由播放器决定「停住」，而不是偷偷回到第一首
        #expect(queue.advance() == nil)
        #expect(queue.current?.id == "kuwo:2")
    }

    @Test("列表循环：最后一首之后回到第一首")
    func repeatAllWraps() {
        var queue = PlaybackQueue(songs: makeSongs(3), mode: .repeatAll)
        _ = queue.advance()
        _ = queue.advance()
        let wrapped = queue.advance()
        #expect(wrapped?.id == "kuwo:0")
    }

    @Test("单曲循环：自动播放不动，手动下一首要动")
    func repeatOneStaysUnlessForced() {
        var queue = PlaybackQueue(songs: makeSongs(3), mode: .repeatOne)

        let automatic = queue.advance()
        #expect(automatic?.id == "kuwo:0", "自动播完一首应当原地重播")

        let manual = queue.advance(force: true)
        #expect(manual?.id == "kuwo:1", "用户点「下一首」必须换歌，否则按钮像是坏了")
    }

    @Test("随机播放：一轮里每首歌都只出现一次")
    func shuffleCoversEverySongOnce() {
        var queue = PlaybackQueue(songs: makeSongs(12), mode: .shuffle)

        var seen: [String] = []
        if let current = queue.current { seen.append(current.id) }
        for _ in 0..<11 {
            if let song = queue.advance() { seen.append(song.id) }
        }

        #expect(seen.count == 12)
        #expect(Set(seen).count == 12)
    }

    @Test("切模式时当前这首歌不能跳走")
    func switchingModeKeepsCurrentSong() {
        var queue = PlaybackQueue(songs: makeSongs(5), mode: .sequential)
        _ = queue.advance()
        _ = queue.advance()
        let before = queue.current?.id

        queue.setMode(.shuffle)
        #expect(queue.current?.id == before)

        queue.setMode(.repeatAll)
        #expect(queue.current?.id == before)

        // 切回顺序播放，位置应该回到歌单里的真实下标
        #expect(queue.position == 2)
    }

    @Test("点某一行：跳到那首歌")
    func jumpSelectsSong() {
        var queue = PlaybackQueue(songs: makeSongs(4), mode: .repeatAll)
        let song = queue.jump(to: "kuwo:2")
        #expect(song?.id == "kuwo:2")
        #expect(queue.current?.id == "kuwo:2")
        #expect(queue.jump(to: "kuwo:不存在") == nil)
    }

    @Test("换一批歌：从指定位置开始")
    func replaceStartingAt() {
        var queue = PlaybackQueue(songs: makeSongs(2), mode: .sequential)
        let fresh = makeSongs(6)
        queue.replace(with: fresh, startingAt: 4)
        #expect(queue.current?.id == "kuwo:4")
        #expect(queue.songs.count == 6)
    }

    @Test("空队列不会崩")
    func emptyQueueIsSafe() {
        var queue = PlaybackQueue()
        #expect(queue.current == nil)
        #expect(queue.advance() == nil)
        #expect(queue.retreat() == nil)
        #expect(queue.jump(to: "kuwo:0") == nil)
        queue.setMode(.shuffle)
        #expect(queue.current == nil)
    }

    @Test("追加歌曲后能接着播")
    func appendKeepsQueueUsable() {
        var queue = PlaybackQueue(songs: makeSongs(1), mode: .sequential)
        queue.append(Song(id: "kuwo:extra", name: "加一首"))
        #expect(queue.songs.count == 2)
        let next = queue.advance()
        #expect(next?.id == "kuwo:extra")
    }

    @Test("随机模式追加歌曲不改变当前播放曲目")
    func shuffleAppendPreservesCurrentSong() {
        for trial in 0..<20 {
            var queue = PlaybackQueue(songs: makeSongs(5), mode: .shuffle)
            _ = queue.advance()
            _ = queue.advance()
            let before = queue.current
            queue.append(Song(id: "kuwo:extra-\(trial)", name: "加一首"))
            #expect(queue.current == before)
        }
    }
}
