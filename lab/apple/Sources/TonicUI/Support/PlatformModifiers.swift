import SwiftUI

/// 平台差异统一收在这里。
///
/// 之所以不写 `someView #if os(iOS) .foo() #endif`：`#if` 是语句而不是表达式，
/// 夹在链式调用中间编译器直接报错。包一层函数，调用点就干净了。
extension View {
    /// 一级 Tab 页面使用 iOS 原生大标题，提供清晰的视觉锚点与滚动收起层次。
    func tonicLargeTitle() -> some View {
        #if os(iOS)
        return navigationBarTitleDisplayMode(.large)
        #else
        return self
        #endif
    }

    /// 二级详情页 / 弹层使用紧凑 inline 标题。
    func tonicInlineTitle() -> some View {
        #if os(iOS)
        return navigationBarTitleDisplayMode(.inline)
        #else
        return self
        #endif
    }

    /// 键盘回车键显示成「搜索」。
    func tonicSearchSubmitLabel() -> some View {
        #if os(iOS)
        return submitLabel(.search)
        #else
        return self
        #endif
    }

    /// 输入框不要自动大写、不要自动纠错——歌手名大写一改就搜不到了。
    func tonicPlainInput() -> some View {
        #if os(iOS)
        return textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #else
        return self
        #endif
    }
}
