import SwiftUI
import TonicDesign

/// 播放页外观与样式面板：封面样式（3 种）+ 舞台歌词样式（12 套 4×3 网格）。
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
                VStack(alignment: .leading, spacing: 26) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("COVER STYLE")
                            .tonicEyebrowStyle(color: TonicColor.accent)

                        HStack(spacing: 10) {
                            ForEach(PlayerCoverStyle.allCases) { item in
                                let selected = item == coverStyle
                                Button {
                                    TonicHaptics.tap()
                                    withAnimation(TonicMotion.snappy) {
                                        coverStyleRaw = item.rawValue
                                    }
                                } label: {
                                    VStack(spacing: 8) {
                                        Image(systemName: item.symbol)
                                            .font(.system(size: 20, weight: .medium))
                                        Text(item.title)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(selected ? TonicColor.accentForeground : TonicColor.inkPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background {
                                        RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius, style: .continuous)
                                            .fill(selected ? TonicColor.accent : TonicColor.surface)
                                            .overlay {
                                                if !selected {
                                                    RoundedRectangle(cornerRadius: TonicMetrics.cornerRadius, style: .continuous)
                                                        .strokeBorder(TonicColor.hairline, lineWidth: 0.5)
                                                }
                                            }
                                    }
                                }
                                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.94))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("LYRICS STAGE")
                            .tonicEyebrowStyle(color: TonicColor.accent)

                        LazyVGrid(columns: lyricColumns, spacing: 10) {
                            ForEach(LyricVisualStyle.allCases) { style in
                                let selected = style == lyricStyle
                                Button {
                                    TonicHaptics.tap()
                                    withAnimation(TonicMotion.snappy) {
                                        lyricStyleRaw = style.rawValue
                                    }
                                } label: {
                                    Text(style.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(selected ? TonicColor.accentForeground : TonicColor.inkPrimary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 13)
                                        .background {
                                            RoundedRectangle(cornerRadius: TonicMetrics.smallRadius + 2, style: .continuous)
                                                .fill(selected ? TonicColor.accent : TonicColor.elevatedSurface)
                                        }
                                }
                                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.93))
                            }
                        }
                        .tonicCard(padding: 12)
                    }
                }
                .padding(.horizontal, TonicMetrics.pagePadding)
                .padding(.top, 14)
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
