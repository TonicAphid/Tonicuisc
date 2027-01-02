import SwiftUI
import TonicCore
import TonicDesign
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// 极简编辑风歌曲行。
///
/// 去掉生硬的整行粉色底框高亮：正在播放时仅通过「封面上的 60/120Hz FFT 音柱 + 琥珀金歌名」精准提示，
/// 保持列表极高的呼吸感与视觉秩序。
struct SongRow: View {
    @Environment(AppSession.self) private var session

    let song: Song
    var indexNumber: Int? = nil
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
                    if let indexNumber {
                        Text(String(format: "%02d", indexNumber))
                            .font(TonicFont.mono)
                            .monospacedDigit()
                            .foregroundStyle(isCurrent ? TonicColor.accent : TonicColor.inkTertiary)
                            .frame(width: 22, alignment: .trailing)
                    }

                    if showsCover {
                        ZStack {
                            AsyncCover(url: song.coverURL, size: TonicMetrics.coverSize)

                            if isCurrent {
                                RoundedRectangle(
                                    cornerRadius: TonicMetrics.coverRadius(for: TonicMetrics.coverSize),
                                    style: .continuous
                                )
                                .fill(Color.black.opacity(0.52))
                                .frame(width: TonicMetrics.coverSize, height: TonicMetrics.coverSize)

                                PlayingBarsIndicator(isPlaying: isPlaying)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.name)
                            .font(TonicFont.trackTitle)
                            .foregroundStyle(isCurrent ? TonicColor.accent : TonicColor.inkPrimary)
                            .lineLimit(1)
                        Text(song.subtitle)
                            .font(TonicFont.subtitle)
                            .foregroundStyle(TonicColor.inkSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if !song.duration.isEmpty {
                        Text(song.duration)
                            .font(TonicFont.mono)
                            .monospacedDigit()
                            .foregroundStyle(TonicColor.inkTertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SongRowPressStyle())

            Button {
                TonicHaptics.tap()
                onToggleLike()
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isLiked ? TonicColor.like : TonicColor.inkTertiary)
                    .contentTransition(.symbolEffect(.replace.offUp.byLayer, options: .speed(2.8)))
                    .symbolEffect(.bounce, options: .speed(3.0), value: isLiked)
                    .frame(width: 28, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.78))
            .help(likeTip)

            Menu {
                songMenuItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TonicColor.inkTertiary)
                    .frame(width: 26, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多操作")
        }
        .padding(.vertical, 7)
        .contextMenu {
            songMenuItems
        }
    }

    @ViewBuilder
    private var songMenuItems: some View {
        Button {
            TonicHaptics.tap()
            session.player.playNext(song)
        } label: {
            Label("下一首播放", systemImage: "text.insert")
        }

        Button {
            TonicHaptics.tap()
            session.player.appendToQueue(song)
        } label: {
            Label("加入播放列表", systemImage: "text.append")
        }

        if session.isAuthenticated {
            Button {
                TonicHaptics.tap()
                session.pendingAddToPlaylistSong = song
            } label: {
                Label("加入歌单", systemImage: "music.note.list")
            }
        }

        Divider()

        Button {
            TonicHaptics.tap()
            onToggleLike()
        } label: {
            Label(isLiked ? "取消喜欢" : "喜欢", systemImage: isLiked ? "heart.slash" : "heart")
        }

        Button {
            copySongTitle()
        } label: {
            Label("复制歌名", systemImage: "doc.on.doc")
        }
    }

    private func copySongTitle() {
        let text = song.singers.isEmpty ? song.name : "\(song.name) - \(song.singers)"
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

private struct SongRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.988 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 封面上的六根动态音柱（保留原 60/120Hz `Canvas` + `vDSP` FFT 实时频谱内核）。
private struct PlayingBarsIndicator: View {
    @Environment(AppSession.self) private var session
    let isPlaying: Bool

    @State private var display = BarsDisplayState()
    @State private var settlingAfterPause = false
    @State private var settleTask: Task<Void, Never>?

    private static let archEnvelope: [CGFloat] = [0.68, 0.88, 1.0, 1.0, 0.88, 0.68]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !(isPlaying || settlingAfterPause))) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let target = targetLevels(at: now)
            let levels = display.step(toward: target, at: now)

            Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
                let count = 6
                let barWidth: CGFloat = 2.0
                let spacing: CGFloat = 1.8
                let totalWidth = barWidth * CGFloat(count) + spacing * CGFloat(count - 1)
                let startX = (size.width - totalWidth) * 0.5
                let midY = size.height * 0.5
                let minH: CGFloat = barWidth
                let maxTravel: CGFloat = size.height - minH

                let values: [CGFloat] = [levels.0, levels.1, levels.2, levels.3, levels.4, levels.5]
                for index in 0..<count {
                    let shaped = values[index] * Self.archEnvelope[index]
                    let h = minH + maxTravel * shaped
                    let x = startX + CGFloat(index) * (barWidth + spacing)
                    let rect = CGRect(x: x, y: midY - h * 0.5, width: barWidth, height: h)
                    ctx.fill(
                        Path(roundedRect: rect, cornerRadius: barWidth * 0.5),
                        with: .color(TonicColor.accent)
                    )
                }
            }
            .frame(width: 24, height: 22)
        }
        .onChange(of: isPlaying) { _, playing in
            settleTask?.cancel()
            if playing {
                settlingAfterPause = false
            } else {
                settlingAfterPause = true
                settleTask = Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled else { return }
                    settlingAfterPause = false
                }
            }
        }
        .onDisappear {
            settleTask?.cancel()
        }
    }

    private func targetLevels(at t: TimeInterval) -> (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) {
        guard isPlaying else {
            return (0, 0, 0, 0, 0, 0)
        }
        if let (b0, b1, b2, b3, b4, b5) = session.player.currentAudioLevels() {
            return (CGFloat(b0), CGFloat(b1), CGFloat(b2), CGFloat(b3), CGFloat(b4), CGFloat(b5))
        }
        return (
            0.10 + 0.14 * CGFloat(0.5 + 0.5 * sin(t * 4.2)),
            0.14 + 0.22 * CGFloat(0.5 + 0.5 * sin(t * 5.1 + 0.8)),
            0.16 + 0.26 * CGFloat(0.5 + 0.5 * sin(t * 4.7 + 1.6)),
            0.16 + 0.24 * CGFloat(0.5 + 0.5 * sin(t * 5.3 + 2.4)),
            0.12 + 0.20 * CGFloat(0.5 + 0.5 * sin(t * 4.5 + 3.2)),
            0.08 + 0.14 * CGFloat(0.5 + 0.5 * sin(t * 3.9 + 4.0))
        )
    }
}

