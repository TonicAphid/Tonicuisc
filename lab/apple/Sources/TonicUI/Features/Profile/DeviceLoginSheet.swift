import SwiftUI
import TonicCore
import TonicDesign

/// 设备码登录面板。
struct DeviceLoginSheet: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            header
            TonicHairline()
            content
        }
        .frame(minWidth: 360, minHeight: 380)
        .background(TonicColor.canvas)
        .onDisappear { session.deviceLogin.cancel() }
        .onChange(of: session.deviceLogin.phase) { _, phase in
            if case .authorized(let credentials) = phase {
                session.adopt(credentials)
                dismiss()
            }
        }
    }

    private var header: some View {
        HStack {
            Text("设备码登录")
                .tonicSectionTitleStyle()
            Spacer()
            Button("完成") { dismiss() }
                .buttonStyle(.plain)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(TonicColor.inkSecondary)
        }
        .padding(.horizontal, TonicMetrics.pagePadding)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private var content: some View {
        switch session.deviceLogin.phase {
        case .idle, .starting:
            centered {
                ProgressView()
                Text("正在向服务器申请登录码…")
                    .font(TonicFont.subtitle)
                    .foregroundStyle(TonicColor.inkSecondary)
            }
        case .awaiting(let challenge):
            awaiting(challenge)
        case .authorized:
            centered {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(TonicColor.accent)
                Text("已登录").tonicSectionTitleStyle()
            }
        case .failed(let message):
            centered {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(TonicColor.accent)
                Text(message)
                    .font(TonicFont.subtitle)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(TonicColor.inkSecondary)
                Button("重新生成") {
                    session.deviceLogin.begin(deviceName: DeviceName.current)
                }
                .tonicPrimaryButton()
            }
        }
    }

    private func awaiting(_ challenge: DeviceChallenge) -> some View {
        VStack(spacing: 18) {
            Text("在浏览器里打开登录页并批准这台设备：")
                .font(TonicFont.subtitle)
                .foregroundStyle(TonicColor.inkSecondary)
                .multilineTextAlignment(.center)

            Text(challenge.displayCode)
                .font(TonicFont.code)
                .tracking(4)
                .foregroundStyle(TonicColor.accent)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .tonicCard(padding: 0, cornerRadius: TonicMetrics.cornerRadius)
                .textSelection(.enabled)

            Text("\(session.deviceLogin.remainingSeconds) 秒后失效")
                .font(TonicFont.mono)
                .foregroundStyle(TonicColor.inkTertiary)

            Button {
                openURL(challenge.loginURL(baseURL: session.api.baseURL))
            } label: {
                Label("在浏览器中打开登录页", systemImage: "safari")
            }
            .tonicPrimaryButton()

            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("等待网页批准…")
                    .font(TonicFont.caption)
                    .foregroundStyle(TonicColor.inkSecondary)
            }

            Spacer(minLength: 0)
        }
        .padding(24)
    }

    private func centered<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 14) {
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
