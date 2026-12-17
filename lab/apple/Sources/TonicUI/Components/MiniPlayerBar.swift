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
    @Environment(AppSession.self) private var session
    let song: Song

    @State private var showNowPlaying = false

    var body: some View {
        MiniPlayerRowContent(song: song, compact: false)
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .frame(height: 54)
            .tonicGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
            .onTapGesture { showNowPlaying = true }
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView()
            }
    }
}

#if !os(macOS) && compiler(>=6.2)
/// iOS 26.1+ 原生 `TabView.tabViewBottomAccessory` 内容。
///
/// 系统会自动把它包进与底栏同源的液态玻璃胶囊；页面下滚标签栏收起时，
/// 通过 `tabViewBottomAccessoryPlacement` 自动切到 `.inline` 紧凑布局并排贴合在底栏旁，
/// 观感与新版 iOS 原生 Apple Music 一致。
@available(iOS 26.0, *)
struct TabMiniPlayerAccessory: View {
    @Environment(AppSession.self) private var session
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var showNowPlaying = false

    var body: some View {
        if let song = session.player.current {
            MiniPlayerRowContent(song: song, compact: placement == .inline)
                .padding(.horizontal, placement == .inline ? 10 : 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
                .onTapGesture { showNowPlaying = true }
                .sheet(isPresented: $showNowPlaying) {
                    NowPlayingView()
                }
        }
    }
}
#endif

/// 迷你播放器内部行布局：标准胶囊态显示封面 + 歌名歌手 + 三枚控键；
/// 贴合收起底栏的 `.inline` 紧凑态保留封面 + 歌名 + 播放/暂停键，避免拥挤。
private struct MiniPlayerRowContent: View {
    @Environment(AppSession.self) private var session
    let song: Song
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 8 : 10) {
            AsyncCover(url: song.coverURL, size: compact ? 30 : 36)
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

            Spacer(minLength: 4)

            if !compact {
                Button {
                    session.player.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 13))
                        .frame(width: 28, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("上一首")
            }

            Button {
                session.player.togglePlayPause()
            } label: {
                Group {
                    if session.player.isPreparing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: session.player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: compact ? 15 : 16))
                    }
                }
                .frame(width: 32, height: 32)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)

            if !compact {
                Button {
                    session.player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 13))
                        .frame(width: 28, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("下一首")
            }
        }
        .foregroundStyle(.primary)
    }
}
