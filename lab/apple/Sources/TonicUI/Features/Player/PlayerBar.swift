import SwiftUI
import TonicCore
import TonicDesign

/// 宽屏（iPad / macOS）底部悬浮胶囊播放条，适配液态玻璃。
/// 没有在播的歌时返回空视图，`safeAreaInset` 就不会占位。
struct PlayerBar: View {
    @Environment(AppSession.self) private var session
    @Environment(\.openNowPlaying) private var openNowPlaying
    @State private var previousTapCount = 0
    @State private var nextTapCount = 0

    var body: some View {
        if let song = session.player.current {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    AsyncCover(url: song.coverURL, size: TonicMetrics.miniCoverSize)
                        .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.name)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Text(song.singers)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 10)
                }
                .contentShape(Rectangle())
                .onTapGesture { openNowPlaying?() }

                Button {
                    TonicHaptics.tap()
                    previousTapCount += 1
                    session.player.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 14))
                        .symbolEffect(.bounce, options: .speed(3.2), value: previousTapCount)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.82, highlightCircle: true))
                .help("上一首")

                Button {
                    TonicHaptics.tap()
                    session.player.togglePlayPause()
                } label: {
                    Group {
                        if session.player.isPreparing {
                            ProgressView().controlSize(.small)
                        } else {
                            TonicPlayPauseGlyph(isPlaying: session.player.isPlaying, size: 16)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .background(TonicColor.accentSoft, in: Circle())
                    .foregroundStyle(TonicColor.accent)
                    .contentShape(Circle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.84))

                Button {
                    TonicHaptics.tap()
                    nextTapCount += 1
                    session.player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 14))
                        .symbolEffect(.bounce, options: .speed(3.2), value: nextTapCount)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.82, highlightCircle: true))
                .help("下一首")
            }
            .foregroundStyle(.primary)
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .frame(height: 58)
            .overlay(alignment: .bottom) {
                progressLine
                    .padding(.horizontal, 26)
                    .padding(.bottom, 3)
            }
            .tonicGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
            .frame(maxWidth: 680)
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// 内嵌在胶囊底缘的极细进度条：底槽、已缓冲、已播放。
    private var progressLine: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(Color.primary.opacity(0.24))
                    .frame(width: max(width * session.player.bufferedProgress, 0))
                Capsule()
                    .fill(Color.primary.opacity(0.78))
                    .frame(width: max(width * session.player.progress, 0))
            }
        }
        .frame(height: 2.5)
    }
}
