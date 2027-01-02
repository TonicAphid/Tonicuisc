import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// 「我的」：极简身份栏 + 2×2 `TonicMetricTile` 统计矩阵 + 听歌热力图。
struct ProfileView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.scenePhase) private var scenePhase

    @State private var showLogin = false
    @State private var heatmap: ListenHeatmap?
    @State private var heatmapPhase: Phase = .idle
    @State private var pollTask: Task<Void, Never>?

    private enum ProfileRoute: Hashable {
        case settings
    }

    private enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TonicMetrics.sectionSpacing) {
                profileHeader
                listeningSection
            }
            .padding(.horizontal, TonicMetrics.pagePadding)
            .padding(.top, 10)
            .padding(.bottom, 28)
            .tonicReadableWidth()
        }
        .refreshable { await reload() }
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle(AppSection.profile.title)
        .tonicLargeTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: ProfileRoute.settings) {
                    Image(systemName: "gearshape")
                        .fontWeight(.medium)
                }
                .accessibilityLabel("设置")
            }
        }
        .navigationDestination(for: ProfileRoute.self) { route in
            switch route {
            case .settings:
                SettingsView()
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
                Task { await loadHeatmap(silent: true) }
            } else {
                stopHeatmapPolling()
            }
        }
    }

    // MARK: - 身份栏

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                avatar

                VStack(alignment: .leading, spacing: 4) {
                    Text(session.isAuthenticated ? "MEMBER" : "GUEST")
                        .tonicEyebrowStyle(color: session.isAuthenticated ? TonicColor.accent : TonicColor.inkTertiary)

                    Text(displayName)
                        .font(.system(size: 24, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(TonicColor.inkPrimary)
                        .lineLimit(1)

                    Text(accountSubtitle)
                        .font(TonicFont.caption)
                        .foregroundStyle(TonicColor.inkSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }

            if !session.isAuthenticated {
                Button {
                    TonicHaptics.tap()
                    session.deviceLogin.begin(deviceName: DeviceName.current)
                    showLogin = true
                } label: {
                    Label("设备码登录", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .tonicPrimaryButton()
                .controlSize(.large)
            }
        }
    }

    private var avatar: some View {
        ZStack {
            Circle()
                .fill(TonicColor.elevatedSurface)
                .overlay {
                    Circle().strokeBorder(
                        session.isAuthenticated ? TonicColor.accent.opacity(0.45) : TonicColor.hairline,
                        lineWidth: 1
                    )
                }

            if session.isAuthenticated {
                Text(avatarInitial)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(TonicColor.accent)
            } else {
                Image(systemName: "person")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(TonicColor.inkSecondary)
            }
        }
        .frame(width: 68, height: 68)
    }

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
            let device = session.account?.deviceName ?? DeviceName.current
            if let created = session.account?.createdAt {
                return "\(device) · 加入于 \(created.formatted(date: .abbreviated, time: .omitted))"
            }
            return device
        }
        return "配对设备后同步喜欢、歌单与听歌热力图"
    }

    // MARK: - 听歌足迹

    private var listeningSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            TonicSectionHeader(eyebrow: "ACTIVITY", title: "听歌足迹") {
                if heatmapPhase == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    Text(heatmapSubtitle)
                        .font(TonicFont.mono)
                        .foregroundStyle(TonicColor.inkTertiary)
                }
            }

            if !session.isAuthenticated {
                HStack(spacing: 12) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(TonicColor.accent)
                        .frame(width: 34, height: 34)

                    Text("配对设备后，这里会记录你每天的听歌时长与连续收听天数。")
                        .font(TonicFont.subtitle)
                        .foregroundStyle(TonicColor.inkSecondary)
                    Spacer(minLength: 0)
                }
                .tonicCard(padding: 16)
            } else if let heatmap {
                statsGrid(heatmap)

                VStack(alignment: .leading, spacing: 12) {
                    ListeningHeatmapView(heatmap: heatmap)
                    Text("按账户汇总多端时长，播放中实时同步。")
                        .font(TonicFont.caption)
                        .foregroundStyle(TonicColor.inkTertiary)
                }
                .tonicCard()
            } else if case .failed(let message) = heatmapPhase {
                HStack(spacing: 10) {
                    Text(message)
                        .font(TonicFont.subtitle)
                        .foregroundStyle(TonicColor.inkSecondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("重试") {
                        Task { await loadHeatmap() }
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TonicColor.accent)
                }
                .tonicCard()
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 110)
                    .tonicCard()
            }
        }
    }

    private func statsGrid(_ heatmap: ListenHeatmap) -> some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            TonicMetricTile(label: "累计听歌", value: durationText(heatmap.totalSeconds))
            TonicMetricTile(label: "今日已听", value: durationText(todaySeconds(heatmap)))
            TonicMetricTile(label: "连续收听", value: "\(heatmap.streakDays) 天", accentValue: heatmap.streakDays > 0)
            TonicMetricTile(label: "单日最高", value: durationText(heatmap.peakSeconds))
        }
    }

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

    private var heatmapSubtitle: String {
        if !session.isAuthenticated { return "OFFLINE" }
        if let heatmap {
            let listenedDays = heatmap.items.filter { $0.seconds > 0 }.count
            return "\(listenedDays) DAYS"
        }
        if case .failed(_) = heatmapPhase { return "ERROR" }
        return "SYNCING"
    }

    private func durationText(_ seconds: Int) -> String {
        guard seconds > 0 else { return "0 分钟" }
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

    private func startHeatmapPolling() {
        guard pollTask == nil else { return }

        pollTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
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
