import Foundation
import Testing

@testable import TonicCore

@Suite("模型解码")
struct ModelDecodingTests {
    /// 和后端 `/api/search` 的 item 完全一致的样本（字段名一个不差）。
    private let songJSON = """
    {
      "id": "kuwo:123456",
      "source": "kuwo",
      "source_label": "酷我",
      "root_source": "",
      "name": "晴天",
      "singers": "周杰伦",
      "album": "叶惠美",
      "ext": "mp3",
      "duration": "04:29",
      "duration_s": 269,
      "file_size": "10.2M",
      "cover_url": "https://example.com/cover.jpg",
      "has_lyric": true
    }
    """

    @Test("正常的歌曲字段能完整解出来")
    func songDecodes() throws {
        let song = try JSONDecoder().decode(Song.self, from: Data(songJSON.utf8))
        #expect(song.id == "kuwo:123456")
        #expect(song.name == "晴天")
        #expect(song.singers == "周杰伦")
        #expect(song.sourceLabel == "酷我")
        #expect(song.durationSeconds == 269)
        #expect(song.coverURL == URL(string: "https://example.com/cover.jpg"))
        #expect(song.hasLyric)
        #expect(song.subtitle == "周杰伦 · 叶惠美 · 04:29")
    }

    @Test("字段类型跑偏 / 缺失时不该让整页空白")
    func songToleratesBadTypes() throws {
        let json = """
        {"id":"kuwo:1","name":"","singers":"","duration_s":"180","cover_url":"","has_lyric":"1"}
        """
        let song = try JSONDecoder().decode(Song.self, from: Data(json.utf8))
        #expect(song.name == "未知歌曲", "空名字要兜底，否则列表里是一行空气")
        #expect(song.singers == "未知歌手")
        #expect(song.durationSeconds == 180, "字符串形式的时长也要认")
        #expect(song.coverURL == nil, "空封面地址不能变成一个空 URL")
        #expect(song.hasLyric)
    }

    @Test("列表数量是字典，解成三个具名属性")
    func libraryCountsDecodes() throws {
        let json = """
        {"counts":{"like":12,"favorite":3,"history":88},"like_ids":["a","b"],"favorite_ids":["c"]}
        """
        let counts = try JSONDecoder().decode(LibraryCounts.self, from: Data("{\"like\":12,\"favorite\":3,\"history\":88}".utf8))
        #expect(counts.like == 12)
        #expect(counts.count(for: .favorite) == 3)

        let payload = try JSONDecoder().decode(LibrarySummaryPayload.self, from: Data(json.utf8))
        #expect(payload.likeIDs == ["a", "b"])
        #expect(payload.counts.history == 88)
    }

    @Test("歌单封面取服务端给的第一首封面")
    func playlistCoverDecodes() throws {
        let json = """
        {"id":"000001","name":"通勤","cover":"https://cover/x.jpg","public":true,"mine":true,"count":2}
        """
        let playlist = try JSONDecoder().decode(Playlist.self, from: Data(json.utf8))
        #expect(playlist.coverURL == URL(string: "https://cover/x.jpg"))
        #expect(playlist.isPublic)
        #expect(playlist.isMine)
        #expect(playlist.count == 2)

        let empty = try JSONDecoder().decode(Playlist.self, from: Data("{\"id\":\"1\"}".utf8))
        #expect(empty.cover == "")
        #expect(empty.coverURL == nil, "空封面不能变成一个空 URL")
    }

    @Test("歌词按毫秒解，转成秒再给播放器")
    func lyricDecoding() throws {
        let json = """
        {"format":"enhanced","ready":true,"provider":"kugou","offset_ms":120,
         "lines":[{"start":1000,"end":3000,"text":"晴天","words":[{"s":1000,"e":2000,"t":"晴"},{"s":2000,"e":3000,"t":"天"}],"translation":"","roman":""}]}
        """
        let lyrics = try JSONDecoder().decode(EnhancedLyrics.self, from: Data(json.utf8))
        #expect(lyrics.ready)
        #expect(lyrics.offset == 0.12)
        #expect(lyrics.lines.first?.text == "晴天")
        #expect(lyrics.lines.first?.words.count == 2)
    }
}

@Suite("服务器地址")
struct ServerAddressTests {
    @Test("不带协议头的地址自动补 http://")
    func addsScheme() {
        #expect(ServerAddress.normalize("192.168.1.10:8000")?.absoluteString == "http://192.168.1.10:8000")
    }

