import SwiftUI
import TonicDesign

/// 极简编辑风空态 / 错误态提示。
struct StateHintView: View {
    let symbol: String
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 32, weight: .ultraLight))
                .foregroundStyle(TonicColor.inkTertiary)
                .padding(.bottom, 2)

            Text(title)
                .font(TonicFont.sectionTitle)
                .tracking(-0.2)
                .foregroundStyle(TonicColor.inkPrimary)
                .multilineTextAlignment(.center)

            if let message, !message.isEmpty {
                Text(message)
                    .font(TonicFont.subtitle)
                    .foregroundStyle(TonicColor.inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .tonicPrimaryButton()
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(TonicMetrics.pagePadding)
    }
}

/// 极简骨架占位行。
struct LoadingRowsView: View {
    var count = 5

    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<count, id: \.self) { index in
                HStack(spacing: TonicMetrics.rowSpacing) {
                    RoundedRectangle(
                        cornerRadius: TonicMetrics.coverRadius(for: TonicMetrics.coverSize),
                        style: .continuous
                    )
                    .fill(TonicColor.surface)
                    .frame(width: TonicMetrics.coverSize, height: TonicMetrics.coverSize)

                    VStack(alignment: .leading, spacing: 7) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(TonicColor.surface)
                            .frame(height: 11)
                            .frame(maxWidth: index.isMultiple(of: 2) ? 210 : 170)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(TonicColor.surface.opacity(0.75))
                            .frame(height: 9)
                            .frame(maxWidth: 120)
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
