import UIKit

/// Owns the infinite canvas on screen.
///
/// Features:
/// - 240Hz Apple Pencil recognizer completely isolated from palm/finger touches across every tool.
/// - Hold-to-Snap Shape: holding the pencil or finger steady for 0.42s at the end of a stroke snaps
///   lines, circles, rectangles, triangles and diamonds into crisp geometric shapes.
/// - Two-finger tap to Undo, three-finger tap to Redo.
/// - Study Tape tap-to-reveal for active recall, and transient fading Laser Pointer trails.
final class CanvasHostView: UIView, UIGestureRecognizerDelegate {
    let engine: CanvasEngine
    let surface = BoardSurfaceView()
    private let overlay = SelectionOverlay()
    var onOpenModal: (StructuredModalTarget) -> Void = { _ in }

    private let pinchGesture = UIPinchGestureRecognizer()
    private let twoFingerPan = UIPanGestureRecognizer()
    private let pointerPan = UIPanGestureRecognizer()
    private let tapGesture = UITapGestureRecognizer()
    private let doubleTapGesture = UITapGestureRecognizer()
    private let twoFingerTap = UITapGestureRecognizer()
    private let threeFingerTap = UITapGestureRecognizer()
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
        case correctionLasso
        case fingerDrawing
        case laserPointing
    }

    private var interaction: Interaction = .idle
    private var lastPanLocation: CGPoint = .zero
    private var lastPinchScale: CGFloat = 1
    private var lastErasePoint: CGPoint?
    private var marqueeWorld: CGRect?
    private var lassoScreenPoints: [CGPoint] = []
    private var lassoWorldPoints: [CGPoint] = []

    /// Hold-to-Snap shape state while drawing a freehand stroke.
    private var holdTimer: Timer?
    private var lastStrokeMoveScreen: CGPoint = .zero
    private var snappedFromHold: (shape: BoardElement, lineOrigin: CGPoint?)?

    /// Tracks Apple Pencil tap distance & double-tap timing so Pencil taps feel instant.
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

    deinit {
        holdTimer?.invalidate()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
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

        twoFingerTap.addTarget(self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.allowedTouchTypes = directOnly
        twoFingerTap.delegate = self
        addGestureRecognizer(twoFingerTap)

        threeFingerTap.addTarget(self, action: #selector(handleThreeFingerTap(_:)))
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.allowedTouchTypes = directOnly
        threeFingerTap.delegate = self
        addGestureRecognizer(threeFingerTap)

        pencilStroke.addTarget(self, action: #selector(handlePencilStroke(_:)))
        pencilStroke.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pencilStroke.delaysTouchesBegan = false
        pencilStroke.delaysTouchesEnded = false
        pencilStroke.cancelsTouchesInView = false
        pencilStroke.delegate = self
        addGestureRecognizer(pencilStroke)
    }

    func refreshFromEngine() {
        _ = (
            engine.elements,
            engine.selection,
            engine.camera,
            engine.paperStyle,
            engine.editingTextID,
            engine.revealedTapeIDs
        )
        syncBoard()
    }

    private func syncBoard() {
        surface.sync()
        overlay.update(
            selected: engine.selection.isEmpty ? [] : engine.selectedElements,
            marqueeWorld: marqueeWorld,
            lassoScreenPoints: lassoScreenPoints,
            camera: engine.camera,
            isDark: isDark
        )
    }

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

    // MARK: Hold-to-Snap Shape

    private func resetHoldTimer() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    private func armHoldToSnap(at screenPoint: CGPoint) {
        guard engine.holdToSnapShapes, snappedFromHold == nil else { return }
        if hypot(screenPoint.x - lastStrokeMoveScreen.x, screenPoint.y - lastStrokeMoveScreen.y) < 4,
           holdTimer != nil {
            return
        }
        lastStrokeMoveScreen = screenPoint
        holdTimer?.invalidate()
        let timer = Timer(timeInterval: 0.42, repeats: false) { [weak self] _ in
            self?.trySnapHeldStroke()
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func trySnapHeldStroke() {
        holdTimer = nil
        guard engine.holdToSnapShapes,
              snappedFromHold == nil,
              let live = surface.liveStroke,
              live.samples.count >= 6 else { return }
        let minWorldLength = 34 / max(engine.camera.zoom, 0.1)
        guard let recognized = ShapeRecognizer.recognize(
            worldPoints: live.samples,
            style: live.style,
            minimumWorldLength: minWorldLength
        ) else { return }

        let lineStart = recognized.kind == .line ? live.samples.first?.point : nil
        _ = surface.endLiveStroke()
        snappedFromHold = (recognized, lineStart)
        surface.draftElement = recognized
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func updateSnappedShapeIfNeeded(at screenPoint: CGPoint) {
        guard let current = snappedFromHold, let startWorld = current.lineOrigin else { return }
        let endWorld = engine.paperStyle == .squared
            ? CanvasGeometry.snapped(engine.camera.worldPoint(for: screenPoint))
            : engine.camera.worldPoint(for: screenPoint)
        let updated = CanvasGeometry.makeElement(tool: .line, from: startWorld, to: endWorld, style: current.shape.style)
        snappedFromHold = (updated, startWorld)
        surface.draftElement = updated
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === pencilStroke {
            return touch.type == .pencil
        }
        if pencilStroke.isTrackingPencil || touch.type != .direct {
            return false
        }
        if gestureRecognizer === pinchGesture || gestureRecognizer === twoFingerPan
            || gestureRecognizer === twoFingerTap || gestureRecognizer === threeFingerTap {
            return touch.majorRadius <= 60
        }
        if gestureRecognizer === pointerPan || gestureRecognizer === tapGesture || gestureRecognizer === doubleTapGesture {
            if touch.majorRadius > 36 { return false }
            return true
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        let navigation: Set<ObjectIdentifier> = [ObjectIdentifier(pinchGesture), ObjectIdentifier(twoFingerPan)]
        return navigation.contains(ObjectIdentifier(gestureRecognizer)) && navigation.contains(ObjectIdentifier(otherGestureRecognizer))
    }

    // MARK: Camera & Multi-finger gestures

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

    @objc private func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
        guard !pencilStroke.isTrackingPencil, gesture.state == .ended else { return }
        engine.undo()
        syncBoard()
    }

    @objc private func handleThreeFingerTap(_ gesture: UITapGestureRecognizer) {
        guard !pencilStroke.isTrackingPencil, gesture.state == .ended else { return }
        engine.redo()
        syncBoard()
    }

    // MARK: Tap & Double-Tap gestures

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

        // Tapping a Study Tape mask toggles reveal/cover immediately for smooth active-recall studying.
        if tool != .eraser,
           let hit = engine.hitTest(atWorld: world, includeLocked: true),
           hit.kind == .studyTape {
            engine.toggleStudyTape(hit.id)
            syncBoard()
            return
        }

        if tool.isInkTool {
            if isPencil || engine.fingerDraws {
                engine.addStroke(worldPoints: [(point: world, pressure: 1)], tool: tool)
                syncBoard()
            }
            return
        }

        switch tool {
        case .selection:
            if let hit = engine.hitTest(atWorld: world, includeLocked: false) {
                engine.selectOnly(hit.id)
            } else {
                engine.clearSelection()
            }
        case .text:
            engine.addText(at: world)
        case .stickyNote:
            engine.addStickyNote(at: world)
        case .eraser:
            engine.beginGestureEdit()
            engine.erase(from: world, to: world)
            engine.commitGestureEdit()
        case .correction:
            if engine.activeConversionSession != nil {
                engine.cancelConversionSession()
            }
        case .image, .laser:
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
        guard let hit = engine.hitTest(atWorld: world, includeLocked: true) else { return false }

        if hit.isLocked {
            engine.selectOnly(hit.id)
            syncBoard()
            return true
        }
        if hit.supportsInlineTextEditing {
            engine.beginEditingText(hit.id)
            syncBoard()
            return true
        }
        switch hit.kind {
        case .table:
            engine.selectOnly(hit.id)
            onOpenModal(.table(hit.id))
            return true
        case .kpiCard:
            engine.selectOnly(hit.id)
            onOpenModal(.kpi(hit.id))
            return true
        case .chart:
            engine.selectOnly(hit.id)
            onOpenModal(.chart(hit.id))
            return true
        default:
            return false
        }
    }

    // MARK: Unified 240Hz Apple Pencil handler

    @objc private func handlePencilStroke(_ gesture: PencilStrokeRecognizer) {
        let rawSamples = gesture.takeSamples()
        let tool = engine.activeTool

        if tool == .laser {
            handlePencilLaser(state: gesture.state, rawSamples: rawSamples)
            return
        }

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
            switch interaction {
            case .erasing, .correctionLasso:
                for sample in rawSamples {
                    pencilMaxTravel = max(pencilMaxTravel, hypot(sample.point.x - pencilStartScreen.x, sample.point.y - pencilStartScreen.y))
                    updatePointerInteraction(at: sample.point)
                }
            default:
                if let latest = rawSamples.last {
                    for sample in rawSamples {
                        pencilMaxTravel = max(pencilMaxTravel, hypot(sample.point.x - pencilStartScreen.x, sample.point.y - pencilStartScreen.y))
                    }
                    updatePointerInteraction(at: latest.point)
                }
            }
            syncBoard()

        case .ended:
            switch interaction {
            case .erasing, .correctionLasso:
                for sample in rawSamples {
                    pencilMaxTravel = max(pencilMaxTravel, hypot(sample.point.x - pencilStartScreen.x, sample.point.y - pencilStartScreen.y))
                    updatePointerInteraction(at: sample.point)
                }
            default:
                if let latest = rawSamples.last {
                    pencilMaxTravel = max(pencilMaxTravel, hypot(latest.point.x - pencilStartScreen.x, latest.point.y - pencilStartScreen.y))
                    updatePointerInteraction(at: latest.point)
                }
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

                let world = engine.camera.worldPoint(for: endScreen)
                if tool != .eraser,
                   let hit = engine.hitTest(atWorld: world, includeLocked: true),
                   hit.kind == .studyTape {
                    engine.toggleStudyTape(hit.id)
                    syncBoard()
                    return
                }
                if tool == .text {
                    engine.addText(at: world)
                } else if tool == .stickyNote {
                    engine.addStickyNote(at: world)
                } else if tool == .selection {
                    if let hit = engine.hitTest(atWorld: world, includeLocked: false) {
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

    private func handlePencilLaser(state: UIGestureRecognizer.State, rawSamples: [PencilStrokeRecognizer.Sample]) {
        let pts = rawSamples.map { engine.camera.worldPoint(for: $0.point) }
        switch state {
        case .began:
            cancelFingerGesturesForPencil()
            if let first = pts.first {
                surface.beginLaserStroke(at: first)
                if pts.count > 1 { surface.extendLaserStroke(with: Array(pts.dropFirst())) }
            }
        case .changed, .ended:
            if !pts.isEmpty { surface.extendLaserStroke(with: pts) }
        default:
            break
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
            resetHoldTimer()
            snappedFromHold = nil
            guard let first = samples.first, let firstRaw = rawSamples.first else { return }
            if engine.editingTextID != nil { engine.commitTextEditing() }
            pencilStartScreen = firstRaw.point
            pencilMaxTravel = 0
            lastStrokeMoveScreen = firstRaw.point
            surface.beginLiveStroke(LiveStroke(samples: [first], style: engine.styleForNewElement(tool: tool)))
            if samples.count > 1 {
                surface.extendLiveStroke(with: Array(samples.dropFirst()))
            }

        case .changed:
            if let latestScreen = rawSamples.last?.point {
                pencilMaxTravel = max(pencilMaxTravel, hypot(latestScreen.x - pencilStartScreen.x, latestScreen.y - pencilStartScreen.y))
                if snappedFromHold != nil {
                    updateSnappedShapeIfNeeded(at: latestScreen)
                    return
                }
                armHoldToSnap(at: latestScreen)
            }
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
            resetHoldTimer()
            if let snapped = snappedFromHold {
                snappedFromHold = nil
                surface.draftElement = nil
                var shape = snapped.shape
                shape.naturalZoom = engine.camera.zoom
                engine.finishCreating(shape)
                syncBoard()
                return
            }
            // Quick Pencil tap on a Study Tape toggles it even while holding the Pen.
            if pencilMaxTravel < 6, let endScreen = rawSamples.last?.point {
                let world = engine.camera.worldPoint(for: endScreen)
                if let tape = engine.hitTest(atWorld: world, includeLocked: true), tape.kind == .studyTape {
                    _ = surface.endLiveStroke()
                    engine.toggleStudyTape(tape.id)
                    syncBoard()
                    return
                }
            }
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
            resetHoldTimer()
            snappedFromHold = nil
            surface.draftElement = nil
            _ = surface.endLiveStroke()
        }
    }

    private func finishLiveStroke() {
        resetHoldTimer()
        if let snapped = snappedFromHold {
            snappedFromHold = nil
            surface.draftElement = nil
            var shape = snapped.shape
            shape.naturalZoom = engine.camera.zoom
            engine.finishCreating(shape)
            syncBoard()
            return
        }
        guard let stroke = surface.endLiveStroke(), let element = stroke.element else { return }
        engine.addStrokeElement(element)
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

        if tool == .laser {
            interaction = .laserPointing
            surface.beginLaserStroke(at: world)
            return
        }

        if tool.isInkTool {
            if engine.fingerDraws {
                interaction = .fingerDrawing
                resetHoldTimer()
                snappedFromHold = nil
                lastStrokeMoveScreen = screenPoint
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

        if tool == .correction {
            if engine.activeConversionSession != nil {
                engine.cancelConversionSession()
            }
            interaction = .correctionLasso
            lassoScreenPoints = [screenPoint]
            lassoWorldPoints = [world]
            return
        }

        if tool == .selection {
            if !engine.selectionHasLocked,
               let handle = CanvasGeometry.hitTestHandle(elements: engine.selectedElements, camera: engine.camera, screenPoint: screenPoint) {
                beginHandleInteraction(handle, world: world)
                return
            }
            if let hit = engine.hitTest(atWorld: world, includeLocked: false) {
                if !engine.selection.contains(hit.id) || engine.selectionHasLocked {
                    engine.selectOnly(hit.id)
                }
                let snapshot = engine.selectedElements.filter { !$0.isLocked }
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

        interaction = .panning
    }

    private func beginHandleInteraction(_ handle: SelectionHandle, world: CGPoint) {
        let selected = engine.selectedElements.filter { !$0.isLocked }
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

        case .correctionLasso:
            if let prev = lassoScreenPoints.last, hypot(screenPoint.x - prev.x, screenPoint.y - prev.y) < 3 {
                break
            }
            lassoScreenPoints.append(screenPoint)
            lassoWorldPoints.append(world)

        case .fingerDrawing:
            if snappedFromHold != nil {
                updateSnappedShapeIfNeeded(at: screenPoint)
            } else {
                armHoldToSnap(at: screenPoint)
                surface.extendLiveStroke(with: [world])
            }

        case .laserPointing:
            surface.extendLaserStroke(with: [world])
        }
    }

    private func endPointerInteraction(cancelled: Bool) {
        let finished = interaction
        interaction = .idle

        switch finished {
        case .idle, .panning, .laserPointing:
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

        case .correctionLasso:
            let capturedWorld = lassoWorldPoints
            let capturedScreen = lassoScreenPoints
            // Automatically clear the visual lasso circle immediately on touch lift.
            lassoScreenPoints.removeAll()
            lassoWorldPoints.removeAll()
            if !cancelled, capturedWorld.count >= 4 {
                let screenBox = CanvasGeometry.pointsBoundingBox(capturedScreen)
                if screenBox.width >= 12 || screenBox.height >= 12 {
                    engine.beginLassoCorrection(worldPolygon: capturedWorld)
                }
            }

        case .fingerDrawing:
            resetHoldTimer()
            if cancelled {
                snappedFromHold = nil
                surface.draftElement = nil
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
