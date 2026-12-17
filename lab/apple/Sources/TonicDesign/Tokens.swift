import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 尺寸与间距。
///
/// 全部集中在这里，别在 View 里散落魔法数字——三端统一，改一处就够。
public enum TonicMetrics {
    public static let cornerRadius: CGFloat = 16
    public static let smallRadius: CGFloat = 10
    public static let cardPadding: CGFloat = 16
    public static let rowSpacing: CGFloat = 12
    public static let coverSize: CGFloat = 50
    public static let miniCoverSize: CGFloat = 42
    public static let playerBarHeight: CGFloat = 62
    public static let maxContentWidth: CGFloat = 960
    public static let pagePadding: CGFloat = 20
}

/// 语义色。
///
/// 面向纯黑 OLED 画布设计的深色视觉体系：
/// 纯黑底色衬托专辑封面的真实色彩与卡片底部高光，主色为高饱和度音乐感玫瑰红。
public enum TonicColor {
    /// 页面底色：iOS 纯黑 OLED 画布，macOS 深曜石黑。
    public static var canvas: Color {
        #if os(macOS)
        return Color(red: 0.04, green: 0.04, blue: 0.05)
        #else
        return Color.black
        #endif
    }

    /// 卡片 / 轻容器底色，在纯黑上拉开清晰的质感层级。
    public static var surface: Color {
        Color(white: 0.105)
    }

    /// 更淡的一层，用于胶囊标签、骨架与轻按压反馈。
    public static var subtleSurface: Color {
        Color(white: 0.16)
    }

    public static var separator: Color {
        Color.white.opacity(0.12)
    }

    /// 品牌主色：鲜明玫瑰红，兼顾情绪张力与高对比度。
    public static let accent = Color(red: 0.980, green: 0.176, blue: 0.333)
    public static let accentSoft = Color(red: 0.980, green: 0.176, blue: 0.333).opacity(0.16)
    public static let like = Color(red: 0.980, green: 0.176, blue: 0.333)
}

/// 字号。
public enum TonicFont {
    public static let pageTitle = Font.system(.largeTitle, design: .rounded).weight(.bold)
    public static let sectionTitle = Font.system(.title3).weight(.bold)
    public static let trackTitle = Font.system(.body).weight(.medium)
    public static let caption = Font.system(.caption)
    public static let mono = Font.system(.caption, design: .monospaced)
    /// 设备码要让人照着念 / 照着敲。
    public static let code = Font.system(.title, design: .monospaced).weight(.semibold)
}
