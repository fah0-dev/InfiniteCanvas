import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Follows one Apple Pencil touch from the instant it lands, including coalesced samples and pressure
/// between frames. The highlighter and wide/zoomed pens use it instead of PencilKit so the stroke is
/// painted by the board renderer while it is being drawn and looks identical once the pencil lifts.
final class PencilStrokeRecognizer: UIGestureRecognizer {
    struct Sample {
        let point: CGPoint
        let pressure: CGFloat
    }

    private var tracked: UITouch?
    private var pending: [Sample] = []

    /// Samples collected since the last call, in the recognizer's view.
    func takeSamples() -> [Sample] {
        defer { pending.removeAll(keepingCapacity: true) }
        return pending
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            if tracked == nil {
                tracked = touch
                pending = [sample(from: touch)]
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
        let touchesToRead = event.coalescedTouches(for: tracked) ?? [tracked]
        pending.append(contentsOf: touchesToRead.map(sample(from:)))
        return true
    }

    private func sample(from touch: UITouch) -> Sample {
        let maxForce = touch.maximumPossibleForce
        let pressure: CGFloat
        if touch.type == .pencil, maxForce > 0 {
            let normalized = min(max(touch.force / maxForce, 0), 1)
            pressure = 0.4 + 0.8 * normalized
        } else {
            pressure = 1
        }
        return Sample(point: touch.preciseLocation(in: view), pressure: pressure)
    }
}
