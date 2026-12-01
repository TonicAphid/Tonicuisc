import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// GitHub 那种听歌热力图：一周一列、一天一格，颜色越深当天听得越久。
///
/// 数据来源是 `/api/stats/heatmap`，`date` 是服务端本地时区的 `yyyyMMdd` 字符串，
/// 这里按字符串直接对格子，不经过时间戳转换，跨时区也不会错位。
struct ListeningHeatmapView: View {
    let heatmap: ListenHeatmap

    /// 近半年，再长手机上就得横向划很久了。
    private let weeks = 26
    private let cellSize: CGFloat = 11
    private let cellSpacing: CGFloat = 3

    private struct DayCell: Identifiable {
        let id: String
        let date: Date?
        let seconds: Int
    }

    var body: some View {
        let grid = columns

        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: cellSpacing) {
                    ForEach(grid.indices, id: \.self) { index in
                        VStack(spacing: cellSpacing) {
                            ForEach(grid[index]) { cell in
                                cellView(cell)
                            }
                        }
                    }
                }
                .padding(.vertical, 1)
            }
            // 打开就停在最近的日子，别让用户先划到半年前
            .defaultScrollAnchor(.trailing)

            legend
        }
    }

    // MARK: - 格子

    private func cellView(_ cell: DayCell) -> some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(cell.date == nil ? Color.clear : color(for: cell.seconds))
            .frame(width: cellSize, height: cellSize)
            .accessibilityHidden(cell.date == nil)
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text("少")
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(legendColor(level))
                    .frame(width: 10, height: 10)
            }
            Text("多")
            Spacer()
            Text("近半年 · 12h 封顶")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }

    /// 一天听满 12 小时就算最深：日常使用很少真听到 24 小时，
    /// 按 24 小时分档的话大部分格子都挤在最浅的一档，看不出强度。
    private func color(for seconds: Int) -> Color {
        guard seconds > 0 else { return TonicColor.subtleSurface }
        let ratio = min(1, Double(seconds) / (12 * 3600))
        if ratio > 0.75 { return TonicColor.accent }
        if ratio > 0.5 { return TonicColor.accent.opacity(0.72) }
        if ratio > 0.25 { return TonicColor.accent.opacity(0.5) }
        return TonicColor.accent.opacity(0.28)
    }

    private func legendColor(_ level: Int) -> Color {
        switch level {
        case 0: return TonicColor.subtleSurface
        case 1: return TonicColor.accent.opacity(0.28)
        case 2: return TonicColor.accent.opacity(0.5)
        case 3: return TonicColor.accent.opacity(0.72)
        default: return TonicColor.accent
        }
    }

    // MARK: - 布局

    /// 按周切列。第一列可能不满 7 格（对齐全周），最后一周补透明格保持方块对齐。
    private var columns: [[DayCell]] {
        var byDay: [String: Int] = [:]
        for item in heatmap.items {
            byDay[item.date] = item.seconds
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let earliest = calendar.date(byAdding: .day, value: -(weeks * 7 - 1), to: today) ?? today

        // 退到这一周的第一天（跟随系统区域设置，周一起还是周日起都行）
        let weekday = calendar.component(.weekday, from: earliest)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        let gridStart = calendar.date(byAdding: .day, value: -offset, to: earliest) ?? earliest

        var result: [[DayCell]] = []
        var column: [DayCell] = []
        var cursor = gridStart

        while cursor <= today {
            let key = Self.dayFormatter.string(from: cursor)
            column.append(DayCell(id: key, date: cursor, seconds: byDay[key] ?? 0))

            if column.count == 7 {
                result.append(column)
                column = []
            }
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? today.addingTimeInterval(86400)
        }

        if !column.isEmpty {
            // 最后一周不满 7 天：补透明格，保证所有列等高
            while column.count < 7 {
                column.append(
                    DayCell(
                        id: "pad-\(result.count)-\(column.count)",
                        date: nil,
                        seconds: 0
                    )
                )
            }
            result.append(column)
        }

        return result
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        // 固定格式必须配 POSIX，否则用户改成阿拉伯历之类的日历会解析出别的日期
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()
}
