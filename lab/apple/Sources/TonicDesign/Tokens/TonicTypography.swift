import SwiftUI

/// 编辑杂志感字体排印体系。
///
/// 全局统一使用 SF Pro 无衬线家族，大标题紧字距强化力量感，
/// 眉标（Eyebrow）采用大写微扩字距建立刊物秩序，数字统一等宽对齐。
public enum TonicFont {
    public static let heroTitle = Font.system(size: 28, weight: .bold)
    public static let pageTitle = Font.system(.largeTitle).weight(.bold)
    public static let sectionTitle = Font.system(size: 20, weight: .bold)
    public static let eyebrow = Font.system(size: 11, weight: .semibold)
    public static let cardTitle = Font.system(size: 15, weight: .semibold)
    public static let trackTitle = Font.system(size: 15.5, weight: .medium)
    public static let subtitle = Font.system(size: 13.5, weight: .regular)
    public static let caption = Font.system(size: 12, weight: .regular)
    public static let mono = Font.system(size: 11.5, weight: .medium, design: .monospaced)
    /// 设备配对码：大字号等宽，方便对照输入。
    public static let code = Font.system(.title, design: .monospaced).weight(.semibold)
}

public extension View {
    /// 杂志眉标样式：小字号 + 扩字距 + 次级墨色。
    func tonicEyebrowStyle(color: Color = TonicColor.inkSecondary) -> some View {
        self
            .font(TonicFont.eyebrow)
            .tracking(1.1)
            .textCase(.uppercase)
            .foregroundStyle(color)
    }

    /// 章节大标题样式：紧字距 + 高对比白墨。
    func tonicSectionTitleStyle() -> some View {
        self
            .font(TonicFont.sectionTitle)
            .tracking(-0.3)
            .foregroundStyle(TonicColor.inkPrimary)
    }
}
