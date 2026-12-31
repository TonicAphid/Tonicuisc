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

/// 封面上的四根动态音柱：接入 `AudioPlayer` 实时四频段能量（低音 / 中低频 / 人声中高频 / 高频），
/// 以垂直中心为基准向**上下双向**对称伸缩，真实跟随音乐鼓点与旋律起伏；
/// 暂停时平滑收缩成四颗圆点（3×3 Capsule）。
private struct PlayingBarsIndicator: View {
    @Environment(AppSession.self) private var session
    let isPlaying: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let h = barHeights(at: context.date.timeIntervalSinceReferenceDate)
            HStack(alignment: .center, spacing: 2.2) {
                bar(height: h.0)
                bar(height: h.1)
                bar(height: h.2)
                bar(height: h.3)
            }
            .frame(height: 22, alignment: .center)
            // 仅在播放 ↔ 暂停状态切换时启用平滑过渡（让四根柱子丝滑缩成四颗点 / 展开），
            // 播放中由 30Hz 实时音频包络直接驱动，不叠多余动画延迟。
            .animation(.spring(response: 0.36, dampingFraction: 0.80), value: isPlaying)
        }
    }

    private func barHeights(at t: TimeInterval) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        guard isPlaying else {
            return (2.8, 2.8, 2.8, 2.8)
        }
        if let (b0, b1, b2, b3) = session.player.currentAudioLevels() {
            return (
                2.8 + 19.2 * CGFloat(b0),
                2.8 + 19.2 * CGFloat(b1),
                2.8 + 19.2 * CGFloat(b2),
                2.8 + 19.2 * CGFloat(b3)
            )
        }
        // 刚起播或音轨尚未返回 PCM 的极短过渡期内，给极轻的呼吸起伏避免僵死
        return (
            3.5 + 4.0 * CGFloat(0.5 + 0.5 * sin(t * 4.2)),
            4.0 + 4.5 * CGFloat(0.5 + 0.5 * sin(t * 5.0 + 1.0)),
            3.8 + 4.2 * CGFloat(0.5 + 0.5 * sin(t * 4.6 + 2.0)),
            3.2 + 3.6 * CGFloat(0.5 + 0.5 * sin(t * 3.8 + 3.0))
        )
    }

    private func bar(height: CGFloat) -> some View {
        Capsule()
            .fill(.white)
            .frame(width: 2.8, height: height)
    }
}
