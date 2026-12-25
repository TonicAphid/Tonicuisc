import SwiftUI
import TonicCore

/// 播放页的进度条，照着 Apple Music 做：
///
/// - 细条，按住拖动时变粗，时间标签变亮；
/// - 左边是已播时间，右边是**剩余**时间（`-2:56`）；
/// - 拖动过程中只预览，**松手才 seek**——不会像原来的 `Slider` 那样每动一下就发一次 seek，
///   网络音源上那样会一直在重新拉流；
/// - 灰色的一层是缓冲进度。
///
/// 布局上的坑：条本身必须有确定的高度（`hitHeight`）。之前把一个 `GeometryReader`
/// 直接放进 `VStack`，它会撑满所有剩余高度，进度条被挤到中间、时间标签掉到最底下，
/// 中间隔了一大截。
struct PlayerScrubber: View {
    /// 传播放器本身而不是时间：只有这个视图订阅 `elapsed`，播放页其余部分不会每 0.25 秒重算。
    let player: AudioPlayer
    /// 手指是否按在进度条上。外面的横向翻页要据此暂时锁住，不然横着拖进度条会把页面翻走。
    @Binding var isScrubbing: Bool
    /// 副歌 / 高潮起始位置（秒）；非空时在进度条上画一个小圆点，点按可精准跳到副歌。
    var chorusTime: TimeInterval? = nil

    /// 手指拖动时的位置（0...1）；nil 表示没在拖，显示真实进度。
    @State private var dragFraction: Double?
    /// 手势被系统打断时（来电、控制中心下拉）不会收到 `onEnded`，靠它归零来发现。
    @GestureState private var touching = false

    private static let restHeight: CGFloat = 5
    private static let activeHeight: CGFloat = 11
    private static let hitHeight: CGFloat = 30
    /// 点按吸附到副歌点的水平容差（pt）。
    private static let chorusTapTolerance: CGFloat = 14

    private var duration: TimeInterval { max(player.duration, 0) }

    /// 副歌点在进度条上的比例（0...1）；太靠两端或没识别到时不画。
    private var chorusFraction: Double? {
        guard let chorusTime, duration > 0, chorusTime > 2, chorusTime < duration - 2 else { return nil }
        return min(max(chorusTime / duration, 0.03), 0.97)
    }

    private var isDragging: Bool { dragFraction != nil }

    private var fraction: Double {
        if let dragFraction { return dragFraction }
        guard duration > 0 else { return 0 }
        return min(max(player.elapsed / duration, 0), 1)
    }

    private var shownElapsed: TimeInterval {
        if let dragFraction { return dragFraction * duration }
        return max(player.elapsed, 0)
    }

    /// 先统一取整到整秒，再用 `总秒数 - 已播秒数` 算剩余秒数：
    /// 歌曲总时长几乎都有小数秒，如果左右两边各自 `floor(elapsed)` 和 `floor(duration - elapsed)`，
    /// 过整秒的时机错开，两个数字就会一前一后各自跳动。
    private var totalSeconds: Int {
        guard duration.isFinite, duration > 0 else { return 0 }
        return Int(duration.rounded(.down))
    }

    private var elapsedSeconds: Int {
        guard shownElapsed.isFinite, shownElapsed > 0 else { return 0 }
        return min(Int(shownElapsed.rounded(.down)), totalSeconds)
    }

    private var remainingSeconds: Int {
        max(totalSeconds - elapsedSeconds, 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            track
                .frame(height: Self.hitHeight)

            HStack {
                Text(TimeFormat.clock(TimeInterval(elapsedSeconds)))
                Spacer(minLength: 0)
                Text("−" + TimeFormat.clock(TimeInterval(remainingSeconds)))
            }
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(isDragging ? 0.85 : 0.55))
            .animation(.easeOut(duration: 0.2), value: isDragging)
        }
        .onChange(of: touching) {
            if !touching, dragFraction != nil {
                dragFraction = nil
                isScrubbing = false
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(TimeFormat.clock(shownElapsed))，共 \(TimeFormat.clock(duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                player.seek(to: min(player.elapsed + 10, duration))
            case .decrement:
                player.seek(to: max(player.elapsed - 10, 0))
            @unknown default:
                break
            }
        }
    }

    private var track: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let barHeight = isDragging ? Self.activeHeight : Self.restHeight
            // 正常播放时用 0.25s 的线性动画把每次 0.25s 一跳的进度「抹平」；拖动时必须 1:1 跟手
            let followAnimation: Animation? = isDragging ? nil : Animation.linear(duration: 0.25)

            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Color.white.opacity(0.22)
                    Color.white.opacity(0.22)
                        .frame(width: width * min(max(player.bufferedProgress, 0), 1))
                    Color.white.opacity(isDragging ? 1 : 0.88)
                        .frame(width: width * fraction)
                        .animation(followAnimation, value: fraction)
                }
                .frame(width: width, height: barHeight)
                .clipShape(Capsule())

                // 副歌高潮标记点：嵌在进度条上，未播到时更亮，已播过略柔；点击附近直接吸附跳副歌
                if let chorusFraction {
                    let dotSize: CGFloat = isDragging ? 9 : 7
                    let passed = fraction >= chorusFraction
                    Circle()
                        .fill(Color.white.opacity(passed ? 0.55 : 0.96))
                        .frame(width: dotSize, height: dotSize)
                        .shadow(color: Color.black.opacity(0.28), radius: 2, x: 0, y: 0.5)
                        .offset(x: width * chorusFraction - dotSize / 2)
                        .allowsHitTesting(false)
                }
            }
            // 条画在热区正中间；热区比条高得多，手指不用瞄得很准
            .frame(width: width, height: proxy.size.height)
            .animation(.spring(response: 0.3, dampingFraction: 0.72), value: isDragging)
            .contentShape(Rectangle())
            .gesture(scrub(width: width))
        }
    }

    private func scrub(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                guard duration > 0, width > 0 else { return }
                if dragFraction == nil { isScrubbing = true }
                dragFraction = min(max(value.location.x / width, 0), 1)
            }
            .onEnded { value in
                // seek 会立刻把 `elapsed` 写成目标值，所以先 seek 再清掉预览位置，条不会闪回旧位置
                if duration > 0, width > 0 {
                    let isTap = abs(value.translation.width) < 6 && abs(value.translation.height) < 6
                    if isTap,
                       let chorusTime,
                       let chorusFraction,
                       abs(value.location.x - width * chorusFraction) <= Self.chorusTapTolerance {
                        player.seek(to: chorusTime)
                    } else {
                        let target = min(max(value.location.x / width, 0), 1) * duration
                        player.seek(to: target)
                    }
                }
                dragFraction = nil
                isScrubbing = false
            }
    }
}
