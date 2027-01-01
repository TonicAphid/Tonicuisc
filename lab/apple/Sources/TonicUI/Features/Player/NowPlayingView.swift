import SwiftUI
import TonicCore
import TonicDesign

/// 全屏播放页，照着 Apple Music 的「正在播放」做。
///
/// 左右两页：左控制、右歌词，横向翻页——所以这里没有「歌词」按钮。
struct NowPlayingView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    /// 播放列表（队列）弹层。
    @State private var showQueue = false
    /// 右上角「…」外观与歌词样式设置弹层。
    @State private var showStyleSheet = false
    @AppStorage(LyricsDisplayKeys.coverStyle) private var coverStyleRaw = PlayerCoverStyle.square.rawValue

    private var coverStyle: PlayerCoverStyle {
        PlayerCoverStyle(rawValue: coverStyleRaw) ?? .square
    }
    /// 手指正按在进度条上。拖进度条时要锁住横向翻页和下拉关闭，不然手稍微一斜页面就被带走了。
    @State private var isScrubbing = false
    /// 手指正在竖向拖动歌词。配合歌词页原生 pan 手势，同时锁住横向翻页，防止斜滑时外层晃动。
    @State private var isLyricsDragging = false
    /// 上一首 / 下一首点击计数，用于驱动方向轻推回弹动画。
    @State private var previousTapCount = 0
    @State private var nextTapCount = 0

    /// 横向翻页现在停在哪一页。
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
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // 背景跟着封面走（和 Apple Music 一样）；浮在彩色背景上的字必须是白的，所以整页固定深色
        .background { ArtworkBackdrop(url: session.player.current?.coverURL) }
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 340, minHeight: 520)
        // 歌词页上竖着滑是在翻歌词，不能同时把整个播放页下拉关掉：
        // 歌词页内部已由原生 UIPanGestureRecognizer 拦截竖滑，这里同步兜底禁止手势关闭；
        // 歌词页仍然可以用左上角的 ⌄ 关闭，或者翻回控制页再下滑。
        .interactiveDismissDisabled(page == .lyrics || isScrubbing || isLyricsDragging)
        .sheet(isPresented: $showQueue) {
            QueueSheet()
        }
        .sheet(isPresented: $showStyleSheet) {
            PlayerStyleSheet()
        }
        .task(id: session.player.current?.id) {
            // AppSession.onCurrentSongChanged 已全局自动加载歌词与预取下一首；
            // 这里保留一次轻量调用作为打开播放页时的失败兜底重试。
            if let id = session.player.current?.id {
                session.lyrics.load(songID: id)
            }
        }
    }

    private var topBar: some View {
        ZStack {
            // 居中下拉指示条：点按可直接收起播放页
            Button {
                dismiss()
            } label: {
                Capsule()
                    .fill(Color.white.opacity(0.32))
                    .frame(width: 38, height: 5)
                    .frame(width: 120, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.92))
            .accessibilityLabel("关闭播放页")

            // 右上角「…」更多按钮：切换封面样式（方块 / 网易云黑胶 / 主题色唱机）与 12 套歌词样式
            HStack {
                Spacer()
                Button {
                    TonicHaptics.tap()
                    showStyleSheet = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 34, height: 34)
                        .tonicGlass(in: Circle(), interactive: true)
                        .contentShape(Circle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))
                .accessibilityLabel("外观与歌词样式")
            }
            .padding(.trailing, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    // MARK: - 左控制 / 右歌词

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
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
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
        let artSize = min(max(width - 76, 140), 320)
        // 「准备中」也算在播：切歌时封面不要先缩一下再弹回来
        let isActive = session.player.isPlaying || session.player.isPreparing

        return VStack(spacing: 0) {
            Spacer(minLength: 8)

            // 支持方块 / 网易云黑胶 / 主题色唱机三种封面样式，实时切换
            PlayerCoverView(
                url: song.coverURL,
                size: artSize,
                isPlaying: session.player.isPlaying,
                isActive: isActive,
                style: coverStyle
            )

            Spacer(minLength: 24)

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.name)
                        .font(.system(size: 22, weight: .bold))
                        .lineLimit(2)
                    Text(song.artistLine)
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                let liked = session.library.isLiked(song)
                Button {
                    TonicHaptics.tap()
                    Task { await session.library.toggle(.like, song: song) }
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(liked ? TonicColor.like : .white.opacity(0.75))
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
            transport
            bottomActions

            Spacer(minLength: 6)
        }
        .padding(.horizontal, 30)
    }

    /// 底部四键：播放模式、歌词、睡眠定时、播放列表。
    private var bottomActions: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(TonicColor.separator.opacity(0.3))
                .frame(height: 0.5)
                .padding(.top, 10)

            HStack(spacing: 2) {
                Button {
                    TonicHaptics.tap()
                    session.cyclePlaybackMode()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: session.player.mode.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .contentTransition(.symbolEffect(.replace.offUp.byLayer, options: .speed(2.8)))
                        Text(session.player.mode.title)
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.90))
                .accessibilityHint("点按切换播放模式")
                .animation(.snappy(duration: 0.2), value: session.player.mode)

                Button {
                    TonicHaptics.tap()
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        page = .lyrics
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 15, weight: .medium))
                        Text("歌词")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.90))
                .accessibilityHint("切换到动态歌词页")

                sleepTimerMenu

                Button {
                    TonicHaptics.tap()
                    showQueue = true
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 15, weight: .medium))
                        Text("列表")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.90))
            }
            .foregroundStyle(.secondary)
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
            VStack(spacing: 3) {
                Image(systemName: active ? "moon.zzz.fill" : "moon.zzz")
                    .font(.system(size: 15, weight: .medium))
                Text(sleepTimerLabel)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(active ? TonicColor.accent : Color.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("睡眠定时")
    }

    private var sleepTimerLabel: String {
        switch session.player.sleepTimer {
        case .off:
            return "定时"
        case .endOfTrack:
            return "本首后"
        case .until:
            let sec = session.player.sleepTimerRemainingSeconds ?? 0
            let mins = max((sec + 59) / 60, 1)
            return "\(mins)分"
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
                TonicSkipGlyph(direction: .backward, size: 30, weight: .regular, trigger: previousTapCount)
                    .foregroundStyle(.white)
                    .frame(width: 60, height: 60)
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
                TonicSkipGlyph(direction: .forward, size: 30, weight: .regular, trigger: nextTapCount)
                    .foregroundStyle(.white)
                    .frame(width: 60, height: 60)
                    .contentShape(Circle())
            }
            .accessibilityLabel("下一首")
        }
        .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.84, highlightCircle: true))
        .padding(.vertical, 8)
    }
}

