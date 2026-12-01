import SwiftUI
import TonicDesign

/// 空状态 / 错误状态的统一外观。
struct StateHintView: View {
    let symbol: String
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)

            Text(title)
                .font(TonicFont.sectionTitle)
                .multilineTextAlignment(.center)

            if let message, !message.isEmpty {
                Text(message)
                    .font(TonicFont.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(TonicColor.accent)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(TonicMetrics.pagePadding)
    }
}

/// 首屏加载：三条骨架，比一个居中的 spinner 更像「马上就有内容」。
struct LoadingRowsView: View {
    var count = 3

    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: TonicMetrics.rowSpacing) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(TonicColor.subtleSurface)
                        .frame(width: TonicMetrics.coverSize, height: TonicMetrics.coverSize)
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(TonicColor.subtleSurface)
                            .frame(height: 11)
                            .frame(maxWidth: 220)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(TonicColor.subtleSurface)
                            .frame(height: 9)
                            .frame(maxWidth: 140)
                    }
                    Spacer()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(TonicMetrics.pagePadding)
        .redacted(reason: .placeholder)
    }
}
