import SwiftUI
import TonicCore
import TonicDesign

/// 一行歌曲。
///
/// 左侧主区域使用自定义按压反馈按钮（带轻微缩放与柔和底色高亮），
/// 右侧红心作为独立按钮，互不抢热区，也不触发 List 整行灰块选中态。
struct SongRow: View {
    let song: Song
    var isCurrent: Bool = false
    var isPlaying: Bool = false
    var isLiked: Bool = false
    var showsCover: Bool = true
    var onPlay: () -> Void
    var onToggleLike: () -> Void

    var body: some View {
        let likeTip: String = isLiked ? "取消喜欢" : "喜欢"

        HStack(spacing: TonicMetrics.rowSpacing) {
            Button(action: onPlay) {
                HStack(spacing: TonicMetrics.rowSpacing) {
                    if showsCover {
                        ZStack {
                            AsyncCover(url: song.coverURL, size: TonicMetrics.coverSize)
                                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)

                            if isCurrent {
                                RoundedRectangle(cornerRadius: TonicMetrics.coverSize * 0.18, style: .continuous)
                                    .fill(Color.black.opacity(0.45))
                                    .frame(width: TonicMetrics.coverSize, height: TonicMetrics.coverSize)

                                PlayingBarsIndicator(isPlaying: isPlaying)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.name)
                            .font(TonicFont.trackTitle)
                            .foregroundStyle(isCurrent ? TonicColor.accent : Color.primary)
                            .lineLimit(1)
                        Text(song.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if !song.duration.isEmpty {
                        Text(song.duration)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SongRowPressStyle())

            Button(action: onToggleLike) {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isLiked ? TonicColor.like : Color.secondary.opacity(0.75))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, options: .speed(2.0), value: isLiked)
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.78))
            .help(likeTip)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrent ? TonicColor.accentSoft.opacity(0.55) : Color.clear)
        )
        .padding(.horizontal, -6)
    }
}

/// 列表行按压反馈：轻触微缩 + 淡背景，手感像原生音乐 App。
private struct SongRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 封面上的三根动态音柱：播放时柔和跳动，暂停时静止收低。
private struct PlayingBarsIndicator: View {
    let isPlaying: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.5) {
                bar(height: isPlaying ? 5 + 11 * abs(sin(t * 5.2)) : 5)
                bar(height: isPlaying ? 5 + 12 * abs(sin(t * 6.4 + 1.1)) : 9)
                bar(height: isPlaying ? 5 + 10 * abs(sin(t * 4.7 + 2.2)) : 6)
            }
            .frame(height: 17, alignment: .bottom)
        }
    }

    private func bar(height: CGFloat) -> some View {
        Capsule()
            .fill(.white)
            .frame(width: 3, height: height)
    }
}
