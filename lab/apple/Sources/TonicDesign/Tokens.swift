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
    public static let cornerRadius: CGFloat = 12
    public static let smallRadius: CGFloat = 8
    public static let cardPadding: CGFloat = 14
    public static let rowSpacing: CGFloat = 10
    public static let coverSize: CGFloat = 46
    public static let miniCoverSize: CGFloat = 42
    public static let playerBarHeight: CGFloat = 62
    public static let maxContentWidth: CGFloat = 960
    public static let pagePadding: CGFloat = 16
}

/// 语义色。
///
/// 不建 asset catalog 的原因：`TonicDesign` 在 Swift Package 里，用 `Color("name")`
/// 得配 `Bundle.module`，还要为三个 target 各维护一份资源，成本高于收益。
/// 这里直接包系统语义色，深色模式自动跟随，也不会写死成「白底」。
public enum TonicColor {
    /// 页面底色。
    public static var canvas: Color {
        #if os(macOS)
        return Color(nsColor: .windowBackgroundColor)
        #else
        return Color(uiColor: .systemGroupedBackground)
        #endif
    }

    /// 卡片 / 播放条底色，比 canvas 高一层。
    public static var surface: Color {
        #if os(macOS)
        return Color(nsColor: .controlBackgroundColor)
        #else
        return Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    /// 更淡的一层，用于胶囊标签。
    public static var subtleSurface: Color {
        #if os(macOS)
        return Color(nsColor: .underPageBackgroundColor)
        #else
        return Color(uiColor: .tertiarySystemFill)
        #endif
    }

    public static var separator: Color {
        #if os(macOS)
        return Color(nsColor: .separatorColor)
        #else
        return Color(uiColor: .separator)
        #endif
    }

    /// 品牌主色：和网页 / Flutter 端同一套浅蓝。
    public static let accent = Color(red: 0.176, green: 0.478, blue: 0.961)
    public static let accentSoft = Color(red: 0.176, green: 0.478, blue: 0.961).opacity(0.14)
    public static let like = Color(red: 0.949, green: 0.357, blue: 0.478)
}

/// 字号。
///
/// 直接给语义化的 `Font`，视图里写 `.font(TonicFont.title)` 比 `.system(size: 22, weight: .semibold)`
/// 更容易随 Dynamic Type 一起缩放。
public enum TonicFont {
    public static let pageTitle = Font.system(.largeTitle, design: .rounded).weight(.bold)
    public static let sectionTitle = Font.system(.headline)
    public static let trackTitle = Font.system(.body)
    public static let caption = Font.system(.caption)
    public static let mono = Font.system(.caption, design: .monospaced)
    /// 设备码要让人照着念 / 照着敲。
    public static let code = Font.system(.title, design: .monospaced).weight(.semibold)
}
