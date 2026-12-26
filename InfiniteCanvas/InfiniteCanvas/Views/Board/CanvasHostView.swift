import UIKit

/// Owns the infinite canvas on screen.
///
/// Layers:
/// - `BoardSurfaceView` paints paper, grid, committed elements and the active live stroke or draft shape.
/// - `SelectionOverlay` shows selection outlines, handles and marquee using lightweight `CAShapeLayer`s.
///
/// Input separation (true palm rejection across every tool):
/// - `PencilStrokeRecognizer` (`allowedTouchTypes = [.pencil]`) handles all Apple Pencil input directly
///   at 240Hz with hardware pressure—pen, highlighter, eraser, selection, shapes and text—completely
///   isolated from any resting palm or finger touches, with no `PKCanvasView` Metal/re-entrancy overhead.
/// - `UIPinchGestureRecognizer`, `twoFingerPan`, `pointerPan` and tap recognizers accept `.direct`
///   finger touches only and automatically yield whenever the Apple Pencil touches down.
final class CanvasHostView: UIView, UIGestureRecognizerDelegate {
    let engine: CanvasEngine
    let surface = BoardSurfaceView()
    private let overlay = SelectionOverlay()

    private let pinchGesture = UIPinchGestureRecognizer()
    private let twoFingerPan = UIPanGestureRecognizer()
    private let pointerPan = UIPanGestureRecognizer()
    private let tapGesture = UITapGestureRecognizer()
    private let doubleTapGesture = UITapGestureRecognizer()
    private let pencilStroke = PencilStrokeRecognizer()

    private enum Interaction {
        case idle
        case panning
        case moving(startWorld: CGPoint, snapshot: [BoardElement])
        case resizing(snapshot: BoardElement, corner: HandleCorner)
        case rotating(pivot: CGPoint, lastAngle: CGFloat, accumulated: CGFloat, snapshot: [BoardElement])
        case creating(tool: BoardTool, startWorld: CGPoint)
        case marquee(startWorld: CGPoint)
        case erasing
        case fingerDrawing
    }

    private var interaction: Interaction = .idle
    private var lastPanLocation: CGPoint = .zero
    private var lastPinchScale: CGFloat = 1
    private var lastErasePoint: CGPoint?
    private var marqueeWorld: CGRect?

    /// Tracks Apple Pencil tap distance & double-tap timing so Pencil taps feel instant (0ms delay).
    private var pencilStartScreen: CGPoint = .zero
    private var pencilMaxTravel: CGFloat = 0
    private var lastPencilTapTime: CFTimeInterval = 0
    private var lastPencilTapScreen: CGPoint = .zero

    private var isDark: Bool { traitCollection.userInterfaceStyle == .dark }

    init(engine: CanvasEngine) {
        self.engine = engine
        super.init(frame: .zero)
        backgroundColor = Theme.dynamic(0xFDFDFB, 0x141416)
        surface.engine = engine
        addSubview(surface)
        addSubview(overlay)
        configureGestures()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: CanvasHostView, previous) in
            if previous.userInterfaceStyle != view.traitCollection.userInterfaceStyle {
                view.refreshFromEngine()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Not `frame`: the surface may be showing a moved and scaled picture.
        surface.bounds = CGRect(origin: .zero, size: bounds.size)
        surface.center = CGPoint(x: bounds.midX, y: bounds.midY)
        overlay.frame = bounds
        if engine.viewportSize != bounds.size {
            engine.viewportSize = bounds.size
        }
        engine.centerInitialViewIfNeeded()
        syncBoard()
    }

    // MARK: Setup

    private func configureGestures() {
        let directOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]

