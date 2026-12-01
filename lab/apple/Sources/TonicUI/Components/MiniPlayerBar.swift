import SwiftUI
import TonicCore
import TonicDesign

/// iPhone 上的迷你播放器：浮在系统标签栏上方的一块玻璃卡片。
///
/// 标签栏本身交回给系统 `TabView`——iOS 26 上它就是原生液态玻璃，还自带
/// 「跟着页面滚动收起 / 展开」的两态切换（以前这里手画了一条，永远只有一态）。
/// 这里只留下 Apple Music 那条「正在播放」。
struct MiniPlayerBar: View {
    @Environment(AppSession.self) private var session

    var body: some View {
        VStack(spacing: 0) {
            if let song = session.player.current {
                MiniPlayerCard(song: song)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: session.player.current?.id)
    }
}

extension View {
    /// 把迷你播放器贴在标签栏上方；没在播放时高度为 0，不占位。
    func miniPlayerInset() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayerBar() }
    }
}

private struct MiniPlayerCard: View {
    @Environment(AppSession.self) private var session
    let song: Song

    @State private var showNowPlaying = false

    private let radius: CGFloat = 20

    var body: some View {
        HStack(spacing: 10) {
            AsyncCover(url: song.coverURL, size: 38)

            VStack(alignment: .leading, spacing: 1) {
                Text(song.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(song.singers)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                session.player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 13))
                    .frame(width: 30, height: 34)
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
                .contentShape(Circle())
            }
            .buttonStyle(.plain)

            Button {
                session.player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 13))
                    .frame(width: 30, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("下一首")
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .frame(height: 56)
        .tonicGlass(in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .onTapGesture { showNowPlaying = true }
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingView()
        }
    }
}
