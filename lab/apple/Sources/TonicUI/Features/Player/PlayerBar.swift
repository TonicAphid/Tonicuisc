import SwiftUI
import TonicCore
import TonicDesign

/// 宽屏（iPad / macOS）底部悬浮播放条：干练方角封套 + 琥珀金进度细线 + 紧凑播控。
struct PlayerBar: View {
    @Environment(AppSession.self) private var session
    @Environment(\.openNowPlaying) private var openNowPlaying
    @State private var previousTapCount = 0
    @State private var nextTapCount = 0

    var body: some View {
        if let song = session.player.current {
            HStack(spacing: 14) {
                HStack(spacing: 12) {
                    AsyncCover(url: song.coverURL, size: TonicMetrics.miniCoverSize)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(TonicColor.inkPrimary)
                            .lineLimit(1)
                        Text(song.singers)
                            .font(TonicFont.caption)
                            .foregroundStyle(TonicColor.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 10)
                }
                .contentShape(Rectangle())
                .onTapGesture { openNowPlaying?() }

                HStack(spacing: 4) {
                    Button {
                        TonicHaptics.tap()
                        previousTapCount += 1
                        session.player.previous()
                    } label: {
                        TonicSkipGlyph(direction: .backward, size: 13, trigger: previousTapCount)
                            .foregroundStyle(TonicColor.inkPrimary)
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.84, highlightCircle: true))
                    .help("上一首")

                    Button {
                        TonicHaptics.tap()
                        session.player.togglePlayPause()
                    } label: {
                        Group {
                            if session.player.isPreparing {
                                ProgressView().controlSize(.small)
                            } else {
                                TonicPlayPauseGlyph(isPlaying: session.player.isPlaying, size: 15, weight: .semibold)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(TonicColor.accent, in: Circle())
                        .foregroundStyle(TonicColor.accentForeground)
                        .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.86))

                    Button {
                        TonicHaptics.tap()
                        nextTapCount += 1
                        session.player.next()
                    } label: {
                        TonicSkipGlyph(direction: .forward, size: 13, trigger: nextTapCount)
                            .foregroundStyle(TonicColor.inkPrimary)
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.84, highlightCircle: true))
                    .help("下一首")
                }
            }
            .foregroundStyle(TonicColor.inkPrimary)
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .frame(height: TonicMetrics.playerBarHeight)
            .overlay(alignment: .bottom) {
                progressLine
                    .padding(.horizontal, 22)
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

    private var progressLine: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.10))
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: max(width * session.player.bufferedProgress, 0))
                Capsule()
                    .fill(TonicColor.accent)
                    .frame(width: max(width * session.player.progress, 0))
            }
        }
        .frame(height: 2)
    }
}