        pinchGesture.addTarget(self, action: #selector(handlePinch(_:)))
        pinchGesture.allowedTouchTypes = directOnly
        pinchGesture.delegate = self
        addGestureRecognizer(pinchGesture)

        twoFingerPan.addTarget(self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.allowedTouchTypes = directOnly
        twoFingerPan.delegate = self
        addGestureRecognizer(twoFingerPan)

        pointerPan.addTarget(self, action: #selector(handlePointerPan(_:)))
        pointerPan.minimumNumberOfTouches = 1
        pointerPan.maximumNumberOfTouches = 1
        pointerPan.allowedTouchTypes = directOnly
        pointerPan.cancelsTouchesInView = false
        pointerPan.delegate = self
        addGestureRecognizer(pointerPan)

        tapGesture.addTarget(self, action: #selector(handleTap(_:)))
        tapGesture.allowedTouchTypes = directOnly
        tapGesture.delegate = self
        addGestureRecognizer(tapGesture)

        doubleTapGesture.addTarget(self, action: #selector(handleDoubleTap(_:)))
        doubleTapGesture.numberOfTapsRequired = 2
        doubleTapGesture.allowedTouchTypes = directOnly
        doubleTapGesture.delegate = self
        addGestureRecognizer(doubleTapGesture)

        tapGesture.require(toFail: doubleTapGesture)

        pencilStroke.addTarget(self, action: #selector(handlePencilStroke(_:)))
        pencilStroke.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pencilStroke.delaysTouchesBegan = false
        pencilStroke.delaysTouchesEnded = false
        pencilStroke.cancelsTouchesInView = false
        pencilStroke.delegate = self
        addGestureRecognizer(pencilStroke)
    }

    /// Pushes engine state into the surface and selection overlay.
    func refreshFromEngine() {
        // Read everything the surface draws, so SwiftUI calls updateUIView when external controls mutate it.
        _ = (engine.elements, engine.selection, engine.camera, engine.gridEnabled, engine.editingTextID)
        syncBoard()
    }

    /// Shows the engine's current state. Both layers skip whatever has not changed in O(1).
    private func syncBoard() {
        surface.sync()
        overlay.update(
            selected: engine.selection.isEmpty ? [] : engine.selectedElements,
            marqueeWorld: marqueeWorld,
            camera: engine.camera,
            isDark: isDark
        )
    }

    /// Cancels any active finger/palm interaction the instant Apple Pencil touches the screen.
    private func cancelFingerGesturesForPencil() {
        switch interaction {
        case .idle:
            break
        default:
            endPointerInteraction(cancelled: true)
        }
        for recognizer in [pointerPan, twoFingerPan, pinchGesture] where recognizer.state == .began || recognizer.state == .changed {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === pencilStroke {
            return touch.type == .pencil
        }
        // Reject all finger touches while Apple Pencil is actively on the glass.
        if pencilStroke.isTrackingPencil || touch.type != .direct {
            return false
        }
        if gestureRecognizer === pinchGesture || gestureRecognizer === twoFingerPan {
            return touch.majorRadius <= 60
        }
        if gestureRecognizer === pointerPan || gestureRecognizer === tapGesture || gestureRecognizer === doubleTapGesture {
            // Broad contacts are palms resting on the glass.
            if touch.majorRadius > 36 { return false }
            return true
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        let navigation: Set<ObjectIdentifier> = [ObjectIdentifier(pinchGesture), ObjectIdentifier(twoFingerPan)]
        return navigation.contains(ObjectIdentifier(gestureRecognizer)) && navigation.contains(ObjectIdentifier(otherGestureRecognizer))
    }

    // MARK: Camera gestures

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard !pencilStroke.isTrackingPencil else { return }
        switch gesture.state {
        case .began:
            lastPinchScale = 1
        case .changed:
            let scale = gesture.scale
            guard scale.isFinite, scale > 0, lastPinchScale > 0 else { return }
            let factor = scale / lastPinchScale
            lastPinchScale = scale
            if factor != 1 {
                engine.zoomCamera(by: factor, around: gesture.location(in: self))
                syncBoard()
            }
        default:
            lastPinchScale = 1
        }
    }

    @objc private func handleTwoFingerPan(_ gesture: UIPanGestureRecognizer) {
        guard !pencilStroke.isTrackingPencil, gesture.state == .changed else { return }
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        if translation != .zero, translation.x.isFinite, translation.y.isFinite {
            engine.panCamera(byScreen: CGSize(width: translation.x, height: translation.y))
            syncBoard()
        }
    }

    // MARK: Finger tap gestures

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard !pencilStroke.isTrackingPencil else { return }
        performTap(atScreen: gesture.location(in: self), isPencil: false)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard !pencilStroke.isTrackingPencil else { return }
        performDoubleTap(atScreen: gesture.location(in: self))
    }

    private func performTap(atScreen screenPoint: CGPoint, isPencil: Bool) {
        if engine.editingTextID != nil {
            engine.commitTextEditing()
            syncBoard()
            return
        }
        let world = engine.camera.worldPoint(for: screenPoint)
        let tool = engine.activeTool

        if tool.isInkTool {
            if isPencil || engine.fingerDraws {
                engine.addStroke(worldPoints: [(point: world, pressure: 1)], tool: tool)
                syncBoard()
            }
            return
        }

        switch tool {
        case .selection:
            if let hit = engine.hitTest(atWorld: world) {
                engine.selectOnly(hit.id)
            } else {
                engine.clearSelection()
            }
        case .text:
            engine.addText(at: world)
        case .eraser:
            engine.beginGestureEdit()
            engine.erase(from: world, to: world)
            engine.commitGestureEdit()
        case .image:
            break
        default:
            if tool.isShapeTool {
                let point = engine.gridEnabled ? CanvasGeometry.snapped(world) : world
                engine.addShape(tool: tool, at: point)
            }
        }
        syncBoard()
    }

    @discardableResult
    private func performDoubleTap(atScreen screenPoint: CGPoint) -> Bool {
        guard engine.editingTextID == nil, engine.activeTool == .selection else { return false }
        let world = engine.camera.worldPoint(for: screenPoint)
        guard let hit = engine.hitTest(atWorld: world), hit.kind == .text else { return false }
        engine.beginEditingText(hit.id)
        syncBoard()
        return true
    }

    // MARK: Unified 240Hz Apple Pencil handler

    @objc private func handlePencilStroke(_ gesture: PencilStrokeRecognizer) {
        let rawSamples = gesture.takeSamples()
        let tool = engine.activeTool

        if tool.isInkTool {
            handlePencilInk(state: gesture.state, rawSamples: rawSamples, tool: tool)
            return
        }

        switch gesture.state {
        case .began:
            cancelFingerGesturesForPencil()
            guard let first = rawSamples.first else { return }
            if engine.editingTextID != nil {
                engine.commitTextEditing()
            }
            pencilStartScreen = first.point
            pencilMaxTravel = 0
            lastPanLocation = first.point
            beginPointerInteraction(at: first.point)
            for sample in rawSamples.dropFirst() {
                pencilMaxTravel = max(pencilMaxTravel, hypot(sample.point.x - pencilStartScreen.x, sample.point.y - pencilStartScreen.y))
                updatePointerInteraction(at: sample.point)
            }
            syncBoard()

        case .changed:
            guard !rawSamples.isEmpty else { return }
            if case .erasing = interaction {
                // Feed all 240Hz coalesced points so fast Apple Pencil eraser sweeps never skip thin ink.
                for sample in rawSamples {
                    pencilMaxTravel = max(pencilMaxTravel, hypot(sample.point.x - pencilStartScreen.x, sample.point.y - pencilStartScreen.y))
                    updatePointerInteraction(at: sample.point)
                }
            } else if let latest = rawSamples.last {
                for sample in rawSamples {
                    pencilMaxTravel = max(pencilMaxTravel, hypot(sample.point.x - pencilStartScreen.x, sample.point.y - pencilStartScreen.y))
                }
                updatePointerInteraction(at: latest.point)
            }
            syncBoard()

        case .ended:
            if case .erasing = interaction {
                for sample in rawSamples {
                    pencilMaxTravel = max(pencilMaxTravel, hypot(sample.point.x - pencilStartScreen.x, sample.point.y - pencilStartScreen.y))
                    updatePointerInteraction(at: sample.point)
                }
            } else if let latest = rawSamples.last {
                pencilMaxTravel = max(pencilMaxTravel, hypot(latest.point.x - pencilStartScreen.x, latest.point.y - pencilStartScreen.y))
                updatePointerInteraction(at: latest.point)
            }
            let endScreen = rawSamples.last?.point ?? pencilStartScreen
            let wasTap = pencilMaxTravel < 7
            endPointerInteraction(cancelled: false)

            if wasTap {
                let now = CACurrentMediaTime()
                let isDoubleTap = (now - lastPencilTapTime) < 0.35
                    && hypot(endScreen.x - lastPencilTapScreen.x, endScreen.y - lastPencilTapScreen.y) < 22
                if isDoubleTap, performDoubleTap(atScreen: endScreen) {
                    lastPencilTapTime = 0
                    return
                }
                lastPencilTapTime = now
                lastPencilTapScreen = endScreen
                if tool == .text {
                    engine.addText(at: engine.camera.worldPoint(for: endScreen))
                } else if tool == .selection {
                    let world = engine.camera.worldPoint(for: endScreen)
                    if let hit = engine.hitTest(atWorld: world) {
                        engine.selectOnly(hit.id)
                    } else {
                        engine.clearSelection()
                    }
                }
            }
            syncBoard()

        default:
            endPointerInteraction(cancelled: true)
            syncBoard()
        }
    }

    private func handlePencilInk(
        state: UIGestureRecognizer.State,
        rawSamples: [PencilStrokeRecognizer.Sample],
        tool: BoardTool
    ) {
        let samples = rawSamples.map {
            (point: engine.camera.worldPoint(for: $0.point), pressure: $0.pressure)
        }
        switch state {
        case .began:
            cancelFingerGesturesForPencil()
            guard let first = samples.first else { return }
            if engine.editingTextID != nil { engine.commitTextEditing() }
            surface.beginLiveStroke(LiveStroke(samples: [first], style: engine.styleForNewElement(tool: tool)))
            if samples.count > 1 {
                surface.extendLiveStroke(with: Array(samples.dropFirst()))
            }
        case .changed:
            if surface.liveStroke == nil, let first = samples.first {
                cancelFingerGesturesForPencil()
                if engine.editingTextID != nil { engine.commitTextEditing() }
                surface.beginLiveStroke(LiveStroke(samples: [first], style: engine.styleForNewElement(tool: tool)))
                if samples.count > 1 {
                    surface.extendLiveStroke(with: Array(samples.dropFirst()))
                }
            } else {
                surface.extendLiveStroke(with: samples)
            }
        case .ended:
            if surface.liveStroke == nil, let first = samples.first {
                cancelFingerGesturesForPencil()
                if engine.editingTextID != nil { engine.commitTextEditing() }
                surface.beginLiveStroke(LiveStroke(samples: [first], style: engine.styleForNewElement(tool: tool)))
                if samples.count > 1 {
                    surface.extendLiveStroke(with: Array(samples.dropFirst()))
                }
            } else {
                surface.extendLiveStroke(with: samples)
            }
            finishLiveStroke()
        default:
            _ = surface.endLiveStroke()
        }
    }

    private func finishLiveStroke() {
        guard let stroke = surface.endLiveStroke(), let element = stroke.element else { return }
        engine.addStrokeElement(element)
        // In the same frame, so the stroke does not blink between live and finished.
        syncBoard()
    }

    // MARK: Finger pointer pan

    @objc private func handlePointerPan(_ gesture: UIPanGestureRecognizer) {
        guard !pencilStroke.isTrackingPencil else { return }
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            lastPanLocation = location
            beginPointerInteraction(at: location)
        case .changed:
            updatePointerInteraction(at: location)
        case .ended:
            endPointerInteraction(cancelled: false)
        case .cancelled:
            endPointerInteraction(cancelled: true)
        default:
            break
        }
        syncBoard()
    }

    private func beginPointerInteraction(at screenPoint: CGPoint) {
        guard engine.editingTextID == nil else {
            interaction = .idle
            return
        }
        let world = engine.camera.worldPoint(for: screenPoint)
        let tool = engine.activeTool

        if tool.isInkTool {
            if engine.fingerDraws {
                interaction = .fingerDrawing
                surface.beginLiveStroke(LiveStroke(points: [world], style: engine.styleForNewElement(tool: tool)))
            } else {
                interaction = .panning
            }
            return
        }

        if tool == .eraser {
            engine.beginGestureEdit()
            interaction = .erasing
            lastErasePoint = nil
            erase(to: world)
            return
        }

        if tool == .selection {
            if let handle = CanvasGeometry.hitTestHandle(elements: engine.selectedElements, camera: engine.camera, screenPoint: screenPoint) {
                beginHandleInteraction(handle, world: world)
                return
            }
            if let hit = engine.hitTest(atWorld: world) {
                if !engine.selection.contains(hit.id) {
                    engine.selectOnly(hit.id)
                }
                let snapshot = engine.selectedElements
                guard !snapshot.isEmpty else {
                    interaction = .idle
                    return
                }
                engine.beginGestureEdit()
                interaction = .moving(startWorld: world, snapshot: snapshot)
                return
            }
            engine.clearSelection()
            interaction = .marquee(startWorld: world)
            marqueeWorld = CGRect(origin: world, size: .zero)
            return
        }

        if tool.isShapeTool {
            let start = engine.gridEnabled ? CanvasGeometry.snapped(world) : world
            interaction = .creating(tool: tool, startWorld: start)
            surface.draftElement = CanvasGeometry.makeElement(
                tool: tool,
                from: start,
                to: start,
                style: engine.styleForNewElement(tool: tool)
            )
            return
        }

        // Text and image tools have no drag action; dragging pans the board.
        interaction = .panning
    }

    private func beginHandleInteraction(_ handle: SelectionHandle, world: CGPoint) {
        let selected = engine.selectedElements
        guard !selected.isEmpty else { return }
        switch handle {
        case .corner(let corner):
            guard selected.count == 1, let element = selected.first, element.supportsCornerResize else {
                interaction = .idle
                return
            }
            engine.beginGestureEdit()
            interaction = .resizing(snapshot: element, corner: corner)
        case .rotate:
            let pivot: CGPoint
            if selected.count == 1, let element = selected.first {
                pivot = element.center
            } else if let box = CanvasGeometry.boundingBox(of: selected) {
                pivot = CGPoint(x: box.midX, y: box.midY)
            } else {
                interaction = .idle
                return
            }
            engine.beginGestureEdit()
            let angle = atan2(world.y - pivot.y, world.x - pivot.x)
            interaction = .rotating(pivot: pivot, lastAngle: angle, accumulated: 0, snapshot: selected)
        }
    }

    private func updatePointerInteraction(at screenPoint: CGPoint) {
        let world = engine.camera.worldPoint(for: screenPoint)
        let zoom = engine.camera.zoom

        switch interaction {
        case .idle:
            break

        case .panning:
            let delta = CGSize(width: screenPoint.x - lastPanLocation.x, height: screenPoint.y - lastPanLocation.y)
            lastPanLocation = screenPoint
            if delta != .zero {
                engine.panCamera(byScreen: delta)
            }

        case .moving(let startWorld, let snapshot):
            guard let anchor = snapshot.first else { break }
            var delta = CGPoint(x: world.x - startWorld.x, y: world.y - startWorld.y)
            if engine.gridEnabled {
                let snappedOrigin = CanvasGeometry.snapped(
                    CGPoint(x: anchor.frame.origin.x + delta.x, y: anchor.frame.origin.y + delta.y)
                )
                delta = CGPoint(x: snappedOrigin.x - anchor.frame.origin.x, y: snappedOrigin.y - anchor.frame.origin.y)
            }
            engine.replaceElements(snapshot.map { CanvasGeometry.moved($0, by: delta) })

        case .resizing(let snapshot, let corner):
            let point = engine.gridEnabled ? CanvasGeometry.snapped(world) : world
            let lockAspect = snapshot.kind == .image
            let updated = CanvasGeometry.resized(snapshot, corner: corner, to: point, lockAspect: lockAspect)
            engine.replaceElements([updated])

        case .rotating(let pivot, let lastAngle, let accumulated, let snapshot):
            let current = atan2(world.y - pivot.y, world.x - pivot.x)
            let total = accumulated + CanvasGeometry.shortestAngleDelta(current - lastAngle)
            let updated = snapshot.map { CanvasGeometry.rotated($0, by: total, around: pivot) }
            engine.replaceElements(updated)
            interaction = .rotating(pivot: pivot, lastAngle: current, accumulated: total, snapshot: snapshot)

        case .creating(let tool, let startWorld):
            let point = engine.gridEnabled ? CanvasGeometry.snapped(world) : world
            surface.draftElement = CanvasGeometry.makeElement(
                tool: tool,
                from: startWorld,
                to: point,
                style: engine.styleForNewElement(tool: tool)
            )

        case .marquee(let startWorld):
            let rect = CanvasGeometry.normalizedRect(startWorld, world)
            marqueeWorld = rect
            if rect.width * zoom > 2 || rect.height * zoom > 2 {
                engine.selectMarquee(in: rect)
            }

        case .erasing:
            erase(to: world)

        case .fingerDrawing:
            surface.extendLiveStroke(with: [world])
        }
    }

    private func endPointerInteraction(cancelled: Bool) {
        let finished = interaction
        interaction = .idle

        switch finished {
        case .idle, .panning:
            break

        case .moving, .resizing, .rotating:
            if cancelled {
                engine.cancelGestureEdit()
            } else {
                engine.commitGestureEdit()
            }

        case .creating(let tool, let startWorld):
            let draft = surface.draftElement
            surface.draftElement = nil
            guard !cancelled, var draft else { return }
            let zoom = engine.camera.zoom
            draft.naturalZoom = zoom
            if draft.frame.width * zoom < 6 && draft.frame.height * zoom < 6 {
                let point = engine.gridEnabled ? CanvasGeometry.snapped(startWorld) : startWorld
                engine.addShape(tool: tool, at: point)
            } else {
                engine.finishCreating(draft)
            }

        case .marquee:
            marqueeWorld = nil

        case .erasing:
            if cancelled {
                engine.cancelGestureEdit()
            } else {
                engine.commitGestureEdit()
            }

        case .fingerDrawing:
            if cancelled {
                _ = surface.endLiveStroke()
            } else {
                finishLiveStroke()
            }
        }
    }

    func erase(to world: CGPoint) {
        engine.erase(from: lastErasePoint ?? world, to: world)
        lastErasePoint = world
    }
}
