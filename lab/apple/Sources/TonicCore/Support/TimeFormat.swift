import Foundation

/// 时间格式化。
///
/// 后端给的 `duration` 已经是 `"03:45"` 这种字符串，直接显示；
/// 这个工具只处理播放器自己的 `TimeInterval`。
public enum TimeFormat {
    /// 秒 → `m:ss`，超过一小时 → `h:mm:ss`。
    public static func clock(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// 秒 → `1 小时 23 分` 这种给人看的总时长。
    public static func humanized(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 分钟" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 {
            return minutes > 0 ? "\(hours) 小时 \(minutes) 分" : "\(hours) 小时"
        }
        if minutes > 0 { return "\(minutes) 分钟" }
        return "\(total) 秒"
    }
}
