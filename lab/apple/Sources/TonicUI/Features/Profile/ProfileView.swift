import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// 「我的」：只放账号与听歌数据。
///
/// 服务器、播放模式、设备、关于全部挪到「设置」（右上角齿轮进入）；
/// 这里下方放听歌热力图，让「我的」更像个人主页而不是设置集合。
struct ProfileView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.scenePhase) private var scenePhase

    @State private var showLogin = false
    @State private var heatmap: ListenHeatmap?
    @State private var heatmapPhase: Phase = .idle
    /// 播放中每 10 秒静默刷一次热力图，播放端每 20 秒会上报一次，看着就接近实时。
    @State private var pollTask: Task<Void, Never>?

    private enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                accountCard
                listeningCard
            }
            .padding(TonicMetrics.pagePadding)
            .tonicReadableWidth()
        }
        .refreshable { await reload() }
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle(AppSection.profile.title)
        .tonicInlineTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("设置")
            }
        }
        .sheet(isPresented: $showLogin) {
            DeviceLoginSheet()
        }
        .task { await reload() }
        .onAppear { startHeatmapPolling() }
        .onDisappear { stopHeatmapPolling() }
        .onChange(of: session.isAuthenticated) { _, isAuthenticated in
            if isAuthenticated {
                Task { await loadHeatmap() }
            } else {
                heatmap = nil
                heatmapPhase = .idle
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                startHeatmapPolling()
                // 从后台回来先补一次，别等下一轮 20 秒
                Task { await loadHeatmap(silent: true) }
            } else {
                stopHeatmapPolling()
            }
        }
    }

    // MARK: - 账号

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                avatar

                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    Text(accountSubtitle)
                        .font(TonicFont.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }

            Divider().opacity(0.4)

            if session.isAuthenticated {
                HStack(spacing: 8) {
                    infoPill(symbol: "iphone", text: session.account?.deviceName ?? DeviceName.current)
                    if let created = session.account?.createdAt {
                        infoPill(symbol: "calendar", text: "加入于 " + created.formatted(date: .abbreviated, time: .omitted))
                    }
                    Spacer(minLength: 0)
                }

                Button(role: .destructive) {
                    session.signOut()
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                Text("配对设备后，「我喜欢」「收藏」和播放历史都会同步到你的账户。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Button {
                    session.deviceLogin.begin(deviceName: DeviceName.current)
                    showLogin = true
                } label: {
                    Label("设备码登录", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(TonicColor.accent)
            }
        }
        .tonicCard()
    }

    private var avatar: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [TonicColor.accent, TonicColor.accent.opacity(0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if session.isAuthenticated {
                Text(avatarInitial)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: 25))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 62, height: 62)
    }

    /// 已登录但账户没填用户名时，别显示成「未登录」。
    private var displayName: String {
        guard session.isAuthenticated else { return "未登录" }
        let name = session.account?.displayName ?? ""
        return name.isEmpty || name == "未登录" ? "Tonicuisc 用户" : name
    }

    private var avatarInitial: String {
        guard let first = displayName.first else { return "T" }
        return String(first).uppercased()
    }

    private var accountSubtitle: String {
        if session.isAuthenticated {
            return "已同步喜欢、收藏和播放历史"
        }
        return "登录后同步喜欢、收藏和播放历史"
    }

    private func infoPill(symbol: String, text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(TonicColor.subtleSurface, in: Capsule())
    }

    // MARK: - 听歌热力图

    private var listeningCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("听歌热力图")
                        .font(TonicFont.sectionTitle)
                    Text(heatmapSubtitle)
                        .font(TonicFont.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if heatmapPhase == .loading {
                    ProgressView().controlSize(.small)
                }
            }

            if !session.isAuthenticated {
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("配对设备后，这里会显示你每天的听歌时长。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    TonicColor.subtleSurface,
                    in: RoundedRectangle(cornerRadius: TonicMetrics.smallRadius, style: .continuous)
                )
            } else if let heatmap {
                statsRow(heatmap)
                ListeningHeatmapView(heatmap: heatmap)
                Text("累计按账户统计，包含其他已登录客户端；播放中约每 20 秒同步一次。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else if case .failed(let message) = heatmapPhase {
                HStack(spacing: 10) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("重试") {
                        Task { await loadHeatmap() }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(TonicColor.accent)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    TonicColor.subtleSurface,
                    in: RoundedRectangle(cornerRadius: TonicMetrics.smallRadius, style: .continuous)
                )
            } else {
                RoundedRectangle(cornerRadius: TonicMetrics.smallRadius, style: .continuous)
                    .fill(TonicColor.subtleSurface)
                    .frame(height: 96)
                    .overlay {
                        ProgressView()
                            .controlSize(.small)
                    }
            }
        }
        .tonicCard()
    }

    private func statsRow(_ heatmap: ListenHeatmap) -> some View {
        HStack(spacing: 6) {
            statTile(title: "总时长", value: durationText(heatmap.totalSeconds))
            statTile(title: "今天", value: durationText(todaySeconds(heatmap)))
            statTile(title: "连续", value: "\(heatmap.streakDays) 天")
            statTile(title: "单日最多", value: durationText(heatmap.peakSeconds))
        }
    }

    /// 今天已经听了多久：用本机日期去对服务端的 `yyyyMMdd`。
    private func todaySeconds(_ heatmap: ListenHeatmap) -> Int {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let key = String(
            format: "%04d%02d%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0
        )
        return heatmap.items.first { $0.date == key }?.seconds ?? 0
    }

    private func statTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            TonicColor.subtleSurface,
            in: RoundedRectangle(cornerRadius: TonicMetrics.smallRadius, style: .continuous)
        )
    }

    private var heatmapSubtitle: String {
        if !session.isAuthenticated {
            return "登录后开始记录"
        }
        if let heatmap {
            let listenedDays = heatmap.items.filter { $0.seconds > 0 }.count
            return "\(listenedDays) 天有记录 · 单日最多 \(durationText(heatmap.peakSeconds))"
        }
        if case .failed(_) = heatmapPhase {
            return "加载失败"
        }
        return "正在加载…"
    }

    private func durationText(_ seconds: Int) -> String {
        guard seconds > 0 else { return "0" }
        if seconds >= 3600 {
            let hours = Double(seconds) / 3600
            return hours >= 10
                ? String(format: "%.0f 小时", hours)
                : String(format: "%.1f 小时", hours)
        }
        return "\(max(1, seconds / 60)) 分钟"
    }

    // MARK: - 数据

    private func reload() async {
        guard session.isAuthenticated else {
            heatmap = nil
            heatmapPhase = .idle
            return
        }
        await session.refreshAccount()
        await loadHeatmap()
    }

    /// `silent` 用于轮询：不闪加载态、失败也不把已有数据换成错误页。
    private func loadHeatmap(silent: Bool = false) async {
        guard session.isAuthenticated else {
            heatmap = nil
            heatmapPhase = .idle
            return
        }

        if !silent || heatmap == nil {
            heatmapPhase = .loading
        }

        do {
            heatmap = try await session.api.listenHeatmap(days: 200)
            heatmapPhase = .loaded
        } catch let error as APIError where error == .cancelled {
            heatmapPhase = heatmap == nil ? .idle : .loaded
        } catch {
            if heatmap == nil || !silent {
                heatmapPhase = .failed(error.localizedDescription)
            }
            Log.ui.error("热力图加载失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - 实时刷新

    private func startHeatmapPolling() {
        guard pollTask == nil else { return }

        pollTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                // 只有正在播时才轮询，暂停时数据不会变
                guard session.isAuthenticated, session.player.isPlaying else { continue }
                await loadHeatmap(silent: true)
            }
        }
    }

    private func stopHeatmapPolling() {
        pollTask?.cancel()
        pollTask = nil
    }
}
