import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// 「列表」页：原生大标题 + 紧凑三入口（我喜欢 / 收藏 / 历史播放）+ 我的歌单。
struct LibraryView: View {
    @Environment(AppSession.self) private var session

    /// 未登录时跳去「我的」。
    var onRequestLogin: () -> Void = {}
    /// 点按顶部三张入口卡片时压入所属导航栈（避免在单个 List 行内放多个 NavigationLink 出现多余箭头和一次推三页）。
    var onOpenKind: (LibraryKind) -> Void = { _ in }

    @State private var playlists: [Playlist] = []
    @State private var playlistsPhase: Phase = .idle
    @State private var activeSheet: Sheet?
    @State private var pendingDelete: Playlist?

    private enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private enum Sheet: String, Identifiable, Equatable {
        case createPlaylist
        case importPlaylist

        var id: String { rawValue }
    }

    @State private var cachedSongCount = 0
    @State private var showCachedSongs = false

    init(
        onRequestLogin: @escaping () -> Void = {},
        onOpenKind: @escaping (LibraryKind) -> Void = { _ in }
    ) {
        self.onRequestLogin = onRequestLogin
        self.onOpenKind = onOpenKind
    }

    var body: some View {
        List {
            tiles
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            offlineCacheCard
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.bottom, 14)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            playlistsHeader
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            playlistsContent
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: TonicMetrics.maxContentWidth)
        .frame(maxWidth: .infinity)
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle(AppSection.library.title)
        .tonicLargeTitle()
        .navigationDestination(for: LibraryKind.self) { kind in
            LibraryKindView(kind: kind, onRequestLogin: onRequestLogin)
        }
        .navigationDestination(for: Playlist.self) { playlist in
            PlaylistDetailView(playlist: playlist) {
                Task { await loadPlaylists() }
            }
        }
        .navigationDestination(isPresented: $showCachedSongs) {
            CachedSongsView()
        }
        .task {
            await refresh()
            cachedSongCount = await session.cache.cachedSongs().count
        }
        .refreshable {
            await refresh()
            cachedSongCount = await session.cache.cachedSongs().count
        }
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

    // MARK: - 紧凑三入口（去掉空洞正方形与灰框）

    private var tiles: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
            spacing: 10
        ) {
            ForEach(LibraryKind.allCases) { kind in
                Button {
                    onOpenKind(kind)
                } label: {
                    LibraryTile(
                        kind: kind,
                        count: session.library.summary.counts.count(for: kind),
                        isAuthenticated: session.isAuthenticated
                    )
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.96))
            }
        }
        .frame(maxWidth: 600, alignment: .leading)
    }

    private var offlineCacheCard: some View {
        Button {
            showCachedSongs = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(TonicColor.accent)
                    .frame(width: 34, height: 34)
                    .background(TonicColor.accentSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("已缓存")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(cachedSongCount > 0 ? "\(cachedSongCount) 首可离线播放" : "播放过的歌曲将自动缓存到本地")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(TonicColor.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(TonicColor.separator.opacity(0.5), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.98))
        .frame(maxWidth: 600, alignment: .leading)
    }

    // MARK: - 我的歌单

    private var playlistsHeader: some View {
        HStack(spacing: 10) {
            Text("我的歌单")
                .font(TonicFont.sectionTitle)

            if playlistsPhase == .loading {
                ProgressView().controlSize(.small)
            } else if !playlists.isEmpty {
                Text("\(playlists.count)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if session.isAuthenticated {
                TonicGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            activeSheet = .importPlaylist
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(TonicColor.accent)
                                .frame(width: 34, height: 34)
                                .tonicGlass(in: Circle(), interactive: true)
                                .contentShape(Circle())
                        }
                        .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
                        .accessibilityLabel("导入歌单")
                        .help("从 QQ 音乐导入歌单")

                        Button {
                            activeSheet = .createPlaylist
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(TonicColor.accent)
                                .frame(width: 34, height: 34)
                                .tonicGlass(in: Circle(), interactive: true)
                                .contentShape(Circle())
                        }
                        .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
                        .accessibilityLabel("新建歌单")
                    }
                }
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
                        message: "点右上角「+」新建歌单，或点下载图标导入公开歌单。"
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
            NavigationLink(value: playlist) {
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
            HStack(spacing: 14) {
                playlistArtwork(playlist)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(playlist.displayName)
                            .font(TonicFont.trackTitle)
                            .lineLimit(1)

                        if session.isPlaylistPinned(playlist.id) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                        }
                    }

                    Text(playlistSubtitle(playlist))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)
            }
            .padding(.vertical, 8)

            Divider()
                .opacity(0.25)
                .padding(.leading, 68)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func playlistArtwork(_ playlist: Playlist) -> some View {
        if let cover = playlist.coverURL {
            AsyncCover(url: cover, size: 54)
                .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
        } else {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [TonicColor.accent, TonicColor.accent.opacity(0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 54, height: 54)
                .overlay {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .shadow(color: TonicColor.accent.opacity(0.22), radius: 6, y: 3)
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
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .tonicPrimaryButton()
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            TonicColor.surface,
            in: RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius, style: .continuous)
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

// MARK: - 紧凑三入口卡片

private struct LibraryTile: View {
    let kind: LibraryKind
    let count: Int
    let isAuthenticated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: kind.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.15), in: Circle())

                Spacer(minLength: 0)

                if isAuthenticated {
                    Text("\(count)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Text(kind.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(tint.opacity(0.32))
                    .frame(height: 14)
                    .padding(.horizontal, 14)
                    .blur(radius: 14)
                    .offset(y: 8)
                    .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.14), TonicColor.surface],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.14), Color.white.opacity(0.03), tint.opacity(0.30)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var tint: Color {
        switch kind {
        case .like: return TonicColor.like
        case .favorite: return .orange
        case .history: return Color(red: 0.24, green: 0.52, blue: 0.96)
        }
    }
}

// MARK: - 新建歌单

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
