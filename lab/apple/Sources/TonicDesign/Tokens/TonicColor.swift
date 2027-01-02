import SwiftUI

/// Tonicuisc 极简编辑杂志感色彩体系。
///
/// 以纯黑 OLED / 深曜石黑为画布，依靠克制的石墨灰阶建立空间层级，
/// 品牌主色采用高识别度的「琥珀金」（Luminous Warm Amber），彻底区别于常见红/绿流媒体播放器。
public enum TonicColor {
    /// 页面主画布：iOS 纯黑 OLED，macOS 深曜石黑。
    public static var canvas: Color {
        #if os(macOS)
        return Color(red: 0.027, green: 0.027, blue: 0.035)
        #else
        return Color.black
        #endif
    }

    /// 一级容器面：克制的深石墨灰，无需重描边也能与纯黑画布拉开层次。
    public static let surface = Color(red: 0.067, green: 0.067, blue: 0.078)

    /// 二级抬升面：次要按钮、悬浮底盘、弹出卡片内部块。
    public static let elevatedSurface = Color(red: 0.102, green: 0.102, blue: 0.122)

    /// 轻柔底面：骨架占位、胶囊标签、热力图空格。
    public static let subtleSurface = Color(red: 0.129, green: 0.129, blue: 0.153)

    /// 极细发丝线：仅用于防止纯黑封面融入黑底，或建立克制的编辑分割线。
    public static let hairline = Color.white.opacity(0.08)

    /// 列表行分割线。
    public static let separator = Color.white.opacity(0.09)

    /// 品牌主色：温润明亮的琥珀金（#F2A93B）。
    public static let accent = Color(red: 0.949, green: 0.663, blue: 0.231)

    /// 品牌主色柔光底色。
    public static let accentSoft = Color(red: 0.949, green: 0.663, blue: 0.231).opacity(0.14)

    /// 琥珀金主按钮上的深墨色前景文字，保证杂志级高对比度。
    public static let accentForeground = Color(red: 0.04, green: 0.04, blue: 0.05)

    /// 喜欢 / 红心专属语义色：克制的暖珊瑚红（#F25F5C）。
    public static let like = Color(red: 0.949, green: 0.373, blue: 0.361)

    /// 喜欢柔光底色。
    public static let likeSoft = Color(red: 0.949, green: 0.373, blue: 0.361).opacity(0.14)

    /// 文字墨色层级。
    public static let inkPrimary = Color.white.opacity(0.95)
    public static let inkSecondary = Color.white.opacity(0.58)
    public static let inkTertiary = Color.white.opacity(0.36)
}
