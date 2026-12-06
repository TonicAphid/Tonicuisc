import Foundation
import Testing

@testable import TonicCore

@Suite("音频缓存")
struct AudioCacheTests {
    /// 每个测试一个独立的临时目录，互不干扰。
    private func makeCache(limitBytes: Int64 = 0) -> (AudioCache, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "AudioCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        return (AudioCache(directory: directory, limitBytes: limitBytes), directory)
    }

    private func write(_ name: String, bytes: Int, in directory: URL, modified: Date? = nil) throws {
        let url = directory.appending(path: name)
        try Data(repeating: 0x55, count: bytes).write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    @Test("命中：不管 Song.ext 是什么，都能找到已存的文件")
    func hitsRegardlessOfExtension() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("kuwo_1234.flac", bytes: 100 * 1024, in: directory)

        #expect(await cache.file(for: "kuwo:1234", ext: "mp3") != nil, "存的是 flac，查的时候 ext 写 mp3 也要命中")
        #expect(await cache.file(for: "kuwo:1234", ext: "") != nil)
        #expect(await cache.file(for: "kuwo:9999", ext: "mp3") == nil)
    }

    @Test("太小的文件不算命中，并且会被顺手删掉")
    func tinyFilesAreDiscarded() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("a_1.mp3", bytes: 1024, in: directory)

        #expect(await cache.file(for: "a:1", ext: "mp3") == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "a_1.mp3").path))
    }

    @Test("remove 会清掉这首歌所有扩展名的文件，别的歌不受影响")
    func removeDeletesAllVariants() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("a_1.mp3", bytes: 100 * 1024, in: directory)
        try write("a_1.flac", bytes: 100 * 1024, in: directory)
        try write("a_2.mp3", bytes: 100 * 1024, in: directory)

        await cache.remove(songID: "a:1")

        #expect(await cache.file(for: "a:1", ext: "mp3") == nil)
        #expect(await cache.file(for: "a:2", ext: "mp3") != nil)
    }

    @Test("超过上限时先淘汰最久没用的")
    func evictsLeastRecentlyUsed() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("old_1.mp3", bytes: 100 * 1024, in: directory, modified: Date(timeIntervalSinceNow: -3600))
        try write("new_1.mp3", bytes: 100 * 1024, in: directory, modified: Date())

        await cache.setLimit(bytes: 150 * 1024)

        #expect(await cache.file(for: "old:1", ext: "mp3") == nil)
        #expect(await cache.file(for: "new:1", ext: "mp3") != nil)
    }

    @Test("统计")
    func stats() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("a_1.mp3", bytes: 100 * 1024, in: directory)
        try write("a_2.mp3", bytes: 50 * 1024, in: directory)

        let stats = await cache.stats()
        #expect(stats.count == 2)
        #expect(stats.bytes == 150 * 1024)

        await cache.clear()
        #expect(await cache.stats() == AudioCache.Stats())
    }

    // MARK: - commit（下载 / 边播边存共用的收尾）

    private func tempFile(bytes: Int, first: UInt8 = 0x55) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "commit-\(UUID().uuidString).part")
        var data = Data(repeating: 0x55, count: bytes)
        if bytes > 0 { data[0] = first }
        try data.write(to: url)
        return url
    }

    @Test("commit：完整的音频存进缓存，扩展名以 Content-Type 为准")
    func commitStoresValidAudio() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        let temp = try tempFile(bytes: 100 * 1024)

        let stored = await cache.commit(
            temp: temp, songID: "kuwo:1", fallbackExt: "mp3", mime: "audio/flac", expectedLength: 100 * 1024
        )

        #expect(stored)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "kuwo_1.flac").path), "存的是 flac，不能因为 Song.ext 写 mp3 就存成 .mp3")
        #expect(await cache.file(for: "kuwo:1", ext: "mp3") != nil)
    }

    @Test("commit：比声明短的文件（连接被掐断）不能存")
    func commitRejectsTruncated() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        let temp = try tempFile(bytes: 100 * 1024)

        let stored = await cache.commit(
            temp: temp, songID: "a:1", fallbackExt: "mp3", mime: "audio/mpeg", expectedLength: 200 * 1024
        )

        #expect(!stored)
        #expect(await cache.file(for: "a:1", ext: "mp3") == nil)
        #expect(!FileManager.default.fileExists(atPath: temp.path), "校验不过的临时文件要删掉")
    }

    @Test("commit：错误页（html / json）不能当音频存")
    func commitRejectsTextPayloads() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }

        let html = try tempFile(bytes: 100 * 1024, first: 0x3C)  // "<"
        #expect(await cache.commit(temp: html, songID: "a:1", fallbackExt: "mp3", mime: "application/octet-stream", expectedLength: nil) == false)

        let json = try tempFile(bytes: 100 * 1024)
        #expect(await cache.commit(temp: json, songID: "a:2", fallbackExt: "mp3", mime: "application/json", expectedLength: nil) == false)
    }

    @Test("commit：已经存过的不再存第二份")
    func commitSkipsExisting() async throws {
        let (cache, directory) = makeCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("a_1.mp3", bytes: 100 * 1024, in: directory)
        let temp = try tempFile(bytes: 100 * 1024)

        #expect(await cache.commit(temp: temp, songID: "a:1", fallbackExt: "mp3", mime: "audio/mpeg", expectedLength: nil) == false)
        #expect(await cache.stats().count == 1)
    }

    @Test("格式嗅探：靠文件头认格式，不信扩展名")
    func sniffsAudioFormat() {
        func detect(_ bytes: [UInt8], mime: String? = nil, ext: String = "mp3") -> String {
            StreamingCacheLoader.detectTypeIdentifier(head: Data(bytes), mime: mime, ext: ext)
        }
        let pad = [UInt8](repeating: 0, count: 8)

        #expect(detect([0x66, 0x4C, 0x61, 0x43] + pad) == "org.xiph.flac", "fLaC，哪怕 ext 写的是 mp3")
        #expect(detect([0x49, 0x44, 0x33, 0x04] + pad, ext: "flac") == "public.mp3", "ID3")
        #expect(detect([0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70] + pad) == "com.apple.m4a-audio", "ftyp")
        #expect(detect([0x52, 0x49, 0x46, 0x46] + pad) == "com.microsoft.waveform-audio", "RIFF")
        #expect(detect([0xFF, 0xF1] + pad) == "public.aac-audio", "ADTS")
        #expect(detect([0xFF, 0xFB] + pad) == "public.mp3", "MP3 帧头")
    }

    @Test("格式嗅探：认不出来时退回 Content-Type / 扩展名")
    func sniffFallsBack() {
        let unknown = Data([UInt8](repeating: 0x01, count: 12))
        #expect(StreamingCacheLoader.detectTypeIdentifier(head: unknown, mime: "audio/mpeg", ext: "flac") == "public.mp3")
        #expect(StreamingCacheLoader.detectTypeIdentifier(head: unknown, mime: "application/octet-stream", ext: "flac") == "org.xiph.flac")
        #expect(StreamingCacheLoader.detectTypeIdentifier(head: unknown, mime: nil, ext: "") == "public.mp3")
    }
}
