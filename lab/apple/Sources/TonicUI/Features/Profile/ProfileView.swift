import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// 「我的」：原生大标题 + 开放式个人身份区 + 听歌数据与热力图。
///
/// 「退出登录」已移入右上角「设置」底部，避免低频危险操作霸占个人主页视觉中心。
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
            VStack(alignment: .leading, spacing: 26) {
                profileHeader
                listeningSection
            }
            .padding(.horizontal, TonicMetrics.pagePadding)
            .padding(.top, 8)
            .padding(.bottom, 24)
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

    // MARK: - 开放式个人身份区

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                avatar

                VStack(alignment: .leading, spacing: 4) {
                    Text(displayName)
                        .font(.title2.weight(.bold))
                        .lineLimit(1)

                    Text(accountSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)
            }

            if !session.isAuthenticated {
                Button {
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
                .fill(
                    LinearGradient(
                        colors: [TonicColor.accent, TonicColor.accent.opacity(0.60)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if session.isAuthenticated {
                Text(avatarInitial)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 72, height: 72)
        .shadow(color: TonicColor.accent.opacity(0.24), radius: 12, y: 6)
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

    // MARK: - 听歌数据与热力图

    private var listeningSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("听歌足迹")
                    .font(TonicFont.sectionTitle)

                Spacer()

                if heatmapPhase == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    Text(heatmapSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !session.isAuthenticated {
                HStack(spacing: 12) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(TonicColor.accent)
                        .frame(width: 34, height: 34)
                        .background(TonicColor.accentSoft, in: Circle())

                    Text("配对设备后，这里会记录你每天的听歌时长与连续收听天数。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(16)
                .background(
                    TonicColor.surface,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
            } else if let heatmap {
                statsGrid(heatmap)

                VStack(alignment: .leading, spacing: 10) {
                    ListeningHeatmapView(heatmap: heatmap)
                    Text("按账户汇总多端时长，播放中实时同步。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .tonicCard()
            } else if case .failed(let message) = heatmapPhase {
                HStack(spacing: 10) {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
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
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(TonicColor.surface)
                    .frame(height: 120)
                    .overlay {
                        ProgressView()
                            .controlSize(.small)
                    }
            }
        }
    }

    private func statsGrid(_ heatmap: ListenHeatmap) -> some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            statTile(title: "累计听歌", value: durationText(heatmap.totalSeconds))
            statTile(title: "今日已听", value: durationText(todaySeconds(heatmap)))
            statTile(title: "连续收听", value: "\(heatmap.streakDays) 天")
            statTile(title: "单日最高", value: durationText(heatmap.peakSeconds))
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

    private func statTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background {
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 12)
                    .padding(.horizontal, 18)
                    .blur(radius: 12)
                    .offset(y: 7)
                    .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(TonicColor.surface)
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.12), Color.white.opacity(0.03), Color.white.opacity(0.16)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    }
            }
        }
    }

    private var heatmapSubtitle: String {
        if !session.isAuthenticated {
            return "未登录"
        }
        if let heatmap {
            let listenedDays = heatmap.items.filter { $0.seconds > 0 }.count
            return "已记录 \(listenedDays) 天"
        }
        if case .failed(_) = heatmapPhase {
            return "加载失败"
        }
        return "同步中…"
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

    // MARK: - 实时刷新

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
