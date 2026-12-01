import SwiftUI
import TonicCore
import TonicDesign

/// 一行歌曲。
///
/// 刻意不用 `Button` 包整行：`List` 里每个 `Button` 都会拿到行选中的高亮，
/// 而这里只想要「点一下播放」，红心还得是独立热区。所以用 `onTapGesture`
/// + `contentShape` 来扩大点击区域。
struct SongRow: View {
    let song: Song
    var isCurrent: Bool = false
    var isPlaying: Bool = false
    var isLiked: Bool = false
    var showsCover: Bool = true
    var onPlay: () -> Void
    var onToggleLike: () -> Void

    var body: some View {
        // 先落到 String 再交给 .help()：直接传三目里的字符串字面量会在
        // `LocalizedStringKey` 和 `StringProtocol` 两个重载之间摇摆。
        let likeTip: String = isLiked ? "取消喜欢" : "喜欢"

        HStack(spacing: TonicMetrics.rowSpacing) {
            if showsCover {
                AsyncCover(url: song.coverURL, size: TonicMetrics.coverSize)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(song.name)
                    .font(TonicFont.trackTitle)
                    .foregroundStyle(isCurrent ? TonicColor.accent : Color.primary)
                    .lineLimit(1)
                Text(song.subtitle)
                    .font(TonicFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isCurrent && isPlaying {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(TonicColor.accent)
            } else if !song.duration.isEmpty {
                Text(song.duration)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }

            Button(action: onToggleLike) {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 14))
                    .foregroundStyle(isLiked ? TonicColor.like : Color.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(likeTip)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
    }
}
