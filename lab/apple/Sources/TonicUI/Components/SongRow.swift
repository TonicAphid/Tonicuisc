import SwiftUI
import TonicCore
import TonicDesign
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// 一行歌曲。
///
/// 左侧主区域使用自定义按压反馈按钮（带轻微缩放与柔和底色高亮），
/// 右侧提供红心喜欢与「…」快捷菜单（同步支持长按上下文菜单：下一首播放 / 加入队列 / 加入歌单 / 复制歌名）。
struct SongRow: View {
    @Environment(AppSession.self) private var session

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

            Button {
                TonicHaptics.tap()
                onToggleLike()
            } label: {
                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isLiked ? TonicColor.like : Color.secondary.opacity(0.75))
                    .contentTransition(.symbolEffect(.replace.offUp.byLayer, options: .speed(2.8)))
                    .symbolEffect(.bounce, options: .speed(3.0), value: isLiked)
                    .frame(width: 30, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.78))
            .help(likeTip)

            Menu {
                songMenuItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 32)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多操作")
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrent ? TonicColor.accentSoft.opacity(0.55) : Color.clear)
        )
        .padding(.horizontal, -6)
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

/// 列表行按压反馈：轻触微缩 + 淡背景，手感像原生音乐 App。
private struct SongRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// 封面上的六根动态音柱（仿系统控制中心纤细纺锤波形）：
/// 原生 60/120Hz `Canvas` 矢量直绘 + 帧率无关阻尼插值，接入 `AudioPlayer` 的 `vDSP` FFT 六频段实时能量；
/// 中间两根满行程、两侧按包络自然收窄，高反差起落，暂停时顺滑收缩成六颗居中细点。
private struct PlayingBarsIndicator: View {
    @Environment(AppSession.self) private var session
    let isPlaying: Bool

    @State private var display = BarsDisplayState()
    @State private var settlingAfterPause = false
    @State private var settleTask: Task<Void, Never>?

    /// 对称纺锤高度上限包络（中间两根主锚定底鼓与人声，两侧自然收拢但不压太死）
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
                        with: .color(.white)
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
        // 刚起播尚未返回 PCM 的极短过渡期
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

/// 60/120Hz 帧率无关阻尼插值器：抹平音频缓冲帧率与 120Hz 屏幕刷新率之间的拍频抖动，
/// 快起脆落，暂停时顺滑回落成六颗细点后自动休眠（零后台耗电）。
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
        // 单层干脆响应（AudioSpectrumMeter 已去掉慢速平滑）：极快跟上鼓点，利落回落不拖泥带水
        let speed: Double = target > current ? 46.0 : 18.0
        let factor = CGFloat(1.0 - exp(-speed * dt))
        let next = current + (target - current) * factor
        return abs(next - target) < 0.002 ? target : next
    }
}
