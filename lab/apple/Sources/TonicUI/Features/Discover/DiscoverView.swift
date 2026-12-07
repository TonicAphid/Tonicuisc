import SwiftUI
import TonicCore
import TonicDesign

/// 「推荐」页：底部第一个 tab。
///
/// 数据来自服务端 `/api/recommend`：全局收听热度打散后随机取一批，
/// 所以「换一批」和下拉刷新每次都有新内容，不需要客户端维护推荐算法。
/// 搜索入口收在右上角，主页面整个留给推荐内容。
struct DiscoverView: View {
    @Environment(AppSession.self) private var session

    @State private var songs: [Song] = []
    @State private var phase: Phase = .idle
    @State private var showSearch = false

    private enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                hero
                sectionHeader
                content
            }
            .padding(.horizontal, TonicMetrics.pagePadding)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .tonicReadableWidth()
        }
        .refreshable { await load() }
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle(AppSection.discover.title)
        .tonicInlineTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("搜索")
            }
        }
        .sheet(isPresented: $showSearch) {
            NavigationStack {
                SearchView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { showSearch = false }
                        }
                    }
            }
        }
        .task {
            // 只在第一次进来时拉，切 tab 回来保留这一批，避免每切一次就换歌
            if phase == .idle {
                await load()
            }
        }
    }

    // MARK: - 顶部

    private var hero: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("今天听点什么")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                Text("按大家的收听热度随机挑一批，每次刷新都不一样。")
                    .font(TonicFont.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Image(systemName: "sparkles")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(TonicColor.accent)
        }
        .padding(TonicMetrics.cardPadding)
        .background(
            LinearGradient(
                colors: [TonicColor.accentSoft, TonicColor.surface],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius, style: .continuous)
        )
    }

    private var sectionHeader: some View {
        HStack(spacing: 8) {
            Text("推荐歌曲")
                .font(TonicFont.sectionTitle)

            if phase == .loading {
                ProgressView()
                    .controlSize(.small)
            }

            Spacer()

            if !songs.isEmpty {
                Button {
                    if let first = songs.first {
                        session.player.play(first, in: songs)
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(TonicFont.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(TonicColor.accent)
            }

            Button {
                Task { await load() }
            } label: {
                Label("换一批", systemImage: "arrow.triangle.2.circlepath")
                    .font(TonicFont.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(TonicColor.accent)
            .disabled(phase == .loading)
        }
    }

    // MARK: - 列表

    @ViewBuilder
    private var content: some View {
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
                title: "推荐加载失败",
                message: message,
                actionTitle: "重试"
            ) {
                Task { await load() }
            }
        case .loaded:
            if songs.isEmpty {
                StateHintView(
                    symbol: "music.note",
                    title: "还没有可以推荐的歌",
                    message: "等有歌被听过之后，这里就会热起来。"
                )
            } else {
                list
            }
        }
    }

    private var list: some View {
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

    // MARK: - 加载

    private func load() async {
        if songs.isEmpty {
            phase = .loading
        }

        do {
            let page = try await session.api.recommendations(limit: 30)
            songs = page.items
            phase = .loaded
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            // 刷新失败时保留手上这一批，别把已经能听的列表换成一页错误
            if songs.isEmpty {
                phase = .failed(error.localizedDescription)
            } else {
                phase = .loaded
            }
            Log.ui.error("推荐加载失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
