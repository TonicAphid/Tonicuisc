import SwiftUI
import TonicCore
import TonicDesign

/// 歌单详情：展示歌曲、直接播放。改名 / 加歌等写操作留给网页端。
struct PlaylistDetailView: View {
    @Environment(AppSession.self) private var session

    let playlist: Playlist

    @State private var detail: Playlist?
    @State private var phase: Phase = .idle

    private enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private var songs: [Song] { detail?.items ?? [] }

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
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header

                LazyVStack(spacing: 0) {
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
                        Divider()
                            .opacity(0.3)
                            .padding(.leading, TonicMetrics.coverSize + TonicMetrics.rowSpacing)
                    }
                }
            }
            .padding(.horizontal, TonicMetrics.pagePadding)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .tonicReadableWidth()
        }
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
            detail = try await session.api.playlist(id: playlist.id)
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
}
