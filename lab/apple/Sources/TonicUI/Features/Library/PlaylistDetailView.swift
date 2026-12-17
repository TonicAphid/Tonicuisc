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
        .background(TonicColor.canvas)
        .navigationTitle(playlist.displayName)
        .tonicInlineTitle()
        .task { await load() }
    }

    private var list: some View {
        List {
            heroHeader
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            ForEach(songs) { song in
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
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: TonicMetrics.maxContentWidth)
        .frame(maxWidth: .infinity)
        .refreshable { await load() }
    }

    private var heroHeader: some View {
        ZStack(alignment: .top) {
            if let coverURL = heroCoverURL {
                ArtworkBackdrop(url: coverURL)
                    .frame(height: 310)
                    .opacity(0.28)
                    .mask(
                        LinearGradient(
                            colors: [.black, .black.opacity(0.45), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .allowsHitTesting(false)
            }

            VStack(spacing: 16) {
                heroArtwork
                    .padding(.top, 14)

                VStack(spacing: 6) {
                    Text(playlist.displayName)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    Text("\(songs.count) 首歌曲 · \((detail?.isPublic ?? playlist.isPublic) ? "公开歌单" : "私密歌单")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if let description = detail?.description, !description.isEmpty {
                        Text(description)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, TonicMetrics.pagePadding)

                HStack(spacing: 12) {
                    Button {
                        if let first = songs.first {
                            session.player.play(first, in: songs)
                        }
                    } label: {
                        Label("播放", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(TonicColor.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(songs.isEmpty)

                    Button {
                        let shuffled = songs.shuffled()
                        if let first = shuffled.first {
                            session.player.play(first, in: shuffled)
                        }
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(TonicColor.accent)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(TonicColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(songs.isEmpty)
                }
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.top, 2)
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity)
        }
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
}
