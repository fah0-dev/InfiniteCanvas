import PencilKit
import UIKit

/// Owns the infinite canvas on screen.
///
/// Layers:
/// - `BoardSurfaceView` paints everything the engine holds.
/// - `SelectionOverlay` shows the selection and the marquee.
/// - `PKCanvasView` sits on top as the *live capture surface for the pen only*. With `.pencilOnly` it
///   gives palm rejection, pressure and tilt for Apple Pencil, and its strokes are converted into
///   world-space `BoardElement`s as soon as they finish, then cleared. The highlighter (and very wide
///   pens) do not use it: `PencilStrokeRecognizer` feeds the surface, so live and finished ink look
///   the same. The canvas itself never scrolls or zooms;
///   the engine's `Camera` is the single source of truth for pan/zoom.
///
/// Gestures (all routed through the engine):
/// - Pinch and two-finger drag: zoom around the pinch point, pan.
/// - One pointer (finger or pencil, depending on the tool): pan, finger-draw, erase, marquee/select/
///   move/resize/rotate, or drag out a shape.
/// - Tap / double tap: select, create text, edit text.
final class CanvasHostView: UIView, UIGestureRecognizerDelegate, PKCanvasViewDelegate {
    let engine: CanvasEngine
    let surface = BoardSurfaceView()
    private let overlay = SelectionOverlay()
    let inkCanvas = PKCanvasView()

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
    private var isExtractingPencilStroke = false
    private var lastErasePoint: CGPoint?
    private var marqueeWorld: CGRect?
    /// The ink PencilKit is set to; telling it again for every change on the board is slow.
    private var inkSetting: (color: RGBAColor, width: CGFloat)?

    private var isDark: Bool { traitCollection.userInterfaceStyle == .dark }

    init(engine: CanvasEngine) {
        self.engine = engine
        super.init(frame: .zero)
        backgroundColor = Theme.dynamic(0xFDFDFB, 0x141416)
        surface.engine = engine
        addSubview(surface)
        addSubview(overlay)
        addSubview(inkCanvas)
        configureInkCanvas()
        configureGestures()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            refreshFromEngine()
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
        inkCanvas.frame = bounds
        if engine.viewportSize != bounds.size {
            engine.viewportSize = bounds.size
        }
        engine.centerInitialViewIfNeeded()
        syncBoard()
    }

    // MARK: Setup

    private func configureInkCanvas() {
        inkCanvas.backgroundColor = .clear
        inkCanvas.isOpaque = false
        inkCanvas.isScrollEnabled = false
        inkCanvas.minimumZoomScale = 1
        inkCanvas.maximumZoomScale = 1
        inkCanvas.contentInsetAdjustmentBehavior = .never
        inkCanvas.drawingPolicy = .pencilOnly
        inkCanvas.delegate = self
        // Ink colors are already adapted to dark paper; stop PencilKit from inverting them again.
        inkCanvas.overrideUserInterfaceStyle = .light
        inkCanvas.isUserInteractionEnabled = false
    }