private final class BarsDisplayState {
    private var l0: CGFloat = 0
    private var l1: CGFloat = 0
    private var l2: CGFloat = 0
    private var l3: CGFloat = 0
    private var l4: CGFloat = 0
    private var l5: CGFloat = 0
    private var lastTime: TimeInterval = 0

    func step(
        toward target: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat),
        at now: TimeInterval
    ) -> (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) {
        let dt = lastTime > 0 ? min(max(now - lastTime, 1.0 / 240.0), 0.05) : (1.0 / 60.0)
        lastTime = now

        l0 = approach(l0, target.0, dt: dt)
        l1 = approach(l1, target.1, dt: dt)
        l2 = approach(l2, target.2, dt: dt)
        l3 = approach(l3, target.3, dt: dt)
        l4 = approach(l4, target.4, dt: dt)
        l5 = approach(l5, target.5, dt: dt)
        return (l0, l1, l2, l3, l4, l5)
    }

    private func approach(_ current: CGFloat, _ target: CGFloat, dt: TimeInterval) -> CGFloat {
        let speed: Double = target > current ? 46.0 : 18.0
        let factor = CGFloat(1.0 - exp(-speed * dt))
        let next = current + (target - current) * factor
        return abs(next - target) < 0.002 ? target : next
    }
}
