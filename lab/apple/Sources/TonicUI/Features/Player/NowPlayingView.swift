import SwiftUI
import TonicCore
import TonicDesign

/// 全屏播放页：极简沉浸杂志比例。
///
/// - 封面克制留白（上限 316pt，沿用平滑 18% 连续圆角）；
/// - 去掉底部分割线与工具栏式小文字标签，改用纯图标留白排布；
/// - 完整保留 3 种封面样式与 12 套动态舞台歌词引擎。
struct NowPlayingView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var showQueue = false
    @State private var showStyleSheet = false
    @AppStorage(LyricsDisplayKeys.coverStyle) private var coverStyleRaw = PlayerCoverStyle.square.rawValue

    private var coverStyle: PlayerCoverStyle {
        PlayerCoverStyle(rawValue: coverStyleRaw) ?? .square
    }

    @State private var isScrubbing = false
    @State private var isLyricsDragging = false
    @State private var previousTapCount = 0
    @State private var nextTapCount = 0

    private enum Page: Hashable {
        case controls
        case lyrics
    }
    @State private var page: Page? = .controls

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if let song = session.player.current {
                pager(song)
            } else {
                Text("未在播放")
                    .font(TonicFont.subtitle)
                    .foregroundStyle(TonicColor.inkSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background { ArtworkBackdrop(url: session.player.current?.coverURL) }
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 340, minHeight: 540)
        .interactiveDismissDisabled(page == .lyrics || isScrubbing || isLyricsDragging)
        .sheet(isPresented: $showQueue) {
            QueueSheet()
        }
        .sheet(isPresented: $showStyleSheet) {
            PlayerStyleSheet()
        }
        .task(id: session.player.current?.id) {
            if let id = session.player.current?.id {
                session.lyrics.load(songID: id)
            }
        }
    }

    private var topBar: some View {
        ZStack {
            Button {
                dismiss()
            } label: {
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 36, height: 4.5)
                    .frame(width: 120, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.92))
            .accessibilityLabel("关闭播放页")

            HStack {
                Spacer()
                Button {
                    TonicHaptics.tap()
                    showStyleSheet = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .frame(width: 34, height: 34)
                        .tonicGlass(in: Circle(), interactive: true)
                        .contentShape(Circle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
                .accessibilityLabel("外观与歌词样式")
            }
            .padding(.trailing, 22)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    // MARK: - 左右双页（控制 / 歌词）

    private func pager(_ song: Song) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    controls(song, width: size.width)
                        .frame(width: size.width, height: size.height)
                        .id(Page.controls)
                    LyricsPane(
                        isLyricsDragging: $isLyricsDragging,
                        isActivePage: page == .lyrics,
                        onReturnToControls: {
                            withAnimation(TonicMotion.smooth) {
                                page = .controls
                            }
                        }
                    )
                    .frame(width: size.width, height: size.height)
                    .id(Page.lyrics)
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $page)
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollDisabled(isScrubbing)
        }
    }

    private func controls(_ song: Song, width: CGFloat) -> some View {
        let artSize = min(max(width - 80, 140), 316)
        let isActive = session.player.isPlaying || session.player.isPreparing

        return VStack(spacing: 0) {
            Spacer(minLength: 10)

            PlayerCoverView(
                url: song.coverURL,
                size: artSize,
                isPlaying: session.player.isPlaying,
                isActive: isActive,
                style: coverStyle
            )

            Spacer(minLength: 26)

            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.name)
                        .font(.system(size: 22, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(TonicColor.inkPrimary)
                        .lineLimit(2)
                    Text(song.artistLine)
                        .font(.system(size: 16.5, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                let liked = session.library.isLiked(song)
                Button {
                    TonicHaptics.tap()
                    Task { await session.library.toggle(.like, song: song) }
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(liked ? TonicColor.like : Color.white.opacity(0.70))
                        .contentTransition(.symbolEffect(.replace.offUp.byLayer, options: .speed(2.8)))
                        .symbolEffect(.bounce, options: .speed(3.0), value: liked)
                        .frame(width: 42, height: 42)
                        .contentShape(Circle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.80, highlightCircle: true))
                .accessibilityLabel(liked ? "取消喜欢" : "喜欢")
            }

            Spacer(minLength: 18)

            progress

            Spacer(minLength: 12)

            transport

            Spacer(minLength: 16)

            bottomActions

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 30)
    }

    /// 极简底部四键：纯图标留白排布，去掉多余分割线与文字标签。
    private var bottomActions: some View {
        HStack(spacing: 0) {
            Button {
                TonicHaptics.tap()
                session.cyclePlaybackMode()
            } label: {
                Image(systemName: session.player.mode.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(session.player.mode == .sequential ? Color.white.opacity(0.60) : TonicColor.accent)
                    .contentTransition(.symbolEffect(.replace.offUp.byLayer, options: .speed(2.8)))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
            .accessibilityLabel(session.player.mode.title)
            .accessibilityHint("点按切换播放模式")
            .animation(.snappy(duration: 0.2), value: session.player.mode)

            Button {
                TonicHaptics.tap()
                withAnimation(TonicMotion.smooth) {
                    page = .lyrics
                }
            } label: {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.60))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
            .accessibilityLabel("歌词")

            sleepTimerMenu

            Button {
                TonicHaptics.tap()
                showQueue = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.60))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
            .accessibilityLabel("播放列表")
        }
    }

    private var sleepTimerMenu: some View {
        let active = session.player.isSleepTimerActive
        return Menu {
            Button("15 分钟后暂停") {
                TonicHaptics.tap()
                session.player.setSleepTimer(minutes: 15)
            }
            Button("30 分钟后暂停") {
                TonicHaptics.tap()
                session.player.setSleepTimer(minutes: 30)
            }
            Button("45 分钟后暂停") {
                TonicHaptics.tap()
                session.player.setSleepTimer(minutes: 45)
            }
            Button("60 分钟后暂停") {
                TonicHaptics.tap()
                session.player.setSleepTimer(minutes: 60)
            }
            Divider()
            Button("播完当前这首暂停") {
                TonicHaptics.tap()
                session.player.setSleepTimerEndOfTrack()
            }
            if active {
                Divider()
                Button("取消定时", role: .destructive) {
                    TonicHaptics.tap()
                    session.player.cancelSleepTimer()
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: active ? "moon.zzz.fill" : "moon.zzz")
                    .font(.system(size: 17, weight: .medium))
                if let badge = sleepTimerBadge {
                    Text(badge)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
            }
            .foregroundStyle(active ? TonicColor.accent : Color.white.opacity(0.60))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("睡眠定时")
    }

    private var sleepTimerBadge: String? {
        switch session.player.sleepTimer {
        case .off:
            return nil
        case .endOfTrack:
            return "1首"
        case .until:
            let sec = session.player.sleepTimerRemainingSeconds ?? 0
            let mins = max((sec + 59) / 60, 1)
            return "\(mins)m"
        }
    }

    private var progress: some View {
        PlayerScrubber(
            player: session.player,
            isScrubbing: $isScrubbing,
            chorusTime: session.lyrics.timeline.chorusTime
        )
    }

    private var transport: some View {
        HStack(spacing: 48) {
            Button {
                TonicHaptics.tap()
                previousTapCount += 1
                session.player.previous()
            } label: {
                TonicSkipGlyph(direction: .backward, size: 28, weight: .regular, trigger: previousTapCount)
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .contentShape(Circle())
            }
            .accessibilityLabel("上一首")

            Button {
                TonicHaptics.tap()
                session.player.togglePlayPause()
            } label: {
                Group {
                    if session.player.isPreparing {
                        ProgressView()
                            .tint(.white)
                            .controlSize(.regular)
                    } else {
                        TonicPlayPauseGlyph(isPlaying: session.player.isPlaying, size: 42, weight: .regular)
                    }
                }
                .foregroundStyle(.white)
                .frame(width: 68, height: 68)
                .contentShape(Circle())
            }
            .accessibilityLabel(session.player.isPlaying ? "暂停" : "播放")

            Button {
                TonicHaptics.tap()
                nextTapCount += 1
                session.player.next()
            } label: {
                TonicSkipGlyph(direction: .forward, size: 28, weight: .regular, trigger: nextTapCount)
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .contentShape(Circle())
            }
            .accessibilityLabel("下一首")
        }
        .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.84, highlightCircle: true))
    }
}

// MARK: - 歌词页（完整保留原版级联与 11 套舞台引擎）

private struct LyricsPane: View {
    @Environment(AppSession.self) private var session
    @Binding var isLyricsDragging: Bool
    let isActivePage: Bool
    var onReturnToControls: () -> Void = {}
    @State private var showOffsetControl = false
    @AppStorage(LyricsDisplayKeys.showTranslation) private var showTranslation = true
    @AppStorage(LyricsDisplayKeys.showRoman) private var showRoman = false
    @AppStorage(LyricsDisplayKeys.translationLanguage) private var translationLanguageRaw = LyricTranslationLanguage.simplified.rawValue
    @AppStorage(LyricsDisplayKeys.romanMode) private var romanModeRaw = LyricRomanMode.pinyin.rawValue
    @AppStorage(LyricsDisplayKeys.lyricStyle) private var lyricStyleRaw = LyricVisualStyle.classic.rawValue

    private var translationLanguage: LyricTranslationLanguage {
        LyricTranslationLanguage(rawValue: translationLanguageRaw) ?? .simplified
    }

    private var romanMode: LyricRomanMode {
        LyricRomanMode(rawValue: romanModeRaw) ?? .pinyin
    }

    private var lyricStyle: LyricVisualStyle {
        LyricVisualStyle(rawValue: lyricStyleRaw) ?? .classic
    }

    var body: some View {
        if let song = session.player.current {
            VStack(alignment: .leading, spacing: 0) {
                header(song)

                switch session.lyrics.state {
                case .idle, .loading:
                    if lyricStyle == .classic {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        StageLyricsLoadingView(style: lyricStyle)
                    }

                case .unavailable(let message):
                    Text(message)
                        .font(TonicFont.subtitle)
                        .foregroundStyle(TonicColor.inkSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .ready:
                    if lyricStyle == .classic {
                        LyricsScroller(
                            timeline: session.lyrics.timeline,
                            player: session.player,
                            isDraggingLyrics: $isLyricsDragging,
                            isActivePage: isActivePage,
                            ignoreSystemReduceMotion: session.preferences.ignoreSystemReduceMotion,
                            userOffset: session.lyricOffset(for: song.id),
                            showTranslation: showTranslation,
                            showRoman: showRoman,
                            translationLanguage: translationLanguage,
                            romanMode: romanMode,
                            lyricStyle: .dynamic
                        )
                    } else {
                        StageLyricsView(
                            timeline: session.lyrics.timeline,
                            player: session.player,
                            isActivePage: isActivePage,
                            userOffset: session.lyricOffset(for: song.id),
                            showTranslation: showTranslation,
                            showRoman: showRoman,
                            translationLanguage: translationLanguage,
                            romanMode: romanMode,
                            style: lyricStyle
                        )
                    }
                }
            }
            .onChange(of: song.id) {
                showOffsetControl = false
            }
            .overlay(alignment: .bottomTrailing) {
                TonicGlassGroup(spacing: 10) {
                    HStack(spacing: 10) {
                        if session.lyrics.state == .ready {
                            if !showOffsetControl && session.lyrics.timeline.hasTranslation {
                                Button {
                                    TonicHaptics.tap()
                                    withAnimation(TonicMotion.snappy) {
                                        showTranslation.toggle()
                                    }
                                } label: {
                                    LyricBadgeGlyph(character: "译", active: showTranslation)
                                        .frame(width: 44, height: 44)
                                        .tonicGlass(in: Circle(), interactive: true)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
                                .accessibilityLabel(showTranslation ? "隐藏译文" : "显示译文")
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                            }

                            if !showOffsetControl && (session.lyrics.timeline.hasRoman || romanMode == .traditional) {
                                Button {
                                    TonicHaptics.tap()
                                    withAnimation(TonicMotion.snappy) {
                                        showRoman.toggle()
                                    }
                                } label: {
                                    LyricBadgeGlyph(character: romanMode.badgeCharacter, active: showRoman)
                                        .frame(width: 44, height: 44)
                                        .tonicGlass(in: Circle(), interactive: true)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
                                .accessibilityLabel(showRoman ? "隐藏\(romanMode.title)" : "显示\(romanMode.title)")
                                .transition(.scale(scale: 0.9).combined(with: .opacity))
                            }

                            offsetControl(for: song)
                        }

                        Button {
                            TonicHaptics.tap()
                            session.player.togglePlayPause()
                        } label: {
                            TonicPlayPauseGlyph(isPlaying: session.player.isPlaying, size: 19)
                                .frame(width: 44, height: 44)
                                .tonicGlass(in: Circle(), interactive: true)
                                .contentShape(Circle())
                        }
                        .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
                    }
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: showOffsetControl)
                .padding(.trailing, 22)
                .padding(.bottom, 18)
            }
        }
    }

    @ViewBuilder
    private func offsetControl(for song: Song) -> some View {
        let offset = session.lyricOffset(for: song.id)
        let hasOffset = abs(offset) >= 0.001

        if showOffsetControl {
            HStack(spacing: 2) {
                Button {
                    session.adjustLyricOffset(for: song.id, by: -0.25)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("歌词延后 0.25 秒")

                Button {
                    session.setLyricOffset(0, for: song.id)
                } label: {
                    Text(formatOffset(offset))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(hasOffset ? TonicColor.accent : TonicColor.inkSecondary)
                        .frame(minWidth: 52, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("重置歌词偏移")

                Button {
                    session.adjustLyricOffset(for: song.id, by: 0.25)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("歌词提前 0.25 秒")

                Button {
                    showOffsetControl = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TonicColor.inkSecondary)
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("收起歌词偏移微调")
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
            .padding(.horizontal, 6)
            .frame(height: 44)
            .tonicGlass(in: Capsule(), interactive: true)
            .transition(.scale(scale: 0.9, anchor: .trailing).combined(with: .opacity))
        } else {
            Button {
                showOffsetControl = true
            } label: {
                Group {
                    if hasOffset {
                        HStack(spacing: 4) {
                            Image(systemName: "timer")
                                .font(.system(size: 13, weight: .medium))
                            Text(formatOffset(offset))
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(TonicColor.accent)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .tonicGlass(in: Capsule(), interactive: true)
                        .contentShape(Capsule())
                    } else {
                        Image(systemName: "timer")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 44, height: 44)
                            .tonicGlass(in: Circle(), interactive: true)
                            .contentShape(Circle())
                    }
                }
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
            .accessibilityLabel("调整歌词偏移")
            .transition(.scale(scale: 0.9, anchor: .trailing).combined(with: .opacity))
        }
    }

    private func formatOffset(_ offset: TimeInterval) -> String {
        if abs(offset) < 0.001 {
            return "0.00s"
        }
        return String(format: "%+.2fs", offset)
    }

    private func header(_ song: Song) -> some View {
        HStack(spacing: 12) {
            AsyncCover(url: song.coverURL, size: 46)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(TonicColor.inkPrimary)
                    .lineLimit(1)
                Text(song.singers)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.white.opacity(0.64))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { onReturnToControls() }
        .padding(.horizontal, 28)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }
}

private struct LyricBadgeGlyph: View {
    let character: String
    let active: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(character)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(active ? TonicColor.accentForeground : Color.white.opacity(0.72))
            .frame(width: 22, height: 22)
            .background {
                if active {
                    shape.fill(TonicColor.accent)
                } else {
                    shape.strokeBorder(Color.white.opacity(0.50), lineWidth: 1.2)
                }
            }
            .animation(.snappy(duration: 0.16), value: active)
    }
}

// MARK: - 播放列表

private struct QueueSheet: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    private var songs: [Song] {
        let queue = session.player.queue
        return queue.order.compactMap { index in
            queue.songs.indices.contains(index) ? queue.songs[index] : nil
        }
    }

    var body: some View {
        NavigationStack {
            List(Array(songs.enumerated()), id: \.element.id) { index, song in
                VStack(spacing: 0) {
                    row(song, index: index + 1)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard session.player.current?.id != song.id else { return }
                            session.player.play(song)
                        }
                    if index < songs.count - 1 {
                        TonicHairline(leadingInset: 72)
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
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(TonicColor.canvas)
            .navigationTitle("播放列表")
            .tonicInlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ song: Song, index: Int) -> some View {
        let isCurrent = session.player.current?.id == song.id

        return HStack(spacing: 12) {
            Text(String(format: "%02d", index))
                .font(TonicFont.mono)
                .monospacedDigit()
                .foregroundStyle(isCurrent ? TonicColor.accent : TonicColor.inkTertiary)
                .frame(width: 20, alignment: .trailing)

            AsyncCover(url: song.coverURL, size: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.name)
                    .font(TonicFont.trackTitle)
                    .foregroundStyle(isCurrent ? TonicColor.accent : TonicColor.inkPrimary)
                    .lineLimit(1)
                Text(song.singers)
                    .font(TonicFont.caption)
                    .foregroundStyle(TonicColor.inkSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isCurrent {
                Image(systemName: session.player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                    .font(.caption)
                    .foregroundStyle(TonicColor.accent)
            }
        }
        .padding(.vertical, 8)
    }
}
