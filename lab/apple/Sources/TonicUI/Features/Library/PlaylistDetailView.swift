import SwiftUI
import TonicCore
import TonicDesign

/// 歌单详情：克制的顶部封面氛围幕布 + 大画幅无边框方角封面 + 编号曲目列表。
struct PlaylistDetailView: View {
    @Environment(AppSession.self) private var session

    let playlist: Playlist
    var onItemsChanged: () -> Void = {}

    @State private var detail: Playlist?
    @State private var songs: [Song] = []
    @State private var phase: Phase = .idle
    @State private var isRemoving = false
    @State private var searchQuery = ""
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedSongs: [Song] {
        guard !trimmedQuery.isEmpty else { return songs }
        return songs.filter { song in
            song.name.localizedCaseInsensitiveContains(trimmedQuery)
                || song.singers.localizedCaseInsensitiveContains(trimmedQuery)
                || song.album.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var canReorder: Bool {
        trimmedQuery.isEmpty && (detail?.isMine ?? playlist.isMine) && songs.count > 1
    }

    private enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private var heroCoverURL: URL? {
        detail?.coverURL ?? playlist.coverURL ?? songs.first?.coverURL
    }

    var body: some View {
        Group {
            switch phase {
            case .idle, .loading:
                if songs.isEmpty {
                    LoadingRowsView(count: 6)
                } else {
                    list
                }
            case .failed(let message):
                StateHintView(
                    symbol: "wifi.exclamationmark",
                    title: "歌单加载失败",
                    message: message,
                    actionTitle: "重试"
                ) {
                    Task { await load() }
                }
            case .loaded:
                if songs.isEmpty {
                    StateHintView(
                        symbol: "music.note.list",
                        title: "歌单还是空的",
                        message: "歌单里还没有歌。"
                    )
                } else {
                    list
                }
            }
        }
        .playerBarInset()
        .background {
            ZStack(alignment: .top) {
                TonicColor.canvas
                if let coverURL = heroCoverURL {
                    ArtworkBackdrop(url: coverURL)
                        .frame(height: 460)
                        .opacity(0.24)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black.opacity(0.65), location: 0.45),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
        }
        .navigationTitle(playlist.displayName)
        .tonicInlineTitle()
        #if os(iOS)
        .searchable(
            text: $searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "在歌单内搜索歌曲或歌手"
        )
        #else
        .searchable(text: $searchQuery, prompt: "在歌单内搜索歌曲或歌手")
        #endif
        .toolbar {
            #if os(iOS)
            if canReorder {
                ToolbarItem(placement: .primaryAction) {
                    Button(editMode.isEditing ? "完成" : "排序") {
                        withAnimation(.snappy(duration: 0.22)) {
                            editMode = editMode.isEditing ? .inactive : .active
                        }
                    }
                }
            }
            #endif
        }
        .task { await load() }
    }

    private var list: some View {
        List {
            if trimmedQuery.isEmpty {
                heroHeader
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if displayedSongs.isEmpty {
                StateHintView(
                    symbol: "magnifyingglass",
                    title: "没有匹配的歌曲",
                    message: "换个关键词试试。"
                )
                .padding(.top, 36)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(Array(displayedSongs.enumerated()), id: \.element.id) { index, song in
                    VStack(spacing: 0) {
                        SongRow(
                            song: song,
                            indexNumber: trimmedQuery.isEmpty ? index + 1 : nil,
                            isCurrent: session.player.current?.id == song.id,
                            isPlaying: session.player.isPlaying,
                            isLiked: session.library.isLiked(song),
                            onPlay: { session.player.play(song, in: songs) },
                            onToggleLike: {
                                Task { await session.library.toggle(.like, song: song) }
                            }
                        )
                        if index < displayedSongs.count - 1 {
                            TonicHairline(leadingInset: trimmedQuery.isEmpty ? 94 : 60)
                        }
                    }
                    .listRowInsets(EdgeInsets(
                        top: 0,
                        leading: TonicMetrics.pagePadding,
                        bottom: 0,
                        trailing: TonicMetrics.pagePadding
                    ))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await remove(song) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
                .onMove(perform: canReorder ? moveSongs : nil)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        #if os(iOS)
        .environment(\.editMode, $editMode)
        #endif
        .frame(maxWidth: TonicMetrics.maxContentWidth)
        .frame(maxWidth: .infinity)
        .refreshable { await load() }
    }

    private func moveSongs(from source: IndexSet, to destination: Int) {
        songs.move(fromOffsets: source, toOffset: destination)
        let orderedIDs = songs.map(\.id)
        let playlistID = playlist.id
        let api = session.api
        Task {
            do {
                _ = try await api.reorderPlaylist(playlistID: playlistID, songIDs: orderedIDs)
                onItemsChanged()
            } catch {
                Log.ui.error("歌单重排同步失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private var heroHeader: some View {
        VStack(spacing: 18) {
            heroArtwork
                .padding(.top, 12)

            VStack(spacing: 6) {
                Text("\((detail?.isPublic ?? playlist.isPublic) ? "PUBLIC PLAYLIST" : "PRIVATE PLAYLIST") · \(songs.count) TRACKS")
                    .tonicEyebrowStyle(color: TonicColor.accent)

                Text(playlist.displayName)
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(TonicColor.inkPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if let description = displayDescription(detail?.description) {
                    Text(description)
                        .font(TonicFont.subtitle)
                        .foregroundStyle(TonicColor.inkSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, TonicMetrics.pagePadding)

            TonicGlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        TonicHaptics.tap()
                        if let first = songs.first {
                            session.player.play(first, in: songs)
                        }
                    } label: {
                        Label("播放", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tonicPrimaryButton()
                    .controlSize(.large)
                    .disabled(songs.isEmpty)

                    Button {
                        TonicHaptics.tap()
                        let shuffled = songs.shuffled()
                        if let first = shuffled.first {
                            session.player.play(first, in: shuffled)
                        }
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .tonicSecondaryButton()
                    .controlSize(.large)
                    .disabled(songs.isEmpty)
                }
            }
            .padding(.horizontal, TonicMetrics.pagePadding)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var heroArtwork: some View {
        if let coverURL = heroCoverURL {
            AsyncCover(url: coverURL, size: 224)
                .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
        } else {
            let radius = TonicMetrics.coverRadius(for: 224)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(TonicColor.elevatedSurface)
                .frame(width: 224, height: 224)
                .overlay {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 52, weight: .ultraLight))
                        .foregroundStyle(TonicColor.accent)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(TonicColor.hairline, lineWidth: 0.5)
                }
        }
    }

    private func load() async {
        if songs.isEmpty {
            phase = .loading
        }

        do {
            let loaded = try await session.api.playlist(id: playlist.id)
            detail = loaded
            songs = loaded.items
            phase = .loaded
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            if songs.isEmpty {
                phase = .failed(error.localizedDescription)
            } else {
                phase = .loaded
            }
            Log.library.error("歌单详情加载失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    private func remove(_ song: Song) async {
        guard !isRemoving else { return }
        isRemoving = true
        defer { isRemoving = false }

        do {
            try await session.api.removeFromPlaylist(playlistID: playlist.id, songID: song.id)
            withAnimation(.easeInOut(duration: 0.2)) {
                songs.removeAll { $0.id == song.id }
            }
            onItemsChanged()
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            session.reportError("从歌单删除失败：\(error.localizedDescription)")
        }
    }

    private func displayDescription(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let keptLines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                let lower = line.lowercased()
                if lower.hasPrefix("imported from") || lower.hasPrefix("import from") {
                    return false
                }
                if line.contains("导入") && (
                    line.hasPrefix("从") ||
                    line.hasPrefix("由") ||
                    line.hasPrefix("导入自") ||
                    line.hasPrefix("导入于") ||
                    line.contains("歌单") ||
                    lower.contains("qq") ||
                    line.contains("网易") ||
                    line.contains("酷我") ||
                    line.contains("酷狗")
                ) {
                    return false
                }
                return true
            }
        let joined = keptLines.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }
}
