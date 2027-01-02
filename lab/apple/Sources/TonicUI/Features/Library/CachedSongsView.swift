import SwiftUI
import TonicCore
import TonicDesign

/// 离线已缓存歌曲列表。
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
                            top: 12,
                            leading: TonicMetrics.pagePadding,
                            bottom: 14,
                            trailing: TonicMetrics.pagePadding
                        ))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        VStack(spacing: 0) {
                            SongRow(
                                song: song,
                                indexNumber: index + 1,
                                isCurrent: session.player.current?.id == song.id,
                                isPlaying: session.player.isPlaying,
                                isLiked: session.library.isLiked(song),
                                onPlay: { session.player.play(song, in: songs) },
                                onToggleLike: {
                                    Task { await session.library.toggle(.like, song: song) }
                                }
                            )
                            if index < songs.count - 1 {
                                TonicHairline(leadingInset: 94)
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
                Text("OFFLINE LIBRARY · \(songs.count) TRACKS")
                    .tonicEyebrowStyle(color: TonicColor.accent)
                if totalBytes > 0 {
                    Text("·")
                        .foregroundStyle(TonicColor.inkTertiary)
                    Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                        .font(TonicFont.mono)
                        .foregroundStyle(TonicColor.inkSecondary)
                }
                Spacer()
            }

            TonicGlassGroup(spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        TonicHaptics.tap()
                        if let first = songs.first {
                            session.player.play(first, in: songs)
                        }
                    } label: {
                        Label("播放全部", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tonicPrimaryButton()
                    .controlSize(.large)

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
                }
            }
        }
    }

    private func reload() async {
        loading = true
        let list = await session.cache.cachedSongs()
        let stats = await session.cache.stats()
        songs = list
        totalBytes = stats.bytes
        loading = false
    }

    private func removeCached(_ song: Song) async {
        await session.cache.remove(songID: song.id)
        songs.removeAll { $0.id == song.id }
        let stats = await session.cache.stats()
        totalBytes = stats.bytes
        await session.refreshCacheStats()
    }
}
