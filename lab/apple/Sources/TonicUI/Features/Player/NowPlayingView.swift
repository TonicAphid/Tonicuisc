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
        .background(TonicColor.canvas)
        .frame(minWidth: 340, minHeight: 520)
        // 歌词页上竖着滑是在翻歌词，不能同时把整个播放页下拉关掉：
        // 歌词是自己做的拖拽，不是 ScrollView，sheet 的下滑手势会一起响应。
        // 歌词页仍然可以用左上角的 ⌄ 关闭，或者翻回控制页再下滑。
        .interactiveDismissDisabled(page == .lyrics)
        .sheet(isPresented: $showQueue) {
            QueueSheet()
        }
        .task(id: session.player.current?.id) {
            if let id = session.player.current?.id {
                session.lyrics.load(songID: id)
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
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
                    LyricsPane()
                        .frame(width: size.width, height: size.height)
                        .id(Page.lyrics)
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $page)
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
        }
    }

    private func controls(_ song: Song, width: CGFloat) -> some View {
        let artSize = min(max(width - 76, 140), 320)

        return VStack(spacing: 0) {
            Spacer(minLength: 8)

            AsyncCover(url: song.coverURL, size: artSize)
                .shadow(color: .black.opacity(0.22), radius: 26, y: 14)

            Spacer(minLength: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text(song.name)
                    .font(.system(size: 22, weight: .bold))
                    .lineLimit(2)
                Text(song.artistLine)
                    .font(.system(size: 19))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 18)

            progress
            transport
            bottomActions

            Spacer(minLength: 6)
        }
        .padding(.horizontal, 30)
    }

    /// 底部这行是控制页原来空着的地方：左边切播放模式，右边打开播放列表。
    private var bottomActions: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(TonicColor.separator.opacity(0.3))
                .frame(height: 0.5)
                .padding(.top, 10)

            HStack(spacing: 4) {
                Button {
                    session.cyclePlaybackMode()
                } label: {
                    Label(session.player.mode.title, systemImage: session.player.mode.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("点按切换播放模式")
                .animation(.easeInOut(duration: 0.16), value: session.player.mode)

                Button {
                    showQueue = true
                } label: {
                    Label("播放列表", systemImage: "list.bullet")
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(.secondary)
        }
    }

    private var progress: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(Color.primary.opacity(0.24))
                        .frame(width: max(proxy.size.width * session.player.bufferedProgress, 0), height: 4)
                        .frame(maxHeight: .infinity, alignment: .center)
                }
                .allowsHitTesting(false)

                Slider(
                    value: Binding(
                        get: { session.player.elapsed },
                        set: { session.player.seek(to: $0) }
                    ),
                    in: 0...max(session.player.duration, 1)
                )
                .tint(.primary)
            }

            HStack {
                Text(TimeFormat.clock(session.player.elapsed))
                Spacer()
                Text(TimeFormat.clock(session.player.duration))
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    private var transport: some View {
        HStack(spacing: 54) {
            Button {
                session.player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 29))
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
            }

            Button {
                session.player.togglePlayPause()
            } label: {
                Group {
                    if session.player.isPreparing {
                        ProgressView()
                            .controlSize(.regular)
                    } else {
                        PlayPauseGlyph(isPlaying: session.player.isPlaying, size: 40)
                    }
                }
                .frame(width: 64, height: 64)
                .contentShape(Rectangle())
            }

            Button {
                session.player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 29))
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(PressableButtonStyle())
        .padding(.vertical, 8)
    }
}

/// 播放 / 暂停图标。两个符号叠着做交叉淡入，直接换会「啪」地跳一下。
private struct PlayPauseGlyph: View {
    let isPlaying: Bool
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Image(systemName: "play.fill")
                .opacity(isPlaying ? 0 : 1)
            Image(systemName: "pause.fill")
                .opacity(isPlaying ? 1 : 0)
        }
        .font(.system(size: size))
        .animation(.easeInOut(duration: 0.16), value: isPlaying)
    }
}

/// 按下时缩一下：`.plain` 在 iOS 上完全没有反馈，点了像没点上。
private struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

// MARK: - 歌词页

private struct LyricsPane: View {
    @Environment(AppSession.self) private var session

    var body: some View {
        if let song = session.player.current {
            VStack(alignment: .leading, spacing: 0) {
                header(song)

                switch session.lyrics.state {
                case .idle, .loading:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .unavailable(let message):
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .ready:
                    LyricsScroller(
                        timeline: session.lyrics.timeline,
                        player: session.player
                    )
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Button {
                    session.player.togglePlayPause()
                } label: {
                    PlayPauseGlyph(isPlaying: session.player.isPlaying, size: 19)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.trailing, 22)
                .padding(.bottom, 18)
            }
        }
    }

    /// 歌名 + 下一行作者，左对齐。
    private func header(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(song.name)
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
            Text(song.singers)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 30)
        .padding(.top, 8)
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
