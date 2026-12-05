import SwiftUI
import TonicCore
import TonicDesign

/// 底部播放条。没有在播的歌时返回空视图，`safeAreaInset` 就不会占位。
struct PlayerBar: View {
    @Environment(AppSession.self) private var session
    @State private var showNowPlaying = false

    var body: some View {
        if let song = session.player.current {
            VStack(spacing: 0) {
                progressLine

                HStack(spacing: 12) {
                    AsyncCover(url: song.coverURL, size: TonicMetrics.miniCoverSize)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.name)
                            .font(.callout)
                            .lineLimit(1)
                        Text(song.singers)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button {
                        session.player.previous()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 14))
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("上一首")

                    Button {
                        session.player.togglePlayPause()
                    } label: {
                        Group {
                            if session.player.isPreparing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: session.player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 16))
                            }
                        }
                        .frame(width: 34, height: 34)
                        .background(TonicColor.accentSoft, in: Circle())
                        .foregroundStyle(TonicColor.accent)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        session.player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 14))
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("下一首")
                }
                .padding(.horizontal, 14)
                .frame(height: TonicMetrics.playerBarHeight)
            }
            .background(TonicColor.surface)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(TonicColor.separator.opacity(0.6))
                    .frame(height: 0.5)
            }
            .contentShape(Rectangle())
            .onTapGesture { showNowPlaying = true }
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView()
            }
        }
    }

    /// 三截：底槽、已缓冲（灰）、已播放（品牌色）。
    private var progressLine: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(TonicColor.separator.opacity(0.3))
                Rectangle()
                    .fill(Color.primary.opacity(0.18))
                    .frame(width: max(width * session.player.bufferedProgress, 0))
                Rectangle()
                    .fill(TonicColor.accent)
                    .frame(width: max(width * session.player.progress, 0))
            }
        }
        .frame(height: 3)
    }
}
