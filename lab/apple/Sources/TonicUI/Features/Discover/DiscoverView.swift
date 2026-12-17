import SwiftUI
import TonicCore
import TonicDesign

/// 「推荐」主页：Apple Music 风格封面视觉优先布局。
///
/// 1. 顶部原生大标题 + 右上角搜索；
/// 2. 「今日精选」大画幅封面混音卡（封面模糊氛围底 + 播放全部 / 随机播放双胶囊）；
/// 3. 横向大封面「快速选歌」画廊，把专辑封面真正展示出来；
/// 4. 下方完整 30 首推荐曲目列表 + 换一批。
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
            VStack(alignment: .leading, spacing: 26) {
                content
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
            .tonicReadableWidth()
        }
        .refreshable { await load() }
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle(AppSection.discover.title)
        .tonicLargeTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .fontWeight(.medium)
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
            if phase == .idle {
                await load()
            }
        }
    }

    // MARK: - 主内容状态

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .idle, .loading:
            if songs.isEmpty {
                LoadingRowsView(count: 6)
            } else {
                populatedContent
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
            .padding(.top, 48)
        case .loaded:
            if songs.isEmpty {
                StateHintView(
                    symbol: "music.note",
                    title: "还没有可以推荐的歌",
                    message: "等有歌被听过之后，这里就会热起来。"
                )
                .padding(.top, 48)
            } else {
                populatedContent
            }
        }
    }

    @ViewBuilder
    private var populatedContent: some View {
        if let lead = songs.first {
            featuredHeroCard(lead: lead)
                .padding(.horizontal, TonicMetrics.pagePadding)
        }

        if songs.count >= 4 {
            quickPickShelf
        }

        allTracksSection
            .padding(.horizontal, TonicMetrics.pagePadding)
    }

    // MARK: - 今日精选大画幅混音卡

    private func featuredHeroCard(lead: Song) -> some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkBackdrop(url: lead.coverURL)
                .frame(height: 214)

            LinearGradient(
                colors: [Color.black.opacity(0.08), Color.black.opacity(0.68)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 14) {
                    AsyncCover(url: lead.coverURL, size: 86)
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("今日精选")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                        Text("包含《\(lead.name)》等 \(songs.count) 首曲目")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)
                }

                HStack(spacing: 10) {
                    Button {
                        session.player.play(lead, in: songs)
                    } label: {
                        Label("播放", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        let shuffled = songs.shuffled()
                        if let first = shuffled.first {
                            session.player.play(first, in: shuffled)
                        }
                    } label: {
                        Label("随机", systemImage: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(.white.opacity(0.20), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await load() }
                    } label: {
                        Group {
                            if phase == .loading {
                                ProgressView()
                                    .tint(.white)
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 40, height: 40)
                        .background(.white.opacity(0.20), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(phase == .loading)
                    .accessibilityLabel("换一批")
                }
            }
            .padding(18)
        }
        .frame(height: 214)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.22), Color.white.opacity(0.05), Color.white.opacity(0.26)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
        }
        .background {
            ArtworkAmbientGlow(url: lead.coverURL, blurRadius: 34, opacity: 0.58, yOffset: 16)
                .padding(.horizontal, 14)
        }
    }

    // MARK: - 横向大封面画廊

    private var quickPickShelf: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("快速选歌")
                .font(TonicFont.sectionTitle)
                .padding(.horizontal, TonicMetrics.pagePadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(songs.prefix(10))) { song in
                        let isCurrent = session.player.current?.id == song.id
                        Button {
                            session.player.play(song, in: songs)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                ZStack(alignment: .bottomTrailing) {
                                    AsyncCover(url: song.coverURL, size: 146)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 146 * 0.18, style: .continuous)
                                                .strokeBorder(
                                                    LinearGradient(
                                                        colors: [Color.white.opacity(0.16), Color.white.opacity(0.03), Color.white.opacity(0.20)],
                                                        startPoint: .top,
                                                        endPoint: .bottom
                                                    ),
                                                    lineWidth: 0.7
                                                )
                                        }
                                        .background {
                                            ArtworkAmbientGlow(url: song.coverURL, blurRadius: 20, opacity: 0.46, yOffset: 10)
                                                .padding(.horizontal, 10)
                                        }

                                    Image(systemName: isCurrent && session.player.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 28, height: 28)
                                        .background(.ultraThinMaterial, in: Circle())
                                        .environment(\.colorScheme, .dark)
                                        .padding(8)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(isCurrent ? TonicColor.accent : .primary)
                                        .lineLimit(1)
                                    Text(song.singers)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(width: 146, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.bottom, 18)
            }
        }
    }

    // MARK: - 全部推荐列表

    private var allTracksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("全部推荐")
                    .font(TonicFont.sectionTitle)

                Spacer()

                Button {
                    Task { await load() }
                } label: {
                    Text("换一批")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(TonicColor.accent)
                }
                .buttonStyle(.plain)
                .disabled(phase == .loading)
            }

            LazyVStack(spacing: 2) {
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
                        .opacity(0.25)
                        .padding(.leading, TonicMetrics.coverSize + TonicMetrics.rowSpacing)
                }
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
            if songs.isEmpty {
                phase = .failed(error.localizedDescription)
            } else {
                phase = .loaded
            }
            Log.ui.error("推荐加载失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}
