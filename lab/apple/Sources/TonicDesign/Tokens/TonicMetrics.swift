import SwiftUI

/// 全局尺寸、圆角与间距标准。
///
/// 采用更克制的专辑封套圆角比例（10%，上限 14pt）与更舒展的章节留白，
/// 消除传统卡片的「圆润臃肿感」，强化平面杂志的建筑线条。
public enum TonicMetrics {
    public static let heroRadius: CGFloat = 20
    public static let cornerRadius: CGFloat = 14
    public static let smallRadius: CGFloat = 8

    public static let pagePadding: CGFloat = 20
    public static let sectionSpacing: CGFloat = 32
    public static let cardPadding: CGFloat = 16
    public static let rowSpacing: CGFloat = 12

    public static let coverSize: CGFloat = 48
    public static let miniCoverSize: CGFloat = 40
    public static let playerBarHeight: CGFloat = 60
    public static let maxContentWidth: CGFloat = 980

    /// 专辑封面标准圆角：干练微弧，不再过度圆润。
    public static func coverRadius(for size: CGFloat) -> CGFloat {
        min(max(size * 0.10, 5), 14)
    }
}

/// 统一动效曲线。
public enum TonicMotion {
    public static let snappy = Animation.spring(response: 0.24, dampingFraction: 0.78)
    public static let smooth = Animation.spring(response: 0.38, dampingFraction: 0.86)
    public static let press = Animation.spring(response: 0.16, dampingFraction: 0.64)
}
