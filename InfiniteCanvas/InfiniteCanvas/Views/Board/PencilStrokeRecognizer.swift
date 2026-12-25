import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Follows one Apple Pencil touch from the instant it lands, including the coalesced samples between
/// frames. The highlighter (and very wide pens) use it instead of PencilKit so the stroke is painted by the board renderer
/// while it is being drawn and looks identical once the pencil lifts.
final class PencilStrokeRecognizer: UIGestureRecognizer {
    private var tracked: UITouch?
    private var pending: [CGPoint] = []

    /// Points collected since the last call, in the recognizer's view.
    func takePoints() -> [CGPoint] {
        defer { pending.removeAll(keepingCapacity: true) }
        return pending
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            if tracked == nil {
                tracked = touch
                pending = [touch.preciseLocation(in: view)]
                state = .began
            } else {
                ignore(touch, for: event)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard collect(touches, event) else { return }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard collect(touches, event) else { return }
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        state = .cancelled
    }

    override func reset() {
        tracked = nil
    }

    /// A resting palm that started a pan or pinch must not swallow the pencil.
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    private func collect(_ touches: Set<UITouch>, _ event: UIEvent) -> Bool {
        guard let tracked, touches.contains(tracked) else { return false }
        let samples = event.coalescedTouches(for: tracked) ?? [tracked]
        pending.append(contentsOf: samples.map { $0.preciseLocation(in: view) })
        return true
    }
}
