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
    /// 点「删除」后先弹确认，别让一滑手把歌单删了。
    @State private var pendingDelete: Playlist?
    /// 点方块后要 push 的列表类型。方块在 List 行里，不能用 NavigationLink，
    /// 否则 List 会把整行当成一个链接（三角号 + 点一个同时开三个）。
    @State private var selectedKind: LibraryKind?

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
        // 歌单行要在 List 里才吃得到系统的左滑操作，所以整页换成 List；
        // 方块和标题各占一行，行间距/分隔线自己控制，观感和原来的 ScrollView 一致。
        List {
            tiles
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            playlistsHeader
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.top, 2)
                .padding(.bottom, 4)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            playlistsContent
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // 宽屏上别把行拉到整窗宽：和别的页面共用同一套可读宽度
        .frame(maxWidth: TonicMetrics.maxContentWidth)
        .frame(maxWidth: .infinity)
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle(AppSection.library.title)
        .tonicInlineTitle()
        .navigationDestination(item: $selectedKind) { kind in
            LibraryKindView(kind: kind, onRequestLogin: onRequestLogin)
        }
        .task { await refresh() }
        .refreshable { await refresh() }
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
        .alert("删除歌单？", isPresented: deleteConfirmation, presenting: pendingDelete) { playlist in
            Button("删除", role: .destructive) {
                Task { await delete(playlist) }
            }
            Button("取消", role: .cancel) {}
        } message: { playlist in
            Text("「\(playlist.displayName)」里的 \(playlist.count) 首歌会一起删掉，不能恢复。")
        }
    }

    // MARK: - 三个方块

    private var tiles: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
            spacing: 12
        ) {
            ForEach(LibraryKind.allCases) { kind in
                // 这里不能用 NavigationLink：List 会把「一行里的 NavigationLink」当成
                // 整行可点，还会加一个三角号，点任意一个方块会同时触发三个链接。
                // 改成 Button + navigationDestination(item:)，三个方块各点各的。
                Button {
                    selectedKind = kind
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

    private var playlistsHeader: some View {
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
            .listRowInsets(hintInsets)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
            switch playlistsPhase {
            case .idle, .loading:
                if playlists.isEmpty {
                    LoadingRowsView(count: 2)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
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
                .listRowInsets(hintInsets)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            case .loaded:
                if playlists.isEmpty {
                    compactHint(
                        symbol: "music.note.list",
                        title: "还没有创建歌单",
                        message: "点右上角的「+」建一个；也可以点旁边的下载图标，从 QQ 音乐导入一张公开歌单。"
                    )
                    .listRowInsets(hintInsets)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    playlistRows
                }
            }
        }
    }

    /// 置顶的排在前面（最近置顶的最前），其余保持服务端「最近更新」的顺序。
    private var orderedPlaylists: [Playlist] {
        let pinned = session.preferences.pinnedPlaylistIDs
        guard !pinned.isEmpty else { return playlists }

        var pinRank: [String: Int] = [:]
        for (index, id) in pinned.enumerated() where pinRank[id] == nil {
            pinRank[id] = index
        }
        var serverRank: [String: Int] = [:]
        for (index, playlist) in playlists.enumerated() where serverRank[playlist.id] == nil {
            serverRank[playlist.id] = index
        }

        return playlists.sorted { lhs, rhs in
            switch (pinRank[lhs.id], pinRank[rhs.id]) {
            case let (left?, right?):
                return left < right
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return (serverRank[lhs.id] ?? 0) < (serverRank[rhs.id] ?? 0)
            }
        }
    }

    private var playlistRows: some View {
        ForEach(orderedPlaylists) { playlist in
            NavigationLink {
                PlaylistDetailView(playlist: playlist) {
                    Task { await loadPlaylists() }
                }
            } label: {
                playlistRow(playlist)
            }
            .listRowInsets(EdgeInsets(
                top: 0,
                leading: TonicMetrics.pagePadding,
                bottom: 0,
                trailing: TonicMetrics.pagePadding
            ))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    pendingDelete = playlist
                } label: {
                    Label("删除", systemImage: "trash")
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        session.togglePinnedPlaylist(playlist.id)
                    }
                } label: {
                    Label(
                        session.isPlaylistPinned(playlist.id) ? "取消置顶" : "置顶",
                        systemImage: session.isPlaylistPinned(playlist.id) ? "pin.slash.fill" : "pin.fill"
                    )
                }
                .tint(.orange)
            }
        }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                playlistArtwork(playlist)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(playlist.displayName)
                            .font(TonicFont.trackTitle)
                            .lineLimit(1)

                        if session.isPlaylistPinned(playlist.id) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.orange)
                        }
                    }

                    Text(playlistSubtitle(playlist))
                        .font(TonicFont.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)
            }
            .padding(.vertical, 7)

            Divider()
                .opacity(0.3)
                .padding(.leading, 58)
        }
        .contentShape(Rectangle())
    }

    /// 封面用第一首歌的图；空歌单 / 旧服务端没有封面字段时退回原来的渐变占位。
    @ViewBuilder
    private func playlistArtwork(_ playlist: Playlist) -> some View {
        if let cover = playlist.coverURL {
            AsyncCover(url: cover, size: 46)
        } else {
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
        }
    }

    private func playlistSubtitle(_ playlist: Playlist) -> String {
        "\(playlist.count) 首 · \(playlist.isPublic ? "公开" : "私密")"
    }

    private var hintInsets: EdgeInsets {
        EdgeInsets(
            top: 0,
            leading: TonicMetrics.pagePadding,
            bottom: 4,
            trailing: TonicMetrics.pagePadding
        )
    }

    private var deleteConfirmation: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }

    private func delete(_ playlist: Playlist) async {
        do {
            try await session.api.deletePlaylist(id: playlist.id)
            withAnimation(.easeInOut(duration: 0.2)) {
                playlists.removeAll { $0.id == playlist.id }
            }
            playlistsPhase = .loaded
            // 置顶记录跟着一起清掉，避免 Preferences 里越攒越多
            if session.isPlaylistPinned(playlist.id) {
                session.togglePinnedPlaylist(playlist.id)
            }
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            session.reportError("删除歌单失败：\(error.localizedDescription)")
        }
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
