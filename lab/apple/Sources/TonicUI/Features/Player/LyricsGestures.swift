import SwiftUI
#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
/// iOS 专用竖向歌词拖拽手势。
///
/// SwiftUI 自带的 `.simultaneousGesture(DragGesture)` 无法阻止外层 `.sheet` 卡片的下拉回弹手势：
/// 即使设了 `.interactiveDismissDisabled(true)`，UIKit 依然会带着整张弹窗卡片一起上下橡皮筋抖动。
/// 用原生 `UIPanGestureRecognizer` 并在 delegate 里通过 `shouldBeRequiredToFailBy` 抢占外层 pan / sheet 手势后：
/// - 竖着滑歌词时，外层弹窗卡片和横向翻页完全纹丝不动；
/// - 横着滑时 `gestureRecognizerShouldBegin` 返回 false，平滑交还给左右翻页；
/// - 点击歌词不触发 pan，照常响应跳转。
final class LyricsVerticalPanRecognizer: UIPanGestureRecognizer {
    var onTouchDown: (() -> Void)?
    var onTouchUp: (() -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        onTouchDown?()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        onTouchUp?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        onTouchUp?()
    }
}

struct LyricsPanGesture: UIGestureRecognizerRepresentable {
    let onTouchDown: () -> Void
    let onTouchUp: () -> Void
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat) -> Void
    let onCancelled: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return true }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)
            // 仅在明确竖滑时接管（竖向位移/速度明显大于横向），横滑直接交还给外层横向翻页返回控制页。
            if abs(translation.x) + abs(translation.y) > 0.5 {
                return abs(translation.y) > abs(translation.x) * 1.35
            }
            return abs(velocity.y) > abs(velocity.x) * 1.35
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // 绝不阻塞外层横向翻页 ScrollView 的 pan 手势，确保歌词页随时可以右滑回到控制界面。
            if let scrollView = otherGestureRecognizer.view as? UIScrollView,
               scrollView.contentSize.width > scrollView.bounds.width + 1 {
                return false
            }
            // 只抢占外层 .sheet 的下拉关闭手势，防止竖滑歌词时弹窗跟着橡皮筋抖动。
            let typeName = String(describing: type(of: otherGestureRecognizer))
            return typeName.contains("Sheet") || typeName.contains("Dismiss")
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> LyricsVerticalPanRecognizer {
        let pan = LyricsVerticalPanRecognizer()
        pan.maximumNumberOfTouches = 1
        // 仅在竖滑真正进入 .began 时取消按钮按压态，防止滑完歌词松手误触跳转；横滑时直接 .failed，不会影响外层翻页。
        pan.cancelsTouchesInView = true
        pan.onTouchDown = onTouchDown
        pan.onTouchUp = onTouchUp
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: LyricsVerticalPanRecognizer, context: Context) {
        recognizer.onTouchDown = onTouchDown
        recognizer.onTouchUp = onTouchUp
    }

    func handleUIGestureRecognizerAction(_ recognizer: LyricsVerticalPanRecognizer, context: Context) {
        let view = recognizer.view
        switch recognizer.state {
        case .began:
            onBegan()
            onChanged(recognizer.translation(in: view).y)
        case .changed:
            onChanged(recognizer.translation(in: view).y)
        case .ended:
            onEnded(recognizer.velocity(in: view).y)
        case .cancelled, .failed:
            onCancelled()
        default:
            break
        }
    }
}

struct IOSLyricsScrollModifier: ViewModifier {
    let panGesture: LyricsPanGesture

    func body(content: Content) -> some View {
        content
            .gesture(panGesture)
    }
}
#else
struct MacLyricsScrollModifier<Drag: Gesture>: ViewModifier {
    let dragGesture: Drag

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(dragGesture)
    }
}

/// macOS：把落在歌词区域里的滚轮 / 触控板事件接过来（自己摆位置的歌词没有 `ScrollView` 帮忙）。
///
/// 用本地事件监听而不是做成可点击的视图，这样不会挡住下面歌词的点击 / 拖动。
struct ScrollWheelCatcher: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onScroll = onScroll
    }

    final class CatcherView: NSView {
        var onScroll: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return event }
                // 触控板是像素级的；普通滚轮一格很小，放大一点
                let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
                self.onScroll?(event.scrollingDeltaY * factor)
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
#endif
