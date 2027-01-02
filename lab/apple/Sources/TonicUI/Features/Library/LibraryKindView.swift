import SwiftUI
import TonicCore
import TonicDesign

/// 单个资料库列表页：我喜欢 / 收藏 / 历史播放。
struct LibraryKindView: View {
    @Environment(AppSession.self) private var session
    let kind: LibraryKind

    var onRequestLogin: () -> Void = {}

    @State private var searchQuery = ""
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif

    init(kind: LibraryKind, onRequestLogin: @escaping () -> Void = {}) {
        self.kind = kind
        self.onRequestLogin = onRequestLogin
    }

    private var songs: [Song] { session.library.items(for: kind) }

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
        kind != .history && trimmedQuery.isEmpty && songs.count > 1
    }

    var body: some View {
        content
            .playerBarInset()
            .background(TonicColor.canvas)
            .navigationTitle(kind.title)
            .tonicInlineTitle()
            #if os(iOS)
            .searchable(
                text: $searchQuery,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索歌曲或歌手"
            )
            #else
            .searchable(text: $searchQuery, prompt: "搜索歌曲或歌手")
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
            if trimmedQuery.isEmpty {
                actionHeader
                    .listRowInsets(EdgeInsets(
                        top: 12,
                        leading: TonicMetrics.pagePadding,
                        bottom: 14,
                        trailing: TonicMetrics.pagePadding
                    ))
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
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(
                        EdgeInsets(
                            top: 0,
                            leading: TonicMetrics.pagePadding,
                            bottom: 0,
                            trailing: TonicMetrics.pagePadding
                        )
                    )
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
        .refreshable { await session.library.refreshAll() }
    }

    private func moveSongs(from source: IndexSet, to destination: Int) {
        session.library.reorder(kind, from: source, to: destination)
    }

    private var actionHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(songs.count) TRACKS")
                .tonicEyebrowStyle(color: TonicColor.inkTertiary)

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
}
