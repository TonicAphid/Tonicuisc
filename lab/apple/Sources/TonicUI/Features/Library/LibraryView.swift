import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// 「列表」页：上面三个方块（我喜欢 / 收藏 / 历史播放），下面是我创建的歌单。
///
/// 方块点进去是完整的歌曲列表；歌单来自 `/api/playlists`，按最近更新排序。
struct LibraryView: View {
    @Environment(AppSession.self) private var session

    /// 未登录时跳去「我的」。
    var onRequestLogin: () -> Void = {}

    @State private var playlists: [Playlist] = []
    @State private var playlistsPhase: Phase = .idle
    @State private var activeSheet: Sheet?

    private enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    /// 列表页能弹的面板。用一个枚举管：同一个视图上别挂两个 `.sheet`。
    private enum Sheet: String, Identifiable, Equatable {
        case createPlaylist
        case importPlaylist

        var id: String { rawValue }
    }

    /// 手写 init：`@State` 是 private 的，自动生成的逐成员初始化器会跟着变成 private，
    /// 跨文件就调不到了。
    init(onRequestLogin: @escaping () -> Void = {}) {
        self.onRequestLogin = onRequestLogin
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                tiles
                playlistsSection
            }
            .padding(.horizontal, TonicMetrics.pagePadding)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .tonicReadableWidth()
        }
        .refreshable { await refresh() }
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle(AppSection.library.title)
        .tonicInlineTitle()
        .task { await refresh() }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .createPlaylist:
                CreatePlaylistSheet { playlist in
                    playlists.insert(playlist, at: 0)
                    playlistsPhase = .loaded
                }
            case .importPlaylist:
                ImportPlaylistSheet()
            }
        }
        // 导入是后台任务：面板关掉时它可能刚跑完，回来重新拉一遍歌单列表
        .onChange(of: activeSheet) { _, sheet in
            if sheet == nil {
                Task { await loadPlaylists() }
            }
        }
        .onChange(of: session.isAuthenticated) { _, isAuthenticated in
            if isAuthenticated {
                Task { await loadPlaylists() }
            } else {
                playlists = []
                playlistsPhase = .idle
            }
        }
    }

    // MARK: - 三个方块

    private var tiles: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
            spacing: 12
        ) {
            ForEach(LibraryKind.allCases) { kind in
                NavigationLink {
                    LibraryKindView(kind: kind, onRequestLogin: onRequestLogin)
                } label: {
                    LibraryTile(
                        kind: kind,
                        count: session.library.summary.counts.count(for: kind),
                        isAuthenticated: session.isAuthenticated
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 600, alignment: .leading)
    }

    // MARK: - 我的歌单

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("我的歌单")
                    .font(TonicFont.sectionTitle)

                if playlistsPhase == .loading {
                    ProgressView().controlSize(.small)
                }

                Spacer()

                if !playlists.isEmpty {
                    Text("\(playlists.count) 个")
                        .font(TonicFont.caption)
                        .foregroundStyle(.secondary)
                }

                if session.isAuthenticated {
                    Button {
                        activeSheet = .importPlaylist
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(TonicColor.accent)
                    .accessibilityLabel("导入歌单")
                    .help("从 QQ 音乐导入歌单")

                    Button {
                        activeSheet = .createPlaylist
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(TonicColor.accent)
                    .accessibilityLabel("新建歌单")
                }
            }

            playlistsContent
        }
    }

    @ViewBuilder
    private var playlistsContent: some View {
        if !session.isAuthenticated {
            compactHint(
                symbol: "lock",
                title: "登录后显示你创建的歌单",
                message: "歌单按账户存在服务端，配对设备后才能同步。",
                actionTitle: "去登录",
                action: onRequestLogin
            )
        } else {
            switch playlistsPhase {
            case .idle, .loading:
                if playlists.isEmpty {
                    LoadingRowsView(count: 2)
                } else {
                    playlistRows
                }
            case .failed(let message):
                compactHint(
                    symbol: "wifi.exclamationmark",
                    title: "歌单加载失败",
                    message: message,
                    actionTitle: "重试"
                ) {
                    Task { await loadPlaylists() }
                }
            case .loaded:
                if playlists.isEmpty {
                    compactHint(
                        symbol: "music.note.list",
                        title: "还没有创建歌单",
                        message: "点右上角的「+」建一个；也可以点旁边的下载图标，从 QQ 音乐导入一张公开歌单。"
                    )
                } else {
                    playlistRows
                }
            }
        }
    }

    private var playlistRows: some View {
        LazyVStack(spacing: 0) {
            ForEach(playlists) { playlist in
                NavigationLink {
                    PlaylistDetailView(playlist: playlist)
                } label: {
                    playlistRow(playlist)
                }
                .buttonStyle(.plain)

                Divider()
                    .opacity(0.3)
                    .padding(.leading, 58)
            }
        }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [TonicColor.accent, TonicColor.accent.opacity(0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 46, height: 46)
                .overlay {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.displayName)
                    .font(TonicFont.trackTitle)
                    .lineLimit(1)
                Text(playlistSubtitle(playlist))
                    .font(TonicFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    private func playlistSubtitle(_ playlist: Playlist) -> String {
        "\(playlist.count) 首 · \(playlist.isPublic ? "公开" : "私密")"
    }

    // MARK: - 空 / 错误提示

    private func compactHint(
        symbol: String,
        title: String,
        message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .light))
                .foregroundStyle(.tertiary)
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(TonicColor.accent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            TonicColor.subtleSurface,
            in: RoundedRectangle(cornerRadius: TonicMetrics.smallRadius, style: .continuous)
        )
    }

    // MARK: - 数据

    private func refresh() async {
        guard session.isAuthenticated else {
            playlists = []
            playlistsPhase = .idle
            return
        }
        await session.library.refreshAll()
        await loadPlaylists()
    }

    private func loadPlaylists() async {
        guard session.isAuthenticated else {
            playlists = []
            playlistsPhase = .idle
            return
        }

        if playlists.isEmpty {
            playlistsPhase = .loading
        }

        do {
            playlists = try await session.api.myPlaylists()
            playlistsPhase = .loaded
        } catch let error as APIError where error == .cancelled {
            playlistsPhase = .idle
        } catch {
            if playlists.isEmpty {
                playlistsPhase = .failed(error.localizedDescription)
            } else {
                playlistsPhase = .loaded
            }
            Log.library.error("歌单加载失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - 方块

private struct LibraryTile: View {
    let kind: LibraryKind
    let count: Int
    let isAuthenticated: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(TonicColor.surface)
            .aspectRatio(1, contentMode: .fit)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 34, height: 34)
                        .background(tint.opacity(0.14), in: Circle())

                    Spacer(minLength: 0)

                    Text(kind.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Text(isAuthenticated ? "\(count) 首" : "未登录")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(TonicColor.separator.opacity(0.5), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var tint: Color {
        switch kind {
        case .like: return TonicColor.like
        case .favorite: return .orange
        case .history: return TonicColor.accent
        }
    }
}

// MARK: - 新建歌单

/// 只填名字，默认私密；建好后直接插进列表，不用再等一次刷新。
private struct CreatePlaylistSheet: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var onCreated: (Playlist) -> Void

    @State private var name = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("歌单名称") {
                    TextField("例如：深夜循环", text: $name)
                        .tonicPlainInput()
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("新建歌单")
            .tonicInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("创建") {
                            Task { await create() }
                        }
                        .disabled(trimmedName.isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
        .frame(minWidth: 320, minHeight: 190)
    }

    private func create() async {
        guard !trimmedName.isEmpty, !isSaving else { return }
        isSaving = true
        errorMessage = nil

        do {
            let playlist = try await session.api.createPlaylist(name: trimmedName)
            isSaving = false
            onCreated(playlist)
            dismiss()
        } catch let error as APIError where error == .cancelled {
            isSaving = false
        } catch {
            isSaving = false
            errorMessage = "创建失败：\(error.localizedDescription)"
            Log.library.error("新建歌单失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