// MARK: - 歌词页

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
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .ready:
                    if lyricStyle == .classic {
                        // 「普通」= 原版 Tonicuisc 完整 Apple Music 级联滚动与逐字扫光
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
                        // 其余 11 套走全新独立舞台动态渲染引擎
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
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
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
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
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
                        .foregroundStyle(hasOffset ? .primary : .secondary)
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
                        .foregroundStyle(.secondary)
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

    /// 小封面 + 歌名 / 歌手，左对齐。和 Apple Music 的歌词页一样：封面缩到左上角，歌词占满下面。
    private func header(_ song: Song) -> some View {
        HStack(spacing: 12) {
            AsyncCover(url: song.coverURL, size: 48)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.name)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Text(song.singers)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { onReturnToControls() }
        .padding(.horizontal, 30)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

/// 歌词页「译」/「拼」独立徽章贴图：开启时为实心白底深色字（清晰高亮），关闭时为半透明描边框。
private struct LyricBadgeGlyph: View {
    let character: String
    let active: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(character)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(active ? Color.black.opacity(0.88) : Color.white.opacity(0.68))
            .frame(width: 22, height: 22)
            .background {
                if active {
                    shape.fill(Color.white.opacity(0.95))
                } else {
                    shape.strokeBorder(Color.white.opacity(0.55), lineWidth: 1.4)
                }
            }
            .animation(.snappy(duration: 0.16), value: active)
    }
}

// MARK: - 播放列表

/// 队列里按实际播放顺序排（随机模式下就是打乱后的顺序），点一行直接跳过去。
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
            List(songs) { song in
                row(song)
                    .listRowBackground(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard session.player.current?.id != song.id else { return }
                        session.player.play(song)
                    }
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

    private func row(_ song: Song) -> some View {
        let isCurrent = session.player.current?.id == song.id

        return HStack(spacing: 10) {
            AsyncCover(url: song.coverURL, size: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.name)
                    .font(.callout.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? TonicColor.accent : Color.primary)
                    .lineLimit(1)
                Text(song.singers)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isCurrent {
                Image(systemName: session.player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                    .font(.caption)
                    .foregroundStyle(TonicColor.accent)
            }
        }
        .padding(.vertical, 4)
    }
}
