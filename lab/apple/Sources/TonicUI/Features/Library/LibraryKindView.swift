import SwiftUI
import TonicCore
import TonicDesign

/// 单个列表的歌曲页：我喜欢 / 收藏 / 历史播放。
struct LibraryKindView: View {
    @Environment(AppSession.self) private var session
    let kind: LibraryKind

    /// 未登录时跳去「我的」。
    var onRequestLogin: () -> Void = {}

    init(kind: LibraryKind, onRequestLogin: @escaping () -> Void = {}) {
        self.kind = kind
        self.onRequestLogin = onRequestLogin
    }

    private var songs: [Song] { session.library.items(for: kind) }

    var body: some View {
        content
            .playerBarInset()
            .background(TonicColor.canvas)
            .navigationTitle(kind.title)
            .tonicInlineTitle()
            .task {
                if session.isAuthenticated {
                    await session.library.refreshAll()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if !session.isAuthenticated {
            StateHintView(
                symbol: "lock",
                title: "需要先登录",
                message: "「我喜欢」「收藏」「播放历史」都按账户存在服务端，配对设备后才能同步。",
                actionTitle: "去「我的」登录",
                action: onRequestLogin
            )
        } else if session.library.isLoading && songs.isEmpty {
            LoadingRowsView()
        } else if songs.isEmpty {
            StateHintView(
                symbol: kind.symbol,
                title: "这里还是空的",
                message: kind == .history
                    ? "听过的歌会自动出现在这里。"
                    : "在歌曲上点一下心形，就会收进来了。"
            )
        } else {
            list
        }
    }

    private var list: some View {
        List {
            actionHeader
                .listRowInsets(EdgeInsets(
                    top: 10,
                    leading: TonicMetrics.pagePadding,
                    bottom: 12,
                    trailing: TonicMetrics.pagePadding
                ))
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
                .listRowBackground(Color.clear)
                .listRowInsets(
                    EdgeInsets(
                        top: 2,
                        leading: TonicMetrics.pagePadding,
                        bottom: 2,
                        trailing: TonicMetrics.pagePadding
                    )
                )
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: TonicMetrics.maxContentWidth)
        .frame(maxWidth: .infinity)
        .refreshable { await session.library.refreshAll() }
    }

    private var actionHeader: some View {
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
                    .frame(height: 44)
                    .background(TonicColor.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)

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
                    .frame(height: 44)
                    .background(TonicColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }
}
