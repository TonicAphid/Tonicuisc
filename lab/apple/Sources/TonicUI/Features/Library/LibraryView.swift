import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// 「列表」页：极简 2×2 资料库矩阵（我喜欢 / 收藏 / 最近播放 / 离线缓存）+ 我的歌单。
struct LibraryView: View {
    @Environment(AppSession.self) private var session

    var onRequestLogin: () -> Void = {}
    var onOpenKind: (LibraryKind) -> Void = { _ in }

    @State private var playlists: [Playlist] = []
    @State private var playlistsPhase: Phase = .idle
    @State private var activeSheet: Sheet?
    @State private var pendingDelete: Playlist?
    @State private var cachedSongCount = 0
    @State private var showCachedSongs = false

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

    init(
        onRequestLogin: @escaping () -> Void = {},
        onOpenKind: @escaping (LibraryKind) -> Void = { _ in }
    ) {
        self.onRequestLogin = onRequestLogin
        self.onOpenKind = onOpenKind
    }

    var body: some View {
        List {
            quickGrid
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.top, 8)
                .padding(.bottom, 22)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            playlistsHeader
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.bottom, 10)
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

    // MARK: - 2×2 资料库矩阵

    private var quickGrid: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ],
            spacing: 10
        ) {
            ForEach(LibraryKind.allCases) { kind in
                Button {
                    TonicHaptics.tap()
                    onOpenKind(kind)
                } label: {
                    LibraryMatrixTile(
                        symbol: kind.symbol,
                        title: kind.title,
                        countText: session.isAuthenticated ? "\(session.library.summary.counts.count(for: kind))" : "—",
                        tint: tileTint(for: kind)
                    )
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.96))
            }

            Button {
                TonicHaptics.tap()
                showCachedSongs = true
            } label: {
                LibraryMatrixTile(
                    symbol: "arrow.down.circle.fill",
                    title: "已缓存",
                    countText: "\(cachedSongCount)",
                    tint: TonicColor.inkSecondary
                )
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.96))
        }
    }

    private func tileTint(for kind: LibraryKind) -> Color {
        switch kind {
        case .like: return TonicColor.like
        case .favorite: return TonicColor.accent
        case .history: return TonicColor.inkSecondary
        }
    }

    // MARK: - 我的歌单

    private var playlistsHeader: some View {
        TonicSectionHeader(
            eyebrow: "COLLECTIONS",
            title: "我的歌单",
            subtitle: playlists.isEmpty ? nil : "\(playlists.count)"
        ) {
            if session.isAuthenticated {
                HStack(spacing: 8) {
                    if playlistsPhase == .loading {
                        ProgressView().controlSize(.small)
                    }

                    Button {
                        TonicHaptics.tap()
                        activeSheet = .importPlaylist
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TonicColor.inkPrimary)
                            .frame(width: 34, height: 34)
                            .background(TonicColor.elevatedSurface, in: Circle())
                            .overlay { Circle().strokeBorder(TonicColor.hairline, lineWidth: 0.5) }
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.88))
                    .accessibilityLabel("导入歌单")
                    .help("从 QQ 音乐导入歌单")

                    Button {
                        TonicHaptics.tap()
                        activeSheet = .createPlaylist
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(TonicColor.accentForeground)
                            .frame(width: 34, height: 34)
                            .background(TonicColor.accent, in: Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.88))
                    .accessibilityLabel("新建歌单")
                }
            }
        }
    }

    @ViewBuilder
    private var playlistsContent: some View {
        if !session.isAuthenticated {
            compactHint(
                symbol: "lock",
                title: "登录后同步歌单",
                message: "配对设备后可同步个人歌单与收藏记录。",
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
                    LoadingRowsView(count: 3)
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
                        title: "还没有歌单",
                        message: "点右上角「+」新建歌单，或导入公开歌单。"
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
        ForEach(Array(orderedPlaylists.enumerated()), id: \.element.id) { index, playlist in
            NavigationLink(value: playlist) {
                playlistRow(playlist, showsDivider: index < orderedPlaylists.count - 1)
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
                .tint(TonicColor.accent)
            }
        }
    }

    private func playlistRow(_ playlist: Playlist, showsDivider: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                playlistArtwork(playlist)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(playlist.displayName)
                            .font(TonicFont.trackTitle)
                            .foregroundStyle(TonicColor.inkPrimary)
                            .lineLimit(1)

                        if session.isPlaylistPinned(playlist.id) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(TonicColor.accent)
                        }
                    }

                    Text("\(playlist.count) 首 · \(playlist.isPublic ? "公开" : "私密")")
                        .font(TonicFont.subtitle)
                        .foregroundStyle(TonicColor.inkSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)
            }
            .padding(.vertical, 9)

            if showsDivider {
                TonicHairline(leadingInset: 70)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func playlistArtwork(_ playlist: Playlist) -> some View {
        if let cover = playlist.coverURL {
            AsyncCover(url: cover, size: 56)
        } else {
            let radius = TonicMetrics.coverRadius(for: 56)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(TonicColor.elevatedSurface)
                .frame(width: 56, height: 56)
                .overlay {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 19, weight: .light))
                        .foregroundStyle(TonicColor.accent)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(TonicColor.hairline, lineWidth: 0.5)
                }
        }
    }

    private var hintInsets: EdgeInsets {
        EdgeInsets(
            top: 4,
            leading: TonicMetrics.pagePadding,
            bottom: 8,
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
                .foregroundStyle(TonicColor.inkSecondary)
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(TonicFont.cardTitle)
                    .foregroundStyle(TonicColor.inkPrimary)
                Text(message)
                    .font(TonicFont.caption)
                    .foregroundStyle(TonicColor.inkSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .tonicPrimaryButton()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tonicCard(padding: 14)
    }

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

// MARK: - 极简矩阵卡片

private struct LibraryMatrixTile: View {
    let symbol: String
    let title: String
    let countText: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)

                Spacer(minLength: 0)

                Text(countText)
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(TonicColor.inkSecondary)
            }

            Text(title)
                .font(TonicFont.cardTitle)
                .foregroundStyle(TonicColor.inkPrimary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tonicCard(padding: 14)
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
