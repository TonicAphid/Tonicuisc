import SwiftUI
import TonicCore
import TonicDesign

/// iPhone 上的迷你播放器：悬浮在标签栏上方的液态玻璃胶囊（iOS 18–26.0 兜底形态；
/// iOS 26.1+ 在 `AppShell` 中直接接入系统原生 `.tabViewBottomAccessory`，滚动时自动与底栏融合）。
struct MiniPlayerBar: View {
    @Environment(AppSession.self) private var session

    var body: some View {
        VStack(spacing: 0) {
            if let song = session.player.current {
                MiniPlayerCapsule(song: song)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: session.player.current?.id)
    }
}

/// 胶囊式悬浮迷你播放器（适配液态玻璃）。
private struct MiniPlayerCapsule: View {
    @Environment(\.openNowPlaying) private var openNowPlaying
    let song: Song

    var body: some View {
        MiniPlayerRowContent(song: song, compact: false)
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .frame(height: 54)
            .tonicGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
            .onTapGesture { openNowPlaying?() }
    }
}

#if !os(macOS) && compiler(>=6.2)
/// iOS 26.1+ 原生 `TabView.tabViewBottomAccessory` 内容。
///
/// 系统会自动把它包进与底栏同源的液态玻璃胶囊；页面下滚标签栏收起时，
/// 通过 `tabViewBottomAccessoryPlacement` 自动切到 `.inline` 紧凑布局并排贴合在底栏旁，
/// 同时保留上一首 / 播放暂停 / 下一首完整控键。
@available(iOS 26.0, *)
struct TabMiniPlayerAccessory: View {
    @Environment(AppSession.self) private var session
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.openNowPlaying) private var openNowPlaying

    var body: some View {
        if let song = session.player.current {
            MiniPlayerRowContent(song: song, compact: placement == .inline)
                .padding(.horizontal, placement == .inline ? 8 : 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
                .onTapGesture { openNowPlaying?() }
        }
    }
}
#endif

/// 迷你播放器内部行布局：展开态与折叠 `.inline` 态均保留封面 + 歌名 + 上一首 / 播放暂停 / 下一首。
private struct MiniPlayerRowContent: View {
    @Environment(AppSession.self) private var session
    let song: Song
    let compact: Bool
    @State private var previousTapCount = 0
    @State private var nextTapCount = 0

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            AsyncCover(url: song.coverURL, size: compact ? 28 : 36)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 1) {
                Text(song.name)
                    .font(.system(size: compact ? 13 : 14, weight: .semibold))
                    .lineLimit(1)
                if !compact {
                    Text(song.singers)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            TonicGlassGroup(spacing: compact ? 2 : 4) {
                HStack(spacing: compact ? 2 : 4) {
                    Button {
                        previousTapCount += 1
                        session.player.previous()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: compact ? 13 : 15, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.primary.opacity(0.80))
                            .symbolEffect(.bounce, options: .speed(2.0), value: previousTapCount)
                            .frame(width: compact ? 28 : 34, height: 34)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.82, highlightCircle: true))
                    .help("上一首")

                    Button {
                        session.player.togglePlayPause()
                    } label: {
                        Group {
                            if session.player.isPreparing {
                                ProgressView().controlSize(.small)
                            } else {
                                TonicPlayPauseGlyph(
                                    isPlaying: session.player.isPlaying,
                                    size: compact ? 16 : 19,
                                    weight: .semibold
                                )
                            }
                        }
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.primary)
                        .frame(width: compact ? 30 : 36, height: 36)
                        .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.82, highlightCircle: true))

                    Button {
                        nextTapCount += 1
                        session.player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: compact ? 13 : 15, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.primary.opacity(0.80))
                            .symbolEffect(.bounce, options: .speed(2.0), value: nextTapCount)
                            .frame(width: compact ? 28 : 34, height: 34)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.82, highlightCircle: true))
                    .help("下一首")
                }
            }
        }
        .foregroundStyle(.primary)
    }
}
