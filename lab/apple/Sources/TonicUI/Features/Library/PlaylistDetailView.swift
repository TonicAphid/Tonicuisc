import SwiftUI
import TonicCore
import TonicDesign

/// 歌单详情：居中大封面 + 封面氛围柔光 + 播放/随机双主按钮 + 歌曲列表。
struct PlaylistDetailView: View {
    @Environment(AppSession.self) private var session

    let playlist: Playlist
    /// 歌单里的歌变了（删除成功）时回调：外层用来自动刷新歌单列表的曲目数和封面。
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
                        .frame(height: 540)
                        .opacity(0.32)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black.opacity(0.85), location: 0.45),
                                    .init(color: .black.opacity(0.35), location: 0.78),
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
                ForEach(displayedSongs) { song in
                    SongRow(
                        song: song,
                        isCurrent: session.player.current?.id == song.id,
                        isPlaying: session.player.isPlaying,
                        isLiked: session.library.isLiked(song),
                        onPlay: { session.player.play(song, in: songs) },
                        onToggleLike: {
                            Task { await session.library.toggle(.like, song: song) }
                        }
                    )
                    .listRowInsets(EdgeInsets(
                        top: 2,
                        leading: TonicMetrics.pagePadding,
                        bottom: 2,
                        trailing: TonicMetrics.pagePadding
                    ))
                    .listRowBackground(Color.clear)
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
        VStack(spacing: 16) {
            heroArtwork
                .padding(.top, 10)

                VStack(spacing: 6) {
                    Text(playlist.displayName)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    Text("\(songs.count) 首歌曲 · \((detail?.isPublic ?? playlist.isPublic) ? "公开歌单" : "私密歌单")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if let description = displayDescription(detail?.description) {
                        Text(description)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, TonicMetrics.pagePadding)

                TonicGlassGroup(spacing: 12) {
                    HStack(spacing: 12) {
                        Button {
                            if let first = songs.first {
                                session.player.play(first, in: songs)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                Text("播放")
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                        }
                        .tonicPrimaryButton()
                        .controlSize(.large)
                        .disabled(songs.isEmpty)

                        Button {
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
                .padding(.top, 2)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var heroArtwork: some View {
        if let coverURL = heroCoverURL {
            AsyncCover(url: coverURL, size: 210)
                .overlay {
                    RoundedRectangle(cornerRadius: 210 * 0.18, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.20), Color.white.opacity(0.04), Color.white.opacity(0.24)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                }
                .background {
                    ArtworkAmbientGlow(url: coverURL, blurRadius: 34, opacity: 0.62, yOffset: 16)
                        .padding(.horizontal, 12)
                }
        } else {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [TonicColor.accent, TonicColor.accent.opacity(0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 210, height: 210)
                .overlay {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .shadow(color: TonicColor.accent.opacity(0.28), radius: 20, y: 10)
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

    /// 过滤服务端自动写入的「从 xxx 导入」来源文案，只保留用户自己写的歌单简介。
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
