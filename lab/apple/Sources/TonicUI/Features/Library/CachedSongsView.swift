import SwiftUI
import TonicCore
import TonicDesign

/// 离线已缓存歌曲列表：直接读取本机磁盘缓存，断网 / 飞机模式下也能随时点播。
struct CachedSongsView: View {
    @Environment(AppSession.self) private var session

    @State private var songs: [Song] = []
    @State private var totalBytes: Int64 = 0
    @State private var loading = true

    var body: some View {
        Group {
            if loading && songs.isEmpty {
                LoadingRowsView(count: 5)
            } else if songs.isEmpty {
                StateHintView(
                    symbol: "arrow.down.circle",
                    title: "还没有离线缓存",
                    message: "播放过的歌曲会自动边听边存到本地，断网时也能直接在这里听。"
                )
            } else {
                List {
                    header
                        .listRowInsets(EdgeInsets(
                            top: 8,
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
                        .listRowInsets(EdgeInsets(
                            top: 2,
                            leading: TonicMetrics.pagePadding,
                            bottom: 2,
                            trailing: TonicMetrics.pagePadding
                        ))
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await removeCached(song) }
                            } label: {
                                Label("移除缓存", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(maxWidth: TonicMetrics.maxContentWidth)
                .frame(maxWidth: .infinity)
                .refreshable { await reload() }
            }
        }
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle("已缓存")
        .tonicInlineTitle()
        .task { await reload() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("\(songs.count) 首已离线")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                if totalBytes > 0 {
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            TonicGlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        if let first = songs.first {
                            session.player.play(first, in: songs)
                        }
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tonicPrimaryButton()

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
                }
            }
        }
    }

    private func reload() async {
        loading = true
        let list = await session.cache.cachedSongs()
        let stats = await session.cache.stats()
        songs = list
        totalBytes = stats.totalBytes
        loading = false
    }

    private func removeCached(_ song: Song) async {
        await session.cache.remove(songID: song.id)
        songs.removeAll { $0.id == song.id }
        let stats = await session.cache.stats()
        totalBytes = stats.totalBytes
        await session.refreshCacheStats()
    }
}
