import Foundation
import Testing

@testable import TonicCore

@Suite("歌单导入")
struct ImportJobTests {
    /// 和后端 `/api/import/{id}` 的 `job` 完全一致的样本。
    private let jobJSON = """
    {
      "id": "abc123def456",
      "state": "running",
      "url": "https://y.qq.com/n/ryqq_v2/playlist/9659393897",
      "disstid": "9659393897",
      "source_name": "测试歌单",
      "source_cover": "https://cover/x.jpg",
      "playlist_id": "p1",
      "total": 10,
      "matched": 4,
      "unmatched_count": 1,
      "done": 5,
      "progress": 0.5,
      "unmatched": [
        {"title": "不存在的歌", "artists": "无名氏", "album": "", "reason": "没有匹配到"}
      ],
      "errors": [],
      "message": "",
      "created": 1730000000.5,
      "updated": 1730000010
    }
    """

    @Test("任务字段按后端的 snake_case 解出来")
    func jobDecodes() throws {
        let job = try JSONDecoder().decode(ImportJob.self, from: Data(jobJSON.utf8))

        #expect(job.id == "abc123def456")
        #expect(job.state == "running")
        #expect(job.sourceName == "测试歌单")
        #expect(job.sourceCover == "https://cover/x.jpg")
        #expect(job.playlistID == "p1")
        #expect(job.total == 10)
        #expect(job.matched == 4)
        #expect(job.unmatched.first?.title == "不存在的歌")
        #expect(job.unmatched.first?.reason == "没有匹配到")
        #expect(job.isActive)
        #expect(!job.isTerminal)
        #expect(job.createdAt != nil, "服务端时间戳是浮点秒，要转成 Date")
    }

    @Test("缺字段 / 类型跑偏也不能让任务页空白")
    func jobToleratesBadTypes() throws {
        let json = """
        {"id":123,"state":"done","total":"3","matched":"2","unmatched":null,"message":null}
        """
        let job = try JSONDecoder().decode(ImportJob.self, from: Data(json.utf8))

        #expect(job.id == "123", "数字 id 也要认")
        #expect(job.total == 3, "字符串形式的数量也要认")
        #expect(job.matched == 2)
        #expect(job.unmatched.isEmpty)
        #expect(job.message.isEmpty)
        #expect(job.isTerminal)
        #expect(job.stateTitle == "已完成")
    }

    @Test("进度 = 已处理 / 总数；total 为 0 时不除零")
    func progress() throws {
        let partial = try JSONDecoder().decode(ImportJob.self, from: Data("""
        {"id":"a","state":"running","total":4,"matched":2,
         "unmatched":[{"title":"x","artists":"","album":"","reason":"没有匹配到"}]}
        """.utf8))
        #expect(partial.completed == 3)
        #expect(abs(partial.progress - 0.75) < 0.001)

        let queued = try JSONDecoder().decode(ImportJob.self, from: Data("""
        {"id":"b","state":"queued"}
        """.utf8))
        #expect(queued.total == 0)
        #expect(queued.progress == 0, "还没拉到歌单时进度按 0 算")
        #expect(queued.stateTitle == "排队中")
    }

    @Test("终态判断覆盖 done / failed / cancelled")
    func terminalStates() throws {
        for state in ["done", "failed", "cancelled"] {
            let job = try JSONDecoder().decode(ImportJob.self, from: Data("""
            {"id":"x","state":"\(state)"}
            """.utf8))
            #expect(job.isTerminal, "\(state) 应该算终态")
        }
        let unknown = try JSONDecoder().decode(ImportJob.self, from: Data("""
        {"id":"x","state":"paused"}
        """.utf8))
        #expect(unknown.isActive, "没见过的新状态先继续轮询，别当成结束")
    }
}
