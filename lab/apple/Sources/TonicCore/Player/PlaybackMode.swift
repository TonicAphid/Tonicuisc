import Foundation

/// 四种播放模式，与 Flutter 客户端 / 网页播放器保持一致。
public enum PlaybackMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 顺序播放：放到底就停。
    case sequential
    /// 列表循环。
    case repeatAll
    /// 单曲循环。
    case repeatOne
    /// 随机（顺序随机后循环，保证一轮之内不重复）。
    case shuffle

    public var id: String { rawValue }
}
