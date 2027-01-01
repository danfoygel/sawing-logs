import SwiftUI

/// What one finger or a pinch is doing to the timeline, from when it starts moving until it lifts.
enum TimelineTouch {
    case moving(from: ClosedRange<Date>)
    /// With the time picked before, for when it turns out to be the start of a pinch.
    case picking(before: Date?)
    case pinching(from: ClosedRange<Date>, at: Double)
}

/// Where a time axis starts, and how wide it is.
struct TimelineAxis: Equatable {
    var start: CGFloat = 0, width: CGFloat = 1

    /// How far along it a touch is, from 0 to 1.
    func fraction(_ point: CGPoint) -> Double { min(max((point.x - start) / width, 0), 1) }
}

/// What one finger does on a chart. A swipe goes sideways only, so the list around the charts still scrolls.
///
/// With UIKit's recognizers, because SwiftUI's drag can't leave a vertical swipe to the list.
struct TimelineFinger: ViewModifier {
    @Binding var position: TimelinePosition
    @Binding var touch: TimelineTouch?
    /// The whole night.
    let range: ClosedRange<Date>
    let axis: TimelineAxis

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .gesture(ChartGesture { UITapGestureRecognizer() } changed: { tap, at, _ in
                if tap.state == .ended { pick(at) }
            })
            .gesture(ChartGesture { UILongPressGestureRecognizer() } changed: { press, at, _ in
                if press.state == .began || press.state == .changed { pick(at) }
            })
            .gesture(ChartGesture {
                let pan = UIPanGestureRecognizer()
                pan.maximumNumberOfTouches = 1
                return pan
            } changed: { pan, at, moved in
                switch pan.state {
                case .began: if touch == nil { touch = position.zoom.map { .moving(from: $0) } ?? .picking(before: position.selection) }
                case .changed: break
                default:
                    // A pinch that took over ends by itself.
                    if case .pinching = touch { return }
                    touch = nil
                }
                switch touch {
                case .moving(let start): position.pan(from: start, by: moved.x / axis.width, in: range)
                case .picking: pick(at)
                case .pinching, nil: break
                }
            })
    }

    private func pick(_ point: CGPoint) { position.pick(at: axis.fraction(point), in: range) }
}

/// Zooming with two fingers. Around all the charts, because one is too low for both fingers to always land on it.
struct TimelinePinch: ViewModifier {
    @Binding var position: TimelinePosition
    @Binding var touch: TimelineTouch?
    /// The whole night.
    let range: ClosedRange<Date>
    /// In the same space as the view this is on.
    let axis: TimelineAxis

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .gesture(ChartGesture { UIPinchGestureRecognizer() } changed: { pinch, at, _ in
                switch pinch.state {
                case .began:
                    if case .picking(let before) = touch { position.selection = before }
                    touch = .pinching(from: position.zoom ?? range, at: axis.fraction(at))
                case .changed: break
                default: touch = nil
                }
                // The middle of a pinch jumps when one of the fingers lifts.
                guard case .pinching(let start, let anchor) = touch, pinch.numberOfTouches > 1 else { return }
                position.pinch(from: start, at: anchor, to: axis.fraction(at), scale: pinch.scale, in: range)
            })
    }
}

/// One of UIKit's recognizers, with where the touch is and how far it has moved on the view.
private struct ChartGesture<Recognizer: UIGestureRecognizer>: UIGestureRecognizerRepresentable {
    let make: () -> Recognizer
    let changed: (Recognizer, CGPoint, CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> TouchRules { TouchRules() }

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = make()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
        if recognizer is UIPinchGestureRecognizer, recognizer.state == .began { recognizer.stopScrolling() }
        changed(recognizer, context.converter.localLocation, context.converter.localTranslation ?? .zero)
    }
}

/// Which touches count, and which can go on together.
private final class TouchRules: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in: pan.view)
        return abs(speed.x) > abs(speed.y)
    }

    /// The first finger down often moves a little before the second, which would otherwise rule out a pinch.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        func isPan(_ one: UIGestureRecognizer) -> Bool { one.delegate is TouchRules && one is UIPanGestureRecognizer || one.view is UIScrollView }
        return recognizer is UIPinchGestureRecognizer && isPan(other) || other is UIPinchGestureRecognizer && isPan(recognizer)
    }
}

private extension UIGestureRecognizer {
    /// Ends a scroll that these fingers started.
    func stopScrolling() {
        var next = view?.superview
        while let view = next {
            if let pan = (view as? UIScrollView)?.panGestureRecognizer, pan.isEnabled {
                pan.isEnabled = false
                pan.isEnabled = true
            }
            next = view.superview
        }
    }
}