    @Test("公网域名不带协议头时默认 https，局域网 / 本机仍是 http")
    func publicHostDefaultsToHTTPS() {
        #expect(ServerAddress.normalize("music.example.com")?.absoluteString == "https://music.example.com")
        #expect(ServerAddress.normalize("nas.local:8000")?.absoluteString == "http://nas.local:8000")
        #expect(ServerAddress.normalize("localhost:8000")?.absoluteString == "http://localhost:8000")
        #expect(ServerAddress.normalize("172.20.0.5")?.absoluteString == "http://172.20.0.5")
        #expect(ServerAddress.normalize("8.8.8.8")?.absoluteString == "https://8.8.8.8")
    }

    @Test("末尾斜杠去掉，路径保留")
    func trimsTrailingSlash() {
        #expect(ServerAddress.normalize("https://example.com/tonic/")?.absoluteString == "https://example.com/tonic")
    }

    @Test("空格 / 空串 / 没有主机名都算非法")
    func rejectsInvalid() {
        #expect(ServerAddress.normalize("") == nil)
        #expect(ServerAddress.normalize("   ") == nil)
        #expect(ServerAddress.normalize("http://") == nil)
        #expect(ServerAddress.normalize("http://nas 8000") == nil)
    }

    @Test("显示时去掉协议头")
    func displayStripsScheme() {
        let url = ServerAddress.normalize("http://127.0.0.1:8000")!
        #expect(ServerAddress.display(url) == "127.0.0.1:8000")
    }
}

@Suite("偏好与设备码")
struct PreferencesAndCodeTests {
    @Test("最近搜索：去重、忽略大小写、最近的在最前")
    func rememberDedupes() {
        var preferences = Preferences()
        preferences.remember("周杰伦")
        preferences.remember("晴天")
        preferences.remember("周杰伦")
        #expect(preferences.recentSearches == ["周杰伦", "晴天"])

        preferences.remember("   ")
        #expect(preferences.recentSearches.count == 2, "空白关键词不该进历史")
    }

    @Test("最近搜索有上限")
    func rememberCaps() {
        var preferences = Preferences()
        for index in 0..<(Preferences.maximumRecentSearches + 5) {
            preferences.remember("关键词 \(index)")
        }
        #expect(preferences.recentSearches.count == Preferences.maximumRecentSearches)
        #expect(preferences.recentSearches.first == "关键词 \(Preferences.maximumRecentSearches + 4)")
    }

    @Test("设备码：8 位 + 连字符，且不含容易看错的字符")
    func userCodeFormat() {
        let code = DeviceCodeGenerator.userCode()
        #expect(code.count == 9)
        let parts = code.split(separator: "-")
        #expect(parts.count == 2)
        #expect(parts.allSatisfy { $0.count == 4 })
        // 去掉容易看错的 0/O/1/I：用户要照着屏幕把这些字符敲进浏览器
        let confusing = "0O1I"
        #expect(code.allSatisfy { !confusing.contains($0) })
    }

    @Test("轮询密钥足够长")
    func pollSecretLength() {
        #expect(DeviceCodeGenerator.pollSecret().count == 64)
        #expect(DeviceCodeGenerator.pollSecret() != DeviceCodeGenerator.pollSecret())
    }

    @Test("设备码登录链接直接带 ?code=，省得在手机和电脑之间再抄一遍")
    func loginURLCarriesCode() {
        let challenge = DeviceChallenge(userCode: "A1B1-C1D1", pollSecret: "secret", expiresIn: 600)

        let plain = challenge.loginURL(baseURL: URL(string: "http://192.168.1.10:8000")!)
        #expect(plain.absoluteString == "http://192.168.1.10:8000/login?code=A1B1-C1D1")

        // 服务器挂在子路径上时也要拼对
        let nested = challenge.loginURL(baseURL: URL(string: "https://music.example.com/tonic")!)
        #expect(nested.absoluteString == "https://music.example.com/tonic/login?code=A1B1-C1D1")
    }

    @Test("置顶歌单：本机偏好落盘后还在")
    func pinnedPlaylistsPersist() {
        let suite = "tonic.tests.pinnedPlaylists"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)

        var preferences = Preferences()
        preferences.pinnedPlaylistIDs = ["p2", "p1"]
        PreferencesStorage.save(preferences, to: defaults)
        #expect(PreferencesStorage.load(from: defaults).pinnedPlaylistIDs == ["p2", "p1"])

        defaults.removePersistentDomain(forName: suite)
    }
}
