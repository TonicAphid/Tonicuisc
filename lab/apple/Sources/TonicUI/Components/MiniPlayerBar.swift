import SwiftUI
import TonicCore
import TonicDesign

/// iPhone 迷你播放器：极简悬浮黑曜石/液态玻璃条，底缘内嵌琥珀金细进度线。
struct MiniPlayerBar: View {
    @Environment(AppSession.self) private var session

    private var isLegacySurface: Bool {
        TonicSurfaceTier.current == .acrylic
    }

    var body: some View {
        VStack(spacing: 0) {
            if let song = session.player.current {
                MiniPlayerCapsule(song: song, isLegacySurface: isLegacySurface)
                    .padding(.horizontal, isLegacySurface ? 12 : 16)
                    .padding(.top, isLegacySurface ? 4 : 0)
                    .padding(.bottom, isLegacySurface ? 8 : 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(TonicMotion.smooth, value: session.player.current?.id)
    }
}

private struct MiniPlayerCapsule: View {
    @Environment(AppSession.self) private var session
    @Environment(\.openNowPlaying) private var openNowPlaying
    let song: Song
    let isLegacySurface: Bool

    var body: some View {
        if isLegacySurface {
            let shape = RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius, style: .continuous)
            MiniPlayerRowContent(
                song: song,
                compact: false,
                squareCover: true,
                onOpenNowPlaying: { openNowPlaying?() }
            )
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 56)
            .overlay(alignment: .bottom) {
                miniProgressLine
                    .padding(.horizontal, 12)
                    .padding(.bottom, 2)
            }
            .tonicAcrylic(in: shape)
            .contentShape(shape)
        } else {
            MiniPlayerRowContent(
                song: song,
                compact: false,
                squareCover: false,
                onOpenNowPlaying: { openNowPlaying?() }
            )
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .frame(height: 54)
            .tonicGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
        }
    }

    private var miniProgressLine: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(TonicColor.accent)
                    .frame(width: max(width * session.player.progress, 0))
            }
        }
        .frame(height: 2)
    }
}

#if !os(macOS) && compiler(>=6.2)
@available(iOS 26.0, *)
struct TabMiniPlayerAccessory: View {
    @Environment(AppSession.self) private var session
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.openNowPlaying) private var openNowPlaying

    var body: some View {
        if let song = session.player.current {
            MiniPlayerRowContent(
                song: song,
                compact: placement == .inline,
                onOpenNowPlaying: { openNowPlaying?() }
            )
            .padding(.horizontal, placement == .inline ? 8 : 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Capsule())
        }
    }
}
#endif

private struct MiniPlayerRowContent: View {
    @Environment(AppSession.self) private var session
    let song: Song
    let compact: Bool
    var squareCover: Bool = false
    var onOpenNowPlaying: () -> Void = {}
    @State private var previousTapCount = 0
    @State private var nextTapCount = 0

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            HStack(spacing: compact ? 6 : 10) {
                if squareCover {
                    AsyncCover(url: song.coverURL, size: 38)
                } else {
                    AsyncCover(url: song.coverURL, size: compact ? 28 : 36, showsHairline: false)
                        .clipShape(Circle())
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(song.name)
                        .font(.system(size: compact ? 13 : 14, weight: .semibold))
                        .foregroundStyle(TonicColor.inkPrimary)
                        .lineLimit(1)
                    if !compact {
                        Text(song.singers)
                            .font(.system(size: 11.5))
                            .foregroundStyle(TonicColor.inkSecondary)
                            .lineLimit(1)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture { onOpenNowPlaying() }

            TonicGlassGroup(spacing: compact ? 2 : 4) {
                HStack(spacing: compact ? 2 : 4) {
                    Button {
                        TonicHaptics.tap()
                        previousTapCount += 1
                        session.player.previous()
                    } label: {
                        TonicSkipGlyph(
                            direction: .backward,
                            size: compact ? 12 : 14,
                            weight: .regular,
                            trigger: previousTapCount
                        )
                        .foregroundStyle(TonicColor.inkPrimary)
                        .frame(width: compact ? 28 : 32, height: 32)
                        .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.84, highlightCircle: true))
                    .accessibilityLabel("上一首")
                    .help("上一首")

                    Button {
                        TonicHaptics.tap()
                        session.player.togglePlayPause()
                    } label: {
                        Group {
                            if session.player.isPreparing {
                                ProgressView().controlSize(.small)
                            } else {
                                TonicPlayPauseGlyph(
                                    isPlaying: session.player.isPlaying,
                                    size: compact ? 15 : 18,
                                    weight: .regular
                                )
                            }
                        }
                        .foregroundStyle(TonicColor.inkPrimary)
                        .frame(width: compact ? 30 : 34, height: 34)
                        .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.84, highlightCircle: true))
                    .accessibilityLabel(session.player.isPlaying ? "暂停" : "播放")

                    Button {
                        TonicHaptics.tap()
                        nextTapCount += 1
                        session.player.next()
                    } label: {
                        TonicSkipGlyph(
                            direction: .forward,
                            size: compact ? 12 : 14,
                            weight: .regular,
                            trigger: nextTapCount
                        )
                        .foregroundStyle(TonicColor.inkPrimary)
                        .frame(width: compact ? 28 : 32, height: 32)
                        .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.84, highlightCircle: true))
                    .accessibilityLabel("下一首")
                    .help("下一首")
                }
            }
        }
        .foregroundStyle(TonicColor.inkPrimary)
    }
}
