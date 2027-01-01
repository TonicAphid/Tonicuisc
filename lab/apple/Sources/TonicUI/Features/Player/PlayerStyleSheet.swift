import SwiftUI
import TonicDesign

/// 播放页右上角「…」更多面板：支持实时切换封面样式（方块 / 网易云黑胶 / 主题色唱机黑胶）
/// 以及 12 套独立动态歌词样式（4×3 网格）。
struct PlayerStyleSheet: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(LyricsDisplayKeys.coverStyle) private var coverStyleRaw = PlayerCoverStyle.square.rawValue
    @AppStorage(LyricsDisplayKeys.lyricStyle) private var lyricStyleRaw = LyricVisualStyle.classic.rawValue

    private var coverStyle: PlayerCoverStyle {
        PlayerCoverStyle(rawValue: coverStyleRaw) ?? .square
    }

    private var lyricStyle: LyricVisualStyle {
        LyricVisualStyle(rawValue: lyricStyleRaw) ?? .classic
    }

    private let lyricColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // MARK: 封面样式
                    VStack(alignment: .leading, spacing: 12) {
                        Text("封面样式")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            ForEach(PlayerCoverStyle.allCases) { item in
                                let selected = item == coverStyle
                                Button {
                                    TonicHaptics.tap()
                                    withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                                        coverStyleRaw = item.rawValue
                                    }
                                } label: {
                                    VStack(spacing: 8) {
                                        Image(systemName: item.symbol)
                                            .font(.system(size: 22, weight: .semibold))
                                        Text(item.title)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(selected ? Color.black : Color.white.opacity(0.88))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(selected ? Color.white : Color.white.opacity(0.08))
                                    )
                                }
                                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.94))
                            }
                        }
                    }

                    // MARK: 歌词样式（4×3 网格）
                    VStack(alignment: .leading, spacing: 12) {
                        Text("歌词样式")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        LazyVGrid(columns: lyricColumns, spacing: 10) {
                            ForEach(LyricVisualStyle.allCases) { style in
                                let selected = style == lyricStyle
                                Button {
                                    TonicHaptics.tap()
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                        lyricStyleRaw = style.rawValue
                                    }
                                } label: {
                                    Text(style.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(selected ? Color.black : Color.white.opacity(0.88))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 13)
                                        .background(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(selected ? Color.white : Color.white.opacity(0.08))
                                        )
                                }
                                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.93))
                            }
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.white.opacity(0.05))
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(TonicColor.canvas)
            .navigationTitle("外观与样式")
            .tonicInlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }
}
