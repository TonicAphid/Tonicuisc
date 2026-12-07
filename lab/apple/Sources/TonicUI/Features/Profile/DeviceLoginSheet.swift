import SwiftUI
import TonicCore
import TonicDesign

/// 设备码登录面板。
///
/// 网页批准是唯一的授权入口：App 这边只负责显示码、等结果。
/// `poll_secret` 永远不上屏（后端也只把它放在请求体里，避免进访问日志）。
struct DeviceLoginSheet: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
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
                .font(TonicFont.sectionTitle)
            Spacer()
            Button("完成") { dismiss() }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }

    @ViewBuilder
    private var content: some View {
        switch session.deviceLogin.phase {
        case .idle, .starting:
            centered {
                ProgressView()
                Text("正在向服务器申请登录码…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case .awaiting(let challenge):
            awaiting(challenge)
        case .authorized:
            centered {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.green)
                Text("已登录").font(TonicFont.sectionTitle)
            }
        case .failed(let message):
            centered {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("重新生成") {
                    session.deviceLogin.begin(deviceName: DeviceName.current)
                }
                .buttonStyle(.borderedProminent)
                .tint(TonicColor.accent)
            }
        }
    }

    private func awaiting(_ challenge: DeviceChallenge) -> some View {
        VStack(spacing: 16) {
            Text("在浏览器里打开登录页，设备码已经帮你填好了；登录后在网页上批准这台设备：")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text(challenge.displayCode)
                .font(TonicFont.code)
                .tracking(3)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius, style: .continuous)
                        .fill(TonicColor.surface)
                )
                .textSelection(.enabled)

            Text("\(session.deviceLogin.remainingSeconds) 秒后失效")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                openURL(challenge.loginURL(baseURL: session.api.baseURL))
            } label: {
                Label("在浏览器中打开登录页", systemImage: "safari")
            }
            .buttonStyle(.borderedProminent)
            .tint(TonicColor.accent)

            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("等待网页批准…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(20)
    }

    private func centered<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 14) {
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
