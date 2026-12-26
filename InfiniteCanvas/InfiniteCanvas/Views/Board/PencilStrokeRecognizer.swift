import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Dedicated 240Hz Apple Pencil recognizer (`allowedTouchTypes = [.pencil]`).
///
/// Keeping Apple Pencil touches completely separate from finger `UIPanGestureRecognizer`s gives true
/// palm rejection across every tool (Pen, Highlighter, Eraser, Select, Shapes): a resting palm or
/// knuckle can never block the recognizer, shift its centroid or trigger stray erases/pans.
final class PencilStrokeRecognizer: UIGestureRecognizer {
    struct Sample {
        let point: CGPoint
        let pressure: CGFloat
    }

    private var tracked: UITouch?
    private var pending: [Sample] = []

    var isTrackingPencil: Bool {
        tracked != nil || state == .began || state == .changed
    }

    /// Samples collected since the last call, in the recognizer's view.
    func takeSamples() -> [Sample] {
        defer { pending.removeAll(keepingCapacity: true) }
        return pending
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            if tracked == nil, touch.type == .pencil {
                guard let first = sample(from: touch) else {
                    ignore(touch, for: event)
                    continue
                }
                tracked = touch
                pending = [first]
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
        pending.removeAll(keepingCapacity: true)
    }

    /// A resting palm that started a pan or pinch must never swallow the Apple Pencil.
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    private func collect(_ touches: Set<UITouch>, _ event: UIEvent) -> Bool {
        guard let tracked, touches.contains(tracked) else { return false }
        let touchesToRead = event.coalescedTouches(for: tracked) ?? [tracked]
        for item in touchesToRead {
            if let valid = sample(from: item) {
                pending.append(valid)
            }
        }
        return !pending.isEmpty || touches.contains(tracked)
    }

    private func sample(from touch: UITouch) -> Sample? {
        let location = touch.preciseLocation(in: view)
        guard location.x.isFinite, location.y.isFinite else { return nil }
        let maxForce = touch.maximumPossibleForce
        let pressure: CGFloat
        if maxForce.isFinite, maxForce > 0, touch.force.isFinite {
            let normalized = min(max(touch.force / maxForce, 0), 1)
            pressure = 0.4 + 0.8 * normalized
        } else {
            pressure = 1
        }
        return Sample(point: location, pressure: pressure)
    }
}
