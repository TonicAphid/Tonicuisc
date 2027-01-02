import SwiftUI
import TonicCore
import TonicDesign

/// 「推荐」主页：极简编辑杂志感排版。
///
/// 视觉节奏：
/// 1. 满幅大画幅「今日精选」杂志头图卡（封面绝对主角位）；
/// 2. 2×3 紧凑双列「快速开听」网格（打破单一横滑疲劳）；
/// 3. 私人「每日漫游 / 最近常听」磁吸横向大封面画廊；
/// 4. 带编号的编辑精选曲目表「全部推荐」。
struct DiscoverView: View {
    @Environment(AppSession.self) private var session
    var showsSearchToolbar: Bool = true

    @State private var songs: [Song] = []
    @State private var personal: PersonalDiscover?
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
            VStack(alignment: .leading, spacing: TonicMetrics.sectionSpacing) {
                content
            }
            .padding(.top, 8)
            .padding(.bottom, 28)
            .tonicReadableWidth()
        }
        .refreshable { await load() }
        .playerBarInset()
        .background(TonicColor.canvas)
        .navigationTitle(AppSection.discover.title)
        .tonicLargeTitle()
        .toolbar {
            if showsSearchToolbar {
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

    // MARK: - 状态分发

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
            featuredHero(lead: lead)
                .padding(.horizontal, TonicMetrics.pagePadding)
        }

        if songs.count >= 4 {
            quickPickGrid
                .padding(.horizontal, TonicMetrics.pagePadding)
        }

        if let daily = personal?.daily, !daily.isEmpty {
            editorialShelf(
                eyebrow: personal?.date.isEmpty == false ? "\(personal?.date ?? "") EDITION" : "DAILY ROTATION",
                title: "每日漫游",
                songs: daily
            )
        }

        if let frequent = personal?.frequent, !frequent.isEmpty {
            editorialShelf(
                eyebrow: "HEAVY ROTATION",
                title: "最近常听",
                songs: frequent
            )
        }

        allTracksSection
            .padding(.horizontal, TonicMetrics.pagePadding)
    }

    // MARK: - 1. 满幅杂志头图

    private func featuredHero(lead: Song) -> some View {
        TonicEditorialHero(
            eyebrow: "FEATURED MIX · \(songs.count) TRACKS",
            title: "今日精选",
            subtitle: "收录《\(lead.name)》· \(lead.singers)",
            minHeight: 310
        ) {
            AsyncFullBleedCover(url: lead.coverURL)
        } actions: {
            TonicGlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        TonicHaptics.tap()
                        session.player.play(lead, in: songs)
                    } label: {
                        Label("立即播放", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .tonicPrimaryButton()

                    Button {
                        TonicHaptics.tap()
                        let shuffled = songs.shuffled()
                        if let first = shuffled.first {
                            session.player.play(first, in: shuffled)
                        }
                    } label: {
                        Label("随机", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .tonicSecondaryButton()

                    Button {
                        TonicHaptics.tap()
                        Task { await load() }
                    } label: {
                        Group {
                            if phase == .loading {
                                ProgressView()
                                    .tint(TonicColor.inkPrimary)
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(TonicColor.inkPrimary)
                            }
                        }
                        .frame(width: 42, height: 42)
                        .tonicGlass(in: Circle(), interactive: true)
                        .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.88))
                    .disabled(phase == .loading)
                    .accessibilityLabel("换一批")
                }
            }
        }
    }

    // MARK: - 2. 紧凑双列快速开听

    private var quickPickGrid: some View {
        let picks = Array(songs.dropFirst().prefix(6))
        return VStack(alignment: .leading, spacing: 14) {
            TonicSectionHeader(
                eyebrow: "JUMP BACK IN",
                title: "快速开听"
            )

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ],
                spacing: 10
            ) {
                ForEach(picks) { song in
                    let isCurrent = session.player.current?.id == song.id
                    Button {
                        TonicHaptics.tap()
                        if isCurrent {
                            session.player.togglePlayPause()
                        } else {
                            session.player.play(song, in: songs)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            AsyncCover(url: song.coverURL, size: 48, showsHairline: false)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.name)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(isCurrent ? TonicColor.accent : TonicColor.inkPrimary)
                                    .lineLimit(1)
                                Text(song.singers)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(TonicColor.inkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 8)
                        }
                        .background {
                            RoundedRectangle(cornerRadius: TonicMetrics.smallRadius + 2, style: .continuous)
                                .fill(isCurrent ? TonicColor.elevatedSurface : TonicColor.surface)
                                .overlay {
                                    RoundedRectangle(cornerRadius: TonicMetrics.smallRadius + 2, style: .continuous)
                                        .strokeBorder(
                                            isCurrent ? TonicColor.accent.opacity(0.35) : TonicColor.hairline,
                                            lineWidth: 0.5
                                        )
                                }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: TonicMetrics.smallRadius + 2, style: .continuous))
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.96))
                }
            }
        }
    }

    // MARK: - 3. 磁吸横向大封面画廊

    private func editorialShelf(eyebrow: String, title: String, songs list: [Song]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            TonicSectionHeader(eyebrow: eyebrow, title: title) {
                Button {
                    TonicHaptics.tap()
                    if let first = list.first {
                        session.player.play(first, in: list)
                    }
                } label: {
                    Text("全部播放")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TonicColor.accent)
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.92))
            }
            .padding(.horizontal, TonicMetrics.pagePadding)

            TonicHorizontalShelf(spacing: 14) {
                ForEach(Array(list.prefix(12))) { song in
                    let isCurrent = session.player.current?.id == song.id
                    Button {
                        TonicHaptics.tap()
                        if isCurrent {
                            session.player.togglePlayPause()
                        } else {
                            session.player.play(song, in: list)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack(alignment: .bottomTrailing) {
                                AsyncCover(url: song.coverURL, size: 148)

                                if isCurrent {
                                    Image(systemName: session.player.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(TonicColor.accentForeground)
                                        .frame(width: 28, height: 28)
                                        .background(TonicColor.accent, in: Circle())
                                        .padding(8)
                                }
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.name)
                                    .font(TonicFont.cardTitle)
                                    .foregroundStyle(isCurrent ? TonicColor.accent : TonicColor.inkPrimary)
                                    .lineLimit(1)
                                Text(song.singers)
                                    .font(TonicFont.caption)
                                    .foregroundStyle(TonicColor.inkSecondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 148, alignment: .leading)
                        }
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.96))
                }
            }
        }
    }

    // MARK: - 4. 编辑编号曲目表

    private var allTracksSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            TonicSectionHeader(eyebrow: "CURATED TRACKS", title: "全部推荐") {
                Button {
                    TonicHaptics.tap()
                    Task { await load() }
                } label: {
                    Text("换一批")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TonicColor.accent)
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.92))
                .disabled(phase == .loading)
            }

            LazyVStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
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
                        TonicHairline(leadingInset: 22 + TonicMetrics.rowSpacing + TonicMetrics.coverSize + TonicMetrics.rowSpacing)
                    }
                }
            }
        }
    }

    // MARK: - 数据加载

    private func load() async {
        if songs.isEmpty {
            phase = .loading
        }

        do {
            async let recTask = session.api.recommendations(limit: 30)
            async let personalTask = loadPersonalIfSignedIn()
            let page = try await recTask
            let fetchedPersonal = await personalTask
            songs = page.items
            if let fetchedPersonal {
                personal = fetchedPersonal
            }
            phase = .loaded
        } catch let error as APIError where error == .cancelled {
            phase = songs.isEmpty ? .idle : .loaded
            return
        } catch is CancellationError {
            phase = songs.isEmpty ? .idle : .loaded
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

    private func loadPersonalIfSignedIn() async -> PersonalDiscover? {
        guard session.isAuthenticated else { return nil }
        return try? await session.api.personalDiscover(frequentLimit: 12, dailyLimit: 24)
    }
}
