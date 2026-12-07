import SwiftUI
import TonicCore
import TonicDesign

/// 歌单详情：展示歌曲、直接播放。
///
/// 单首歌左滑可以从歌单里删掉（只删歌单条目，不删歌曲本身）。写操作以前都留给
/// 网页端，但「把不想要的歌从歌单里划掉」是手机上最高频的动作，值得做进来。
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

    var body: some View {
        Group {
            switch phase {
            case .idle, .loading:
                if songs.isEmpty {
                    LoadingRowsView(count: 5)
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
        // List 才能吃系统左滑；宽度限制和别的页面保持一致，宽屏上不拉满整窗。
        List {
            header
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.top, 8)
                .padding(.bottom, 4)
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let description = detail?.description, !description.isEmpty {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Label("\(songs.count) 首", systemImage: "music.note")
                Label(
                    detail?.isPublic == true ? "公开" : "私密",
                    systemImage: detail?.isPublic == true ? "globe" : "lock"
                )

                Spacer()

                Button {
                    if let first = songs.first {
                        session.player.play(first, in: songs)
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(TonicFont.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(TonicColor.accent)
                .disabled(songs.isEmpty)
            }
            .font(TonicFont.caption)
            .foregroundStyle(.secondary)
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
            // 歌单封面取第一首歌：删掉的可能正好是封面，让外层重新拉一次列表
            onItemsChanged()
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            session.reportError("从歌单删除失败：\(error.localizedDescription)")
        }
    }
}
