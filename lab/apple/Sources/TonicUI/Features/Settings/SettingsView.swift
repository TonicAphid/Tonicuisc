import SwiftUI
import TonicCore
import TonicDesign

/// 「设置」：服务器、播放、缓存、设备管理、关于与退出登录。
struct SettingsView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var addressDraft = ""
    @State private var addressError: String?
    @State private var showSignOutAlert = false
    @AppStorage(LyricsDisplayKeys.translationLanguage) private var translationLanguageRaw = LyricTranslationLanguage.simplified.rawValue
    @AppStorage(LyricsDisplayKeys.romanMode) private var romanModeRaw = LyricRomanMode.pinyin.rawValue

    var body: some View {
        Form {
            serverSection
            playbackSection
            lyricsSection
            cacheSection
            if session.isAuthenticated {
                devicesSection
            }
            aboutSection
            if session.isAuthenticated {
                signOutSection
            }
        }
        .formStyle(.grouped)
        .playerBarInset()
        .navigationTitle("设置")
        .tonicInlineTitle()
        .alert("退出登录？", isPresented: $showSignOutAlert) {
            Button("退出登录", role: .destructive) {
                session.signOut()
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后将清空本机登录凭证，重新配对设备即可恢复同步。")
        }
        .task {
            addressDraft = ServerAddress.display(session.api.baseURL)
            if session.isAuthenticated {
                await session.refreshAccount()
            }
            await session.refreshCacheStats()
        }
    }

    // MARK: - 缓存

    private var cacheSection: some View {
        Section {
            Toggle(
                "边听边存",
                isOn: Binding(
                    get: { session.preferences.audioCacheEnabled },
                    set: { session.setCacheEnabled($0) }
                )
            )

            if session.preferences.audioCacheEnabled {
                Picker(
                    "上限",
                    selection: Binding(
                        get: { session.preferences.audioCacheLimitMB },
                        set: { session.setCacheLimit($0) }
                    )
                ) {
                    ForEach(Preferences.cacheLimitChoices, id: \.self) { size in
                        Text("\(size) MB").tag(size)
                    }
                }
            }

            HStack {
                Text("已缓存")
                Spacer()
                Text(session.cacheStatsText)
                    .foregroundStyle(.secondary)
            }

            Button("清除缓存", role: .destructive) {
                session.clearCache()
            }
        } header: {
            Text("缓存")
        } footer: {
            Text("播放仍是边下边听：本机存一份（断网也能听），同时让服务端也存一份，下次任何设备点开都能直接走服务端缓存。")
                .font(.caption)
        }
    }

    // MARK: - 服务器

    private var serverSection: some View {
        Section {
            HStack {
                TextField("http://192.168.1.10:8000", text: $addressDraft)
                    .tonicPlainInput()
                    .onSubmit { applyAddress() }
                Button("应用") { applyAddress() }
                    .tonicSecondaryButton()
                    .controlSize(.small)
            }

            if let addressError {
                Text(addressError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("测试连接") {
                    Task { await session.refreshServerStatus() }
                }
                .buttonStyle(.plain)
                .font(.caption)
            }
        } header: {
            Text("服务器")
        } footer: {
            Text("指向你自己运行的 Tonicuisc 服务端。手机调试时填电脑的局域网 IP，别用 127.0.0.1。")
                .font(.caption)
        }
    }

    // MARK: - 播放

    private var playbackSection: some View {
        Section {
            Picker(
                "播放模式",
                selection: Binding(
                    get: { session.player.mode },
                    set: { session.setPlaybackMode($0) }
                )
            ) {
                ForEach(PlaybackMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            }

            Toggle(
                "忽略系统「减弱动态效果」",
                isOn: Binding(
                    get: { session.preferences.ignoreSystemReduceMotion },
                    set: { session.setIgnoreSystemReduceMotion($0) }
                )
            )
        } header: {
            Text("播放")
        } footer: {
            Text("歌词的逐行波浪、卡拉OK 扫光、远景模糊和封面呼吸都靠动效实现；系统开着「减弱动态效果」时这些会被系统级关掉，勾上这一项就按 App 自己的设置走（默认勾选）。")
                .font(.caption)
        }
    }

    // MARK: - 歌词

    private var lyricsSection: some View {
        Section {
            Picker("翻译", selection: $translationLanguageRaw) {
                ForEach(LyricTranslationLanguage.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }

            Picker("拼音", selection: $romanModeRaw) {
                ForEach(LyricRomanMode.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
        } header: {
            Text("歌词")
        } footer: {
            Text("「翻译」控制外语歌译文显示为简体或繁体中文；「拼音」选择「繁体中文」后，会在歌词正下方以副行展示繁体版本。")
                .font(.caption)
        }
    }

    // MARK: - 设备

    private var devicesSection: some View {
        Section("设备") {
            if session.devices.isEmpty {
                Text("没有其它设备")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(session.devices) { device in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.displayName)
                                .font(.callout)
                            Text(deviceDetail(device))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if device.current {
                            Text("本机")
                                .font(.caption2)
                                .foregroundStyle(TonicColor.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(TonicColor.accentSoft, in: Capsule())
                        } else {
                            Button("吊销", role: .destructive) {
                                Task { await session.revoke(device) }
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("版本", value: "\(AppInfo.version) (\(AppInfo.build))")
            LabeledContent("平台", value: Platform.current.rawValue)
            LabeledContent("服务器", value: ServerAddress.display(session.api.baseURL))
        }
    }

    // MARK: - 退出登录

    private var signOutSection: some View {
        Section {
            Button(role: .destructive) {
                showSignOutAlert = true
            } label: {
                Text("退出登录")
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    // MARK: - 辅助

    private func applyAddress() {
        if session.applyServerAddress(addressDraft) {
            addressError = nil
            addressDraft = ServerAddress.display(session.api.baseURL)
        } else {
            addressError = "地址格式不对，示例：192.168.1.10:8000"
        }
    }

    private func deviceDetail(_ device: DeviceInfo) -> String {
        var parts: [String] = []
        if device.blocked {
            parts.append("未绑定账户")
        }
        if let last = device.lastSeen {
            parts.append("最近活跃 " + last.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var statusColor: Color {
        switch session.serverStatus {
        case .online: return .green
        case .checking: return .orange
        case .unknown: return .gray
        case .offline: return .red
        }
    }

    private var statusText: String {
        switch session.serverStatus {
        case .online: return "已连接"
        case .checking: return "连接中…"
        case .unknown: return "未检测"
        case .offline(let message): return message
        }
    }
}