    private func configureGestures() {
        pinchGesture.addTarget(self, action: #selector(handlePinch(_:)))
        pinchGesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinchGesture.delegate = self
        addGestureRecognizer(pinchGesture)

        twoFingerPan.addTarget(self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        twoFingerPan.delegate = self
        addGestureRecognizer(twoFingerPan)

        pointerPan.addTarget(self, action: #selector(handlePointerPan(_:)))
        pointerPan.minimumNumberOfTouches = 1
        pointerPan.maximumNumberOfTouches = 1
        pointerPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue),
        ]
        pointerPan.cancelsTouchesInView = false
        pointerPan.delegate = self
        addGestureRecognizer(pointerPan)

        tapGesture.addTarget(self, action: #selector(handleTap(_:)))
        tapGesture.delegate = self
        addGestureRecognizer(tapGesture)

        doubleTapGesture.addTarget(self, action: #selector(handleDoubleTap(_:)))
        doubleTapGesture.numberOfTapsRequired = 2
        doubleTapGesture.delegate = self
        addGestureRecognizer(doubleTapGesture)

        tapGesture.require(toFail: doubleTapGesture)

        pencilStroke.addTarget(self, action: #selector(handlePencilStroke(_:)))
        pencilStroke.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pencilStroke.isEnabled = false
        pencilStroke.delegate = self
        addGestureRecognizer(pencilStroke)
    }

    /// Pushes engine state (tool, ink color/width, elements, camera) into the two layers.
    func refreshFromEngine() {
        // Read everything the surface draws, so SwiftUI calls updateUIView when any of it changes.
        _ = (engine.elements, engine.selection, engine.camera, engine.gridEnabled, engine.editingTextID)
        syncInkCanvas()
        syncBoard()
    }

    /// Shows the engine's current state. Both layers skip whatever has not changed.
    private func syncBoard() {
        surface.sync()
        overlay.update(
            selected: engine.selection.isEmpty ? [] : engine.selectedElements,
            marqueeWorld: marqueeWorld,
            camera: engine.camera,
            isDark: isDark
        )
    }

    private func syncInkCanvas() {
        let tool = engine.activeTool
        let width = max(engine.penWidth * engine.camera.zoom, 1)
        // PencilKit caps how wide its pen gets. Wider strokes are drawn by the surface like the
        // highlighter, so they do not change width when the pencil lifts.
        let usesPencilKit = tool == .pen && width <= PKInkingTool.InkType.pen.validWidthRange.upperBound
        let usesSurface = tool.isInkTool && !usesPencilKit
        inkCanvas.isUserInteractionEnabled = usesPencilKit
        if pencilStroke.isEnabled != usesSurface {
            pencilStroke.isEnabled = usesSurface
        }
        guard usesPencilKit else { return }
        let color = engine.penColor.adapted(forDarkMode: isDark)
        guard inkSetting == nil || inkSetting! != (color, width) else { return }
        inkSetting = (color, width)
        inkCanvas.tool = PKInkingTool(.pen, color: color.uiColor, width: width)
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === pinchGesture || gestureRecognizer === twoFingerPan {
            return touch.type == .direct && touch.majorRadius <= 64
        }
        if gestureRecognizer === pointerPan {
            // Broad finger contacts are palms resting on the glass.
            if touch.type == .direct && touch.majorRadius > 42 { return false }
            if engine.activeTool.isInkTool && touch.type == .pencil {
                // PencilKit or `pencilStroke` handles it.
                return false
            }
            return true
        }
        if gestureRecognizer === tapGesture || gestureRecognizer === doubleTapGesture {
            if touch.type == .direct && touch.majorRadius > 42 { return false }
            if touch.type == .pencil && engine.activeTool.isInkTool { return false }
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
        switch gesture.state {
        case .began:
            lastPinchScale = 1
        case .changed:
            let scale = gesture.scale
            guard scale > 0, lastPinchScale > 0 else { return }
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
        guard gesture.state == .changed else { return }
        let translation = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        if translation != .zero {
            engine.panCamera(byScreen: CGSize(width: translation.x, height: translation.y))
            syncBoard()
        }
    }

    // MARK: Tap gestures

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let screenPoint = gesture.location(in: self)
        if engine.editingTextID != nil {
            engine.commitTextEditing()
            return
        }
        let world = engine.camera.worldPoint(for: screenPoint)
        let tool = engine.activeTool

        if tool.isInkTool {
            // Only finger taps get here; they draw a dot when finger drawing is enabled.
            if engine.fingerDraws {
                engine.addStroke(worldPoints: [(point: world, pressure: 1)], tool: tool)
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
        case .image, .eraser:
            break
        default:
            if tool.isShapeTool {
                let point = engine.gridEnabled ? CanvasGeometry.snapped(world) : world
                engine.addShape(tool: tool, at: point)
            }
        }
        syncBoard()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard engine.editingTextID == nil, engine.activeTool == .selection else { return }
        let world = engine.camera.worldPoint(for: gesture.location(in: self))
        guard let hit = engine.hitTest(atWorld: world), hit.kind == .text else { return }
        engine.beginEditingText(hit.id)
    }

    // MARK: Pencil strokes drawn by the surface

    @objc private func handlePencilStroke(_ gesture: PencilStrokeRecognizer) {
        let points = gesture.takePoints().map { engine.camera.worldPoint(for: $0) }
        switch gesture.state {
        case .began:
            guard let first = points.first else { return }
            if engine.editingTextID != nil { engine.commitTextEditing() }
            surface.beginLiveStroke(LiveStroke(points: [first], style: engine.styleForNewElement(tool: engine.activeTool)))
            surface.extendLiveStroke(with: Array(points.dropFirst()))
        case .changed:
            surface.extendLiveStroke(with: points)
        case .ended:
            surface.extendLiveStroke(with: points)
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

    // MARK: Pointer pan

    @objc private func handlePointerPan(_ gesture: UIPanGestureRecognizer) {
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
                let ids = engine.elements
                    .filter { CanvasGeometry.boundingBox(of: $0).intersects(rect) }
                    .map(\.id)
                let newSelection = Set(ids)
                if engine.selection != newSelection {
                    engine.selection = newSelection
                }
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
                // A tap-like drag creates the default-sized shape instead of a sliver.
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

    // MARK: PKCanvasViewDelegate

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isExtractingPencilStroke else { return }
        let drawing = canvasView.drawing
        guard !drawing.strokes.isEmpty else { return }

        isExtractingPencilStroke = true
        defer { isExtractingPencilStroke = false }

        // PencilKit may report a stroke a moment after it ends, when another tool is already active.
        let converted = drawing.strokes.compactMap { makeStrokeElement(from: $0) }
        // The capture canvas only ever holds the stroke that just finished.
        canvasView.drawing = PKDrawing()

        guard !converted.isEmpty else { return }
        for element in converted {
            engine.addStrokeElement(element)
        }
        syncBoard()
    }

    private func makeStrokeElement(from stroke: PKStroke) -> BoardElement? {
        let path = stroke.path
        let count = path.count
        guard count > 0 else { return nil }

        let camera = engine.camera
        let zoom = camera.zoom

        // Resample by a world-relative step so stored strokes keep an even point density at any zoom.
        let range: ClosedRange<CGFloat> = 0...CGFloat(count - 1)
        let step = max(0.35, min(2 * zoom, 3.0))
        let sampled = Array(path.interpolatedPoints(in: range, by: .distance(step)))

        var worldPoints: [(point: CGPoint, pressure: CGFloat)] = []
        worldPoints.reserveCapacity(sampled.count)
        for point in sampled {
            let world = camera.worldPoint(for: point.location)
            let force = min(max(point.force, 0), 1)
            worldPoints.append((world, 0.4 + 0.8 * force))
        }

        if worldPoints.isEmpty {
            // Dots and degenerate paths have no interpolated samples; fall back to their render bounds.
            let box = stroke.renderBounds
            guard !box.isNull, !box.isEmpty else { return nil }
            let center = camera.worldPoint(for: CGPoint(x: box.midX, y: box.midY))
            worldPoints = [(center, 1)]
        }

        return CanvasGeometry.strokeElement(
            worldPoints: limitDensity(worldPoints, maxCount: 2600),
            style: engine.styleForNewElement(tool: .pen)
        )
    }

    private func limitDensity(
        _ points: [(point: CGPoint, pressure: CGFloat)],
        maxCount: Int
    ) -> [(point: CGPoint, pressure: CGFloat)] {
        guard points.count > maxCount else { return points }
        let stride = Double(points.count) / Double(maxCount)
        return (0..<maxCount).map { index in
            points[min(Int(Double(index) * stride), points.count - 1)]
        }
    }
}
