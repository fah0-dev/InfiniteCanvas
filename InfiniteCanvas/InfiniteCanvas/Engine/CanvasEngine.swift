import CoreGraphics
import Foundation
import Observation
import UIKit

/// Compact differential undo/redo entry storing only changed elements and ID ordering instead of
/// full array snapshots, reducing undo memory by ~90% on large boards.
private struct HistoryDiff {
    let beforeOrder: [UUID]
    let afterOrder: [UUID]
    let beforeChanged: [UUID: BoardElement]
    let afterChanged: [UUID: BoardElement]

    static func make(from before: [BoardElement], to after: [BoardElement]) -> HistoryDiff? {
        guard before != after else { return nil }
        let beforeMap = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        let afterMap = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })

        var beforeChanged: [UUID: BoardElement] = [:]
        var afterChanged: [UUID: BoardElement] = [:]

        for (id, oldItem) in beforeMap {
            if let newItem = afterMap[id] {
                if oldItem != newItem {
                    beforeChanged[id] = oldItem
                    afterChanged[id] = newItem
                }
            } else {
                beforeChanged[id] = oldItem
            }
        }
        for (id, newItem) in afterMap where beforeMap[id] == nil {
            afterChanged[id] = newItem
        }

        return HistoryDiff(
            beforeOrder: before.map(\.id),
            afterOrder: after.map(\.id),
            beforeChanged: beforeChanged,
            afterChanged: afterChanged
        )
    }

    func applyBackward(to current: [BoardElement]) -> [BoardElement] {
        let currentMap = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        return beforeOrder.compactMap { id in
            beforeChanged[id] ?? currentMap[id]
        }
    }

    func applyForward(to current: [BoardElement]) -> [BoardElement] {
        let currentMap = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        return afterOrder.compactMap { id in
            afterChanged[id] ?? currentMap[id]
        }
    }
}

/// The heart of a board: owns the document in memory, the active tool and style, selection,
/// differential undo/redo history, spatial index, smart connectors and every operation the UI invokes.
@Observable
final class CanvasEngine {
    let boardID: UUID

    // MARK: Document

    var elements: [BoardElement] = [] {
        didSet { elementsRevision &+= 1 }
    }
    var camera = Camera()
    var paperStyle: PaperStyle = .blank {
        didSet {
            let wantsGrid = paperStyle != .blank
            if gridEnabled != wantsGrid { gridEnabled = wantsGrid }
        }
    }
    var gridEnabled = false
    /// Monotonic counter incremented on every `elements` mutation so the surface can skip diffing in O(1).
    @ObservationIgnored private(set) var elementsRevision: UInt64 = 0

    // MARK: Tool and style state

    var activeTool: BoardTool = .selection
    var penColor: RGBAColor = Palette.ink
    var penWidth: CGFloat = 4
    var highlighterColor: RGBAColor = Palette.highlightYellow
    var highlighterWidth: CGFloat = 18
    var shapeStrokeColor: RGBAColor = Palette.ink
    var shapeFillColor: RGBAColor?
    var shapeStrokeWidth: CGFloat = 4
    var textColor: RGBAColor = Palette.ink
    var fontSize: CGFloat = 28
    var fingerDraws = false
    var enhancesHandwriting = false
    /// When enabled, the eraser cuts out only the touched segment of a pen/highlighter stroke.
    var partialEraser = false
    /// When enabled, holding the Apple Pencil or finger steady at the end of a stroke snaps to a shape.
    var holdToSnapShapes = true

    // MARK: Transient UI state

    var selection: Set<UUID> = []
    var editingTextID: UUID?
    var activeConversionSession: HandwritingConversionSession?
    var viewportSize: CGSize = .zero
    /// Study Tape IDs currently peeled back so the student can verify answers underneath.
    var revealedTapeIDs: Set<UUID> = [] {
        didSet { studyStateRevision &+= 1 }
    }
    @ObservationIgnored private(set) var studyStateRevision: UInt64 = 0
    /// Presentation / Pitch mode hides chrome and steps cleanly across `.frame` sections.
    var isPresenting = false
    var activePresentationFrameIndex = 0

    @ObservationIgnored private(set) var revision: UInt64 = 0
    @ObservationIgnored private(set) var isDirty = false
    @ObservationIgnored var thumbnailIsOutdated = false
    @ObservationIgnored private var cachedSpatial: (revision: UInt64, index: SpatialIndex)?

    // MARK: Differential history

    private static let maxUndoSteps = 200
    private var undoStack: [HistoryDiff] = []
    private var redoStack: [HistoryDiff] = []
    @ObservationIgnored private var gestureSnapshot: [BoardElement]?
    private var clipboard: [BoardElement] = []
    @ObservationIgnored private var pasteStep: CGFloat = 0
    @ObservationIgnored private var initialized = false

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var canPaste: Bool { !clipboard.isEmpty }

    init(boardID: UUID, document: BoardDocument) {
        self.boardID = boardID
        self.elements = document.elements
        self.camera = document.camera
        let resolvedStyle = document.effectivePaperStyle
        self.paperStyle = resolvedStyle
        self.gridEnabled = resolvedStyle != .blank
        self.initialized = document.initialized
    }

    // MARK: Spatial index

    private var spatialIndex: SpatialIndex? {
        guard elements.count >= 64 else { return nil }
        if let cachedSpatial, cachedSpatial.revision == elementsRevision {
            return cachedSpatial.index
        }
        let built = SpatialIndex(elements: elements)
        cachedSpatial = (elementsRevision, built)
        return built
    }

    // MARK: Persistence

    func snapshotDocument() -> BoardDocument {
        BoardDocument(
            elements: elements,
            camera: camera,
            gridEnabled: paperStyle != .blank,
            paperStyle: paperStyle,
            initialized: initialized
        )
    }

    func markDirty() {
        revision &+= 1
        isDirty = true
        thumbnailIsOutdated = true
    }

    /// An autosave may finish after the next stroke has already started.
    func markSaved(revision savedRevision: UInt64) {
        if savedRevision == revision { isDirty = false }
    }

    /// A brand-new board centers `(0, 0)`, while a template board fits its initial content comfortably.
    func centerInitialViewIfNeeded() {
        guard !initialized, viewportSize.width > 0, viewportSize.height > 0 else { return }
        initialized = true
        guard camera.origin == .zero, camera.zoom == 1 else { return }
        if elements.isEmpty {
            camera.origin = CGPoint(x: -viewportSize.width / 2, y: -viewportSize.height / 2)
            markDirty()
        } else {
            zoomToFit()
        }
    }

    // MARK: Camera & Frames

    var frames: [BoardElement] {
        elements
            .filter { $0.kind == .frame }
            .sorted { (round($0.frame.minY / 80), $0.frame.minX) < (round($1.frame.minY / 80), $1.frame.minX) }
    }

    func panCamera(byScreen delta: CGSize) {
        guard delta != .zero else { return }
        camera.pan(byScreen: delta)
        markDirty()
    }

    func zoomCamera(by factor: CGFloat, around screenPoint: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        let before = camera
        camera.zoom(by: factor, around: screenPoint)
        if camera != before { markDirty() }
    }

    func zoomIn() {
        zoomCamera(by: 1.25, around: viewportCenter)
    }

    func zoomOut() {
        zoomCamera(by: 0.8, around: viewportCenter)
    }

    func resetZoom() {
        guard viewportSize.width > 0 else { return }
        let screenCenter = viewportCenter
        let anchor = camera.worldPoint(for: screenCenter)
        camera.zoom = 1
        camera.origin = CGPoint(x: anchor.x - screenCenter.x, y: anchor.y - screenCenter.y)
        markDirty()
    }

    func zoomToFit() {
        guard let content = CanvasGeometry.boundingBox(of: elements) else { return }
        fitWorldRect(content, padding: 64)
    }

    func focusOnFrame(_ frameElement: BoardElement) {
        fitWorldRect(CanvasGeometry.boundingBox(of: frameElement), padding: 44)
    }

    func fitWorldRect(_ rect: CGRect, padding: CGFloat = 56) {
        guard viewportSize.width > 0, viewportSize.height > 0 else { return }
        let scaleX = max(viewportSize.width - padding * 2, 60) / max(rect.width, 1)
        let scaleY = max(viewportSize.height - padding * 2, 60) / max(rect.height, 1)
        let zoom = min(max(min(scaleX, scaleY), Camera.minZoom), min(Camera.maxZoom, 2.5))
        camera.zoom = zoom
        camera.origin = CGPoint(
            x: rect.midX - viewportSize.width / 2 / zoom,
            y: rect.midY - viewportSize.height / 2 / zoom
        )
        markDirty()
    }

    func startPresentation() {
        let allFrames = frames
        guard !allFrames.isEmpty else { return }
        commitTextEditing()
        clearSelection()
        isPresenting = true
        activePresentationFrameIndex = 0
        focusOnFrame(allFrames[0])
    }

    func stepPresentation(by offset: Int) {
        let allFrames = frames
        guard !allFrames.isEmpty else {
            isPresenting = false
            return
        }
        let next = min(max(activePresentationFrameIndex + offset, 0), allFrames.count - 1)
        activePresentationFrameIndex = next
        focusOnFrame(allFrames[next])
    }

    func stopPresentation() {
        isPresenting = false
    }

    var viewportCenter: CGPoint {
        CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
    }

    func defaultInsertionCenter() -> CGPoint {
        guard viewportSize.width > 0 else { return .zero }
        return camera.worldPoint(for: viewportCenter)
    }

    // MARK: Differential Undo / Redo

    func beginGestureEdit() {
        gestureSnapshot = elements
    }

    func commitGestureEdit() {
        guard let snapshot = gestureSnapshot else { return }
        gestureSnapshot = nil
        pushUndo(from: snapshot)
    }

    func cancelGestureEdit() {
        guard let snapshot = gestureSnapshot else { return }
        gestureSnapshot = nil
        elements = snapshot
        pruneSelection()
    }

    private func pushUndo(from before: [BoardElement]) {
        guard let diff = HistoryDiff.make(from: before, to: elements) else { return }
        undoStack.append(diff)
        if undoStack.count > Self.maxUndoSteps {
            undoStack.removeFirst(undoStack.count - Self.maxUndoSteps)
        }
        redoStack.removeAll()
        markDirty()
    }

    /// Runs a discrete change as one undoable step.
    func perform(_ action: () -> Void) {
        let before = elements
        action()
        if let diff = HistoryDiff.make(from: before, to: elements) {
            undoStack.append(diff)
            if undoStack.count > Self.maxUndoSteps {
                undoStack.removeFirst(undoStack.count - Self.maxUndoSteps)
            }
            redoStack.removeAll()
            markDirty()
        } else {
            markDirty()
        }
    }

    func undo() {
        if editingTextID != nil { commitTextEditing() }
        if gestureSnapshot != nil { commitGestureEdit() }
        guard let diff = undoStack.popLast() else { return }
        redoStack.append(diff)
        elements = diff.applyBackward(to: elements)
        pruneSelection()
        markDirty()
    }

    func redo() {
        if editingTextID != nil { commitTextEditing() }
        if gestureSnapshot != nil { commitGestureEdit() }
        guard let diff = redoStack.popLast() else { return }
        undoStack.append(diff)
        elements = diff.applyForward(to: elements)
        pruneSelection()
        markDirty()
    }

    // MARK: Element access & Smart Connectors

    func element(_ id: UUID) -> BoardElement? {
        elements.first { $0.id == id }
    }

    func replaceElements(_ updated: [BoardElement]) {
        guard !updated.isEmpty else { return }
        let movedIDs = Set(updated.map(\.id))
        var replacements = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
        for index in elements.indices {
            if let replacement = replacements.removeValue(forKey: elements[index].id) {
                elements[index] = replacement
            }
        }
        syncConnectedArrows(affecting: movedIDs)
        markDirty()
    }

    /// Keeps any arrow/line attached to `movedIDs` glued to the moved elements' boundaries.
    private func syncConnectedArrows(affecting movedIDs: Set<UUID>) {
        guard !movedIDs.isEmpty else { return }
        var lookup: [UUID: BoardElement]?
        for index in elements.indices {
            let item = elements[index]
            guard item.kind == .arrow || item.kind == .line else { continue }
            guard !movedIDs.contains(item.id) else { continue }
            let touchesStart = item.startTargetID.map { movedIDs.contains($0) } ?? false
            let touchesEnd = item.endTargetID.map { movedIDs.contains($0) } ?? false
            guard touchesStart || touchesEnd else { continue }

            if lookup == nil {
                lookup = Dictionary(uniqueKeysWithValues: elements.map { ($0.id, $0) })
            }
            guard let map = lookup, item.points.count >= 2 else { continue }

            var worldStart = CanvasGeometry.worldPoint(fromLocal: item.points[0].point, in: item)
            var worldEnd = CanvasGeometry.worldPoint(fromLocal: item.points[1].point, in: item)

            if let sID = item.startTargetID, let sTarget = map[sID],
               let eID = item.endTargetID, let eTarget = map[eID] {
                let anchors = CanvasGeometry.connectorAnchorPoints(from: sTarget, to: eTarget)
                worldStart = anchors.start
                worldEnd = anchors.end
            } else if let sID = item.startTargetID, let sTarget = map[sID] {
                worldStart = CanvasGeometry.boundaryIntersection(of: sTarget, toward: worldEnd)
            } else if let eID = item.endTargetID, let eTarget = map[eID] {
                worldEnd = CanvasGeometry.boundaryIntersection(of: eTarget, toward: worldStart)
            }

            let box = CanvasGeometry.normalizedRect(worldStart, worldEnd)
            var updated = item
            updated.frame = box
            updated.rotation = 0
            updated.points = [
                InkPoint(x: worldStart.x - box.minX, y: worldStart.y - box.minY),
                InkPoint(x: worldEnd.x - box.minX, y: worldEnd.y - box.minY),
            ]
            elements[index] = updated
        }
    }

    private func bindConnectorTargets(_ connector: inout BoardElement) {
        guard (connector.kind == .arrow || connector.kind == .line), connector.points.count >= 2 else { return }
        var worldStart = CanvasGeometry.worldPoint(fromLocal: connector.points[0].point, in: connector)
        var worldEnd = CanvasGeometry.worldPoint(fromLocal: connector.points[1].point, in: connector)
        let startHit = CanvasGeometry.snapConnectorTarget(at: worldStart, elements: elements, excluding: [connector.id])
        let endHit = CanvasGeometry.snapConnectorTarget(at: worldEnd, elements: elements, excluding: Set([connector.id, startHit?.id].compactMap { $0 }))
        connector.startTargetID = startHit?.id
        connector.endTargetID = endHit?.id

        if let s = startHit, let e = endHit {
            let anchors = CanvasGeometry.connectorAnchorPoints(from: s, to: e)
            worldStart = anchors.start
            worldEnd = anchors.end
        } else if let s = startHit {
            worldStart = CanvasGeometry.boundaryIntersection(of: s, toward: worldEnd)
        } else if let e = endHit {
            worldEnd = CanvasGeometry.boundaryIntersection(of: e, toward: worldStart)
        } else {
            return
        }

        let box = CanvasGeometry.normalizedRect(worldStart, worldEnd)
        connector.frame = box
        connector.rotation = 0
        connector.points = [
            InkPoint(x: worldStart.x - box.minX, y: worldStart.y - box.minY),
            InkPoint(x: worldEnd.x - box.minX, y: worldEnd.y - box.minY),
        ]
    }

    func removeElements(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var removedGroupedItem = false
        elements.removeAll { element in
            guard ids.contains(element.id) else { return false }
            if element.groupID != nil { removedGroupedItem = true }
            return true
        }
        revealedTapeIDs.subtract(ids)
        pruneSelection(checkGroups: removedGroupedItem)
        markDirty()
    }

    /// Erases unlocked elements along `(start, end)`. In partial mode, strokes are sliced instead of
    /// deleted whole; locked items and section frames stay untouched.
    func erase(from start: CGPoint, to end: CGPoint) {
        let tolerance = 10 / max(camera.zoom, 0.05)
        let sweep = CGRect(
            x: min(start.x, end.x) - tolerance - 24,
            y: min(start.y, end.y) - tolerance - 24,
            width: abs(end.x - start.x) + (tolerance + 24) * 2,
            height: abs(end.y - start.y) + (tolerance + 24) * 2
        )
        let candidates = spatialIndex?.candidateIndices(in: sweep)

        if partialEraser {
            erasePartially(from: start, to: end, candidateIndices: candidates, tolerance: tolerance)
            return
        }

        let touched = CanvasGeometry.elementsTouched(
            from: start,
            to: end,
            elements: elements,
            candidateIndices: candidates,
            tolerance: tolerance
        )
        guard !touched.isEmpty else { return }
        let groups = Set(touched.compactMap(\.groupID))
        var ids = Set(touched.map(\.id))
        if !groups.isEmpty {
            for element in elements where !element.isLocked {
                if let group = element.groupID, groups.contains(group) { ids.insert(element.id) }
            }
        }
        removeElements(ids)
    }

    private func erasePartially(
        from start: CGPoint,
        to end: CGPoint,
        candidateIndices: [Int]?,
        tolerance: CGFloat
    ) {
        let indicesToInspect = candidateIndices ?? Array(elements.indices)
        var replacements: [(index: Int, pieces: [BoardElement])] = []
        var nonStrokeRemovals: Set<UUID> = []

        for index in indicesToInspect where index < elements.count {
            let element = elements[index]
            guard !element.isLocked, element.kind != .frame else { continue }
            if element.kind == .stroke {
                if let pieces = CanvasGeometry.splitStroke(element, erasingFrom: start, to: end, tolerance: tolerance) {
                    replacements.append((index, pieces))
                }
            } else if !CanvasGeometry.elementsTouched(from: start, to: end, elements: [element], tolerance: tolerance).isEmpty {
                nonStrokeRemovals.insert(element.id)
            }
        }

        guard !replacements.isEmpty || !nonStrokeRemovals.isEmpty else { return }
        for item in replacements.reversed() {
            elements.replaceSubrange(item.index...item.index, with: item.pieces)
        }
        if !nonStrokeRemovals.isEmpty {
            removeElements(nonStrokeRemovals)
        } else {
            pruneSelection(checkGroups: true)
            markDirty()
        }
    }

    // MARK: Selection & Locking

    var selectedElements: [BoardElement] {
        elements.filter { selection.contains($0.id) }
    }

    var primarySelectedStyle: ElementStyle? {
        selectedElements.first?.style
    }

    var selectedKinds: Set<ElementKind> {
        Set(selectedElements.map(\.kind))
    }

    var selectionHasLocked: Bool {
        selectedElements.contains(where: \.isLocked)
    }

    func setSelectionLocked(_ locked: Bool) {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform {
            for index in elements.indices where ids.contains(elements[index].id) {
                elements[index].isLocked = locked
            }
        }
    }

    func toggleSelectionLock() {
        setSelectionLocked(!selectionHasLocked)
    }

    func pruneSelection(checkGroups: Bool = true) {
        if checkGroups {
            pruneSingleElementGroups()
        }
        guard !selection.isEmpty || editingTextID != nil else { return }
        let valid = Set(elements.map(\.id))
        if !selection.isSubset(of: valid) {
            selection = selection.intersection(valid)
        }
        if let editing = editingTextID, !valid.contains(editing) {
            editingTextID = nil
        }
    }

    private func pruneSingleElementGroups() {
        var counts: [UUID: Int] = [:]
        for element in elements {
            if let group = element.groupID {
                counts[group, default: 0] += 1
            }
        }
        guard counts.values.contains(where: { $0 < 2 }) else { return }
        for index in elements.indices {
            if let group = elements[index].groupID, (counts[group] ?? 0) < 2 {
                elements[index].groupID = nil
            }
        }
    }

    func expandedSelection(for id: UUID) -> Set<UUID> {
        guard let target = element(id) else { return [] }
        guard let group = target.groupID else { return [id] }
        return Set(elements.filter { $0.groupID == group }.map(\.id))
    }

    func selectOnly(_ id: UUID) {
        selection = expandedSelection(for: id)
    }

    func selectMarquee(in worldRect: CGRect) {
        let hit = elements.filter { element in
            guard !element.isLocked else { return false }
            let box = CanvasGeometry.boundingBox(of: element)
            if element.kind == .frame {
                // Only select a section frame if the marquee completely encloses it.
                return worldRect.contains(box)
            }
            return box.intersects(worldRect)
        }
        let groups = Set(hit.compactMap(\.groupID))
        var ids = Set(hit.map(\.id))
        if !groups.isEmpty {
            for element in elements where !element.isLocked {
                if let group = element.groupID, groups.contains(group) {
                    ids.insert(element.id)
                }
            }
        }
        if selection != ids {
            selection = ids
        }
    }

    func clearSelection() {
        selection = []
    }

    func selectAll() {
        if editingTextID != nil { commitTextEditing() }
        let unlocked = elements.filter { !$0.isLocked }.map(\.id)
        let targetIDs = unlocked.isEmpty ? elements.map(\.id) : unlocked
        guard !targetIDs.isEmpty else { return }
        activeTool = .selection
        selection = Set(targetIDs)
    }

    func hitTest(atWorld point: CGPoint, toleranceScreen: CGFloat = 8, includeLocked: Bool = true) -> BoardElement? {
        let tolerance = toleranceScreen / max(camera.zoom, 0.05)
        if let spatial = spatialIndex {
            let probe = CGRect(x: point.x - tolerance - 20, y: point.y - tolerance - 20, width: (tolerance + 20) * 2, height: (tolerance + 20) * 2)
            let indices = spatial.candidateIndices(in: probe)
            for index in indices.reversed() where index < elements.count {
                let candidate = elements[index]
                if !includeLocked && candidate.isLocked { continue }
                if CanvasGeometry.hitTest(point, element: candidate, tolerance: tolerance) {
                    return candidate
                }
            }
            // Frames can exceed the spatial cell cap (`64` cells); fall back to checking any frames.
            for frameItem in elements.reversed() where frameItem.kind == .frame {
                if !includeLocked && frameItem.isLocked { continue }
                if CanvasGeometry.hitTest(point, element: frameItem, tolerance: tolerance) {
                    return frameItem
                }
            }
            return nil
        }
        return CanvasGeometry.hitTest(point, elements: elements, tolerance: tolerance, includeLocked: includeLocked)
    }

    // MARK: Study Tape (Active Recall)

    var hasStudyTapes: Bool {
        elements.contains { $0.kind == .studyTape }
    }

    var allStudyTapesRevealed: Bool {
        let tapeIDs = Set(elements.filter { $0.kind == .studyTape }.map(\.id))
        return !tapeIDs.isEmpty && tapeIDs.isSubset(of: revealedTapeIDs)
    }

    func toggleStudyTape(_ id: UUID) {
        if revealedTapeIDs.contains(id) {
            revealedTapeIDs.remove(id)
        } else {
            revealedTapeIDs.insert(id)
        }
    }

    func setAllStudyTapesRevealed(_ revealed: Bool) {
        if revealed {
            revealedTapeIDs = Set(elements.filter { $0.kind == .studyTape }.map(\.id))
        } else {
            revealedTapeIDs = []
        }
    }

    // MARK: Tools & Paper

    func setTool(_ tool: BoardTool) {
        if editingTextID != nil { commitTextEditing() }
        if gestureSnapshot != nil { commitGestureEdit() }
        if activeConversionSession != nil { activeConversionSession = nil }
        activeTool = tool
        if tool != .selection {
            selection = []
        }
        CrashDiagnostics.shared.recordBreadcrumb("Switched tool to \(tool.rawValue)")
    }

    func toggleGrid() {
        paperStyle = paperStyle == .blank ? .dots : .blank
        markDirty()
    }

    func setPaperStyle(_ style: PaperStyle) {
        paperStyle = style
        markDirty()
    }

    func styleForNewElement(tool: BoardTool) -> ElementStyle {
        switch tool {
        case .pen:
            return ElementStyle.pen(color: penColor, width: penWidth)
        case .highlighter:
            return ElementStyle.highlighter(color: highlighterColor, width: highlighterWidth)
        case .rectangle, .square, .ellipse, .triangle, .diamond, .arrow, .line, .frame:
            return ElementStyle.shape(stroke: shapeStrokeColor, fill: shapeFillColor, width: shapeStrokeWidth)
        case .studyTape:
            return ElementStyle.shape(stroke: Palette.orange, fill: Palette.highlightYellow, width: 2)
        case .stickyNote:
            return ElementStyle.sticky(fill: shapeFillColor ?? Palette.fillYellow, text: Palette.ink, fontSize: 22)
        case .text:
            return ElementStyle.text(color: textColor, fontSize: fontSize)
        default:
            return ElementStyle.pen(color: penColor, width: penWidth)
        }
    }

    // MARK: Creating elements & Templates

    func finishCreating(_ element: BoardElement) {
        var element = element
        bindConnectorTargets(&element)
        perform {
            if element.kind == .frame {
                let insertAt = elements.firstIndex(where: { $0.kind != .frame }) ?? elements.endIndex
                elements.insert(element, at: insertAt)
            } else {
                elements.append(element)
            }
            selection = [element.id]
        }
        recordColorUse(of: element)
        activeTool = .selection
    }

    private func recordColorUse(of element: BoardElement) {
        switch element.kind {
        case .image, .table, .kpiCard, .chart, .studyTape:
            return
        default:
            ColorUsageStore.shared.record(
                element.style.stroke,
                slot: element.style.isHighlighter ? .highlighter : .ink
            )
        }
    }

    func addShape(tool: BoardTool, at point: CGPoint) {
        let element = CanvasGeometry.defaultShape(tool: tool, at: point, style: styleForNewElement(tool: tool))
        finishCreating(element)
    }

    func addElement(_ element: BoardElement, select: Bool = true) {
        var element = element
        if self.element(element.id) != nil { element.id = UUID() }
        perform {
            if element.kind == .frame {
                let insertAt = elements.firstIndex(where: { $0.kind != .frame }) ?? elements.endIndex
                elements.insert(element, at: insertAt)
            } else {
                elements.append(element)
            }
            if select { selection = expandedSelection(for: element.id) }
        }
    }

    @discardableResult
    func addStickyNote(at worldCenter: CGPoint? = nil, fill: RGBAColor = Palette.fillYellow, text: String = "") -> UUID {
        let center = worldCenter ?? defaultInsertionCenter()
        let size = CGSize(width: 240, height: 170)
        let note = BoardElement(
            kind: .stickyNote,
            frame: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height),
            style: .sticky(fill: fill, fontSize: 21),
            text: text
        )
        addElement(note, select: text.isEmpty ? false : true)
        if text.isEmpty {
            beginEditingText(note.id)
        }
        activeTool = .selection
        return note.id
    }

    @discardableResult
    func addTable(at worldCenter: CGPoint? = nil, data: TableData = .defaultFinancial()) -> UUID {
        let center = worldCenter ?? defaultInsertionCenter()
        let size = CGSize(width: 520, height: 240)
        let table = BoardElement(
            kind: .table,
            frame: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height),
            style: .shape(stroke: Palette.ink, fill: nil, width: 1.5),
            tableData: data
        )
        addElement(table)
        activeTool = .selection
        return table.id
    }

    @discardableResult
    func addKPICard(at worldCenter: CGPoint? = nil, data: KPIData = .defaultMetric()) -> UUID {
        let center = worldCenter ?? defaultInsertionCenter()
        let size = CGSize(width: 270, height: 132)
        let card = BoardElement(
            kind: .kpiCard,
            frame: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height),
            style: .shape(stroke: Palette.ink, fill: Palette.fillGreen, width: 1.5),
            kpiData: data
        )
        addElement(card)
        activeTool = .selection
        return card.id
    }

    @discardableResult
    func addChart(at worldCenter: CGPoint? = nil, data: ChartData? = nil) -> UUID {
        let center = worldCenter ?? defaultInsertionCenter()
        let size = CGSize(width: 440, height: 250)
        let payload = data ?? ChartData(
            kind: .bar,
            title: "توزيع التكاليف والإيرادات",
            labels: ["الإيرادات", "التشغيل", "التسويق"],
            values: [25_000, 6_500, 8_000]
        )
        let chart = BoardElement(
            kind: .chart,
            frame: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height),
            style: .shape(stroke: Palette.blue, fill: nil, width: 1.5),
            chartData: payload
        )
        addElement(chart)
        activeTool = .selection
        return chart.id
    }

    /// Inserts a coordinate plane in the middle of the screen as one selected, undoable group.
    func addGraph(range: Int, curves: [GraphBuilder.Curve]) {
        commitTextEditing()
        let built = GraphBuilder.elements(center: defaultInsertionCenter(), range: range, curves: curves)
        perform {
            elements.append(contentsOf: built)
            selection = Set(built.map(\.id))
        }
        activeTool = .selection
    }

    @discardableResult
    func addChartFromTable(_ tableID: UUID, kind: ChartData.ChartKind) -> UUID? {
        guard let tableElement = element(tableID), let data = tableElement.tableData else { return nil }
        let series = data.chartSeries()
        guard !series.labels.isEmpty else { return nil }
        let origin = CGPoint(x: tableElement.frame.maxX + 40 + 220, y: tableElement.frame.midY)
        return addChart(
            at: origin,
            data: ChartData(
                kind: kind,
                title: data.title.isEmpty ? "Chart" : data.title,
                labels: series.labels,
                values: series.values
            )
        )
    }

    func updateTable(_ id: UUID, data: TableData) {
        guard let index = elements.firstIndex(where: { $0.id == id }) else { return }
        perform {
            elements[index].tableData = data
            let rowCount = 1 + max(data.rows.count, 1) + (data.summaryMode == .none ? 0 : 1)
            let minHeight = CGFloat(rowCount) * 40 + (data.title.isEmpty ? 0 : 36)
            if elements[index].frame.height < minHeight {
                elements[index].frame.size.height = minHeight
            }
        }
    }

    func updateKPI(_ id: UUID, data: KPIData) {
        guard let index = elements.firstIndex(where: { $0.id == id }) else { return }
        perform {
            elements[index].kpiData = data
        }
    }

    func updateChart(_ id: UUID, data: ChartData) {
        guard let index = elements.firstIndex(where: { $0.id == id }) else { return }
        perform {
            elements[index].chartData = data
        }
    }

    func insertTemplate(_ template: BoardTemplateKind) {
        let anchor: CGPoint
        if let existing = CanvasGeometry.boundingBox(of: elements) {
            anchor = CGPoint(x: existing.maxX + 740, y: existing.midY)
        } else {
            anchor = defaultInsertionCenter()
        }
        let built = template.buildElements(around: anchor)
        let newFrames = built.filter { $0.kind == .frame }
        let newOthers = built.filter { $0.kind != .frame }
        perform {
            if !newFrames.isEmpty {
                let frameInsert = elements.firstIndex(where: { $0.kind != .frame }) ?? elements.endIndex
                elements.insert(contentsOf: newFrames, at: frameInsert)
            }
            elements.append(contentsOf: newOthers)
            selection = []
        }
        if let box = CanvasGeometry.boundingBox(of: built) {
            fitWorldRect(box, padding: 48)
        }
        activeTool = .selection
    }

    func addStroke(worldPoints: [(point: CGPoint, pressure: CGFloat)], tool: BoardTool) {
        guard let element = CanvasGeometry.strokeElement(
            worldPoints: worldPoints,
            style: styleForNewElement(tool: tool)
        ) else { return }
        addStrokeElement(element)
    }

    func addStrokeElement(_ element: BoardElement) {
        var element = element
        // Undo snapshots index each insertion by its own identity.
        if self.element(element.id) != nil { element.id = UUID() }
        element.naturalZoom = camera.zoom
        if enhancesHandwriting, element.isPenStroke {
            element = HandwritingEnhancer.smoothed(element, unit: 1 / camera.zoom)
        }
        perform {
            elements.append(element)
        }
        recordColorUse(of: element)
    }

    // MARK: Text, Sticky Notes, Labels & Magic Math

    @discardableResult
    func addText(at worldPoint: CGPoint) -> UUID {
        beginGestureEdit()
        let style = ElementStyle.text(color: textColor, fontSize: fontSize)
        let size = TextLayout.size(of: "", fontSize: fontSize)
        let element = BoardElement(kind: .text, frame: CGRect(origin: worldPoint, size: size), style: style, text: "")
        elements.append(element)
        selection = []
        editingTextID = element.id
        activeTool = .selection
        markDirty()
        return element.id
    }

    func beginEditingText(_ id: UUID) {
        guard editingTextID == nil, let target = element(id), target.supportsInlineTextEditing, !target.isLocked else { return }
        editingTextID = id
        selection = []
        beginGestureEdit()
    }

    func updateEditingText(_ newText: String) {
        guard let id = editingTextID, let index = elements.firstIndex(where: { $0.id == id }) else { return }
        var updated = elements[index]
        updated.text = newText
        if updated.kind == .text {
            updated.frame = CGRect(
                origin: updated.frame.origin,
                size: TextLayout.size(of: newText, fontSize: updated.style.fontSize, fontStyle: updated.style.fontStyle)
            )
        }
        elements[index] = updated
        markDirty()
    }

    func commitTextEditing() {
        guard let id = editingTextID else { return }
        editingTextID = nil
        if let index = elements.firstIndex(where: { $0.id == id }) {
            let current = elements[index]
            let trimmed = current.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if current.kind == .text && trimmed.isEmpty {
                elements.remove(at: index)
            } else {
                // Magic Math: automatically solve lines ending with `=` in text and sticky notes!
                let solved = MathEvaluator.resolveEquations(in: current.text)
                if solved != current.text {
                    elements[index].text = solved
                    if current.kind == .text {
                        elements[index].frame.size = TextLayout.size(
                            of: solved,
                            fontSize: current.style.fontSize,
                            fontStyle: current.style.fontStyle
                        )
                    }
                }
            }
        }
        commitGestureEdit()
    }

    func cancelTextEditing() {
        guard editingTextID != nil else { return }
        editingTextID = nil
        cancelGestureEdit()
    }

    /// Evaluates selected typed equations or handwritten ink arithmetic and writes the result on the board.
    @discardableResult
    func calculateSelectionMath() async -> String? {
        // 1. Typed text / sticky notes in selection: solve any `expr =` or pure `expr`.
        let typedTargets = selectedElements.filter { ($0.kind == .text || $0.kind == .stickyNote) && !$0.isLocked }
        for item in typedTargets {
            let solved = MathEvaluator.resolveEquations(in: item.text.hasSuffix("=") ? item.text : "\(item.text) =")
            if solved != "\(item.text) =", let idx = elements.firstIndex(where: { $0.id == item.id }) {
                perform {
                    elements[idx].text = solved
                    if elements[idx].kind == .text {
                        elements[idx].frame.size = TextLayout.size(
                            of: solved,
                            fontSize: elements[idx].style.fontSize,
                            fontStyle: elements[idx].style.fontStyle
                        )
                    }
                }
                return solved
            }
        }

        // 2. Handwritten pen strokes: read with Vision OCR and evaluate with MathEvaluator.
        let ink = selectedElements.filter(\.isPenStroke)
        guard !ink.isEmpty,
              let recognized = try? await HandwritingReader.text(in: ink),
              let evaluated = MathEvaluator.evaluateHandwriting(recognized) else {
            return nil
        }
        let inkIDs = Set(ink.map(\.id))
        let display = "= \(evaluated.formattedResult)"
        insertAnswerBesideInk(display, sourceInk: ink, sourceIDs: inkIDs)
        return "\(evaluated.expression) = \(evaluated.formattedResult)"
    }

    private func insertAnswerBesideInk(_ answer: String, sourceInk: [BoardElement], sourceIDs: Set<UUID>) {
        guard let box = CanvasGeometry.boundingBox(of: sourceInk) else { return }
        var style = ElementStyle.text(color: Palette.blue, fontSize: fontSize * sizeScale(of: sourceInk))
        style.fontSize = max(min(style.fontSize, 96), 18)
        let size = TextLayout.size(of: answer, fontSize: style.fontSize)
        let origin = CGPoint(x: box.maxX + 14, y: box.midY - size.height * 0.5)
        let element = BoardElement(kind: .text, frame: CGRect(origin: origin, size: size), style: style, text: answer)
        _ = sourceIDs
        addElement(element)
    }

    func insertText(_ text: String, sourceIDs: Set<UUID>, replacing: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sources = elements.filter { sourceIDs.contains($0.id) }

        var style = ElementStyle.text(color: textColor, fontSize: fontSize)
        if let textItem = sources.first(where: { $0.kind == .text }) {
            style = textItem.style
        } else if !sources.isEmpty {
            style.fontSize = fontSize * sizeScale(of: sources)
            if let ink = sources.first(where: \.isPenStroke) { style.stroke = ink.style.stroke }
        }

        let size = TextLayout.size(of: trimmed, fontSize: style.fontSize, fontStyle: style.fontStyle)
        let origin: CGPoint
        if let box = CanvasGeometry.boundingBox(of: sources) {
            let x = TextLayout.isRightToLeft(trimmed) ? box.maxX - size.width : box.minX
            origin = CGPoint(x: x, y: replacing ? box.minY : box.maxY + style.fontSize * 0.5)
        } else {
            let center = defaultInsertionCenter()
            origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        }

        let element = BoardElement(kind: .text, frame: CGRect(origin: origin, size: size), style: style, text: trimmed)
        perform {
            if replacing {
                elements.removeAll { sourceIDs.contains($0.id) && !$0.isLocked }
                pruneSingleElementGroups()
            }
            elements.append(element)
            selection = [element.id]
        }
        activeTool = .selection
    }

    // MARK: Images

    @discardableResult
    func insertImage(_ image: UIImage, at worldCenter: CGPoint? = nil) -> UUID? {
        guard let imageID = BoardStore.shared.storeImage(image) else { return nil }
        let pixelWidth = CGFloat(image.cgImage?.width ?? Int(image.size.width))
        let pixelHeight = CGFloat(image.cgImage?.height ?? Int(image.size.height))
        let largest = max(pixelWidth, pixelHeight, 1)
        let maxSide: CGFloat = 420
        var scale: CGFloat = 1
        if largest > maxSide {
            scale = maxSide / largest
        } else if largest < 160 {
            scale = 160 / largest
        }
        let width = max(pixelWidth * scale, 1)
        let height = max(pixelHeight * scale, 1)
        let center = worldCenter ?? defaultInsertionCenter()
        let frame = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        let element = BoardElement(
            kind: .image,
            frame: frame,
            style: ElementStyle.pen(color: Palette.ink, width: 2),
            imageID: imageID
        )
        perform {
            elements.append(element)
            selection = [element.id]
        }
        activeTool = .selection
        return element.id
    }

    // MARK: Selection actions

    func deleteSelection() {
        let deletable = Set(selectedElements.filter { !$0.isLocked }.map(\.id))
        guard !deletable.isEmpty else { return }
        perform {
            elements.removeAll { deletable.contains($0.id) }
            revealedTapeIDs.subtract(deletable)
            pruneSingleElementGroups()
            selection.subtract(deletable)
            editingTextID = nil
        }
    }

    func duplicateSelection() {
        guard !selection.isEmpty else { return }
        let offset = CGPoint(x: CanvasGeometry.gridSpacing, y: CanvasGeometry.gridSpacing)
        let copies = makeCopies(of: selectedElements, offset: offset)
        perform {
            elements.append(contentsOf: copies)
            selection = Set(copies.map(\.id))
        }
    }

    func copySelection() {
        guard !selection.isEmpty else { return }
        clipboard = selectedElements
        pasteStep = 0
    }

    func paste() {
        guard !clipboard.isEmpty else { return }
        pasteStep += 1
        let offset = CGPoint(x: CanvasGeometry.gridSpacing * pasteStep, y: CanvasGeometry.gridSpacing * pasteStep)
        let copies = makeCopies(of: clipboard, offset: offset)
        perform {
            elements.append(contentsOf: copies)
            selection = Set(copies.map(\.id))
        }
        if activeTool != .selection { activeTool = .selection }
    }

    private func makeCopies(of originals: [BoardElement], offset: CGPoint) -> [BoardElement] {
        var groupMap: [UUID: UUID] = [:]
        var idMap: [UUID: UUID] = [:]
        for item in originals { idMap[item.id] = UUID() }

        return originals.map { original in
            var copy = original
            copy.id = idMap[original.id] ?? UUID()
            copy.isLocked = false
            copy.frame = original.frame.offsetBy(dx: offset.x, dy: offset.y)
            if let s = original.startTargetID { copy.startTargetID = idMap[s] ?? s }
            if let e = original.endTargetID { copy.endTargetID = idMap[e] ?? e }
            if let group = original.groupID {
                if let mapped = groupMap[group] {
                    copy.groupID = mapped
                } else {
                    let newGroup = UUID()
                    groupMap[group] = newGroup
                    copy.groupID = newGroup
                }
            }
            return copy
        }
    }

    func groupSelection() {
        guard selection.count > 1 else { return }
        let ids = selection
        let group = UUID()
        perform {
            for index in elements.indices where ids.contains(elements[index].id) {
                elements[index].groupID = group
            }
        }
    }

    func ungroupSelection() {
        guard selection.count > 1 else { return }
        let ids = selection
        perform {
            for index in elements.indices where ids.contains(elements[index].id) {
                elements[index].groupID = nil
            }
        }
    }

    var selectionIsGrouped: Bool {
        guard selectedElements.count > 1, let group = selectedElements.first?.groupID else { return false }
        return selectedElements.allSatisfy { $0.groupID == group }
    }

    // MARK: Arrange

    func bringToFront() {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform {
            let picked = elements.filter { ids.contains($0.id) }
            elements.removeAll { ids.contains($0.id) }
            elements.append(contentsOf: picked)
        }
    }

    func sendToBack() {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform {
            let picked = elements.filter { ids.contains($0.id) }
            elements.removeAll { ids.contains($0.id) }
            // Keep regular items above background `.frame` sections unless moving a frame itself.
            let movingOnlyFrames = picked.allSatisfy { $0.kind == .frame }
            let insertAt = movingOnlyFrames ? 0 : (elements.firstIndex(where: { $0.kind != .frame }) ?? 0)
            elements.insert(contentsOf: picked, at: insertAt)
        }
    }

    func bringForward() {
        guard !selection.isEmpty, elements.count > 1 else { return }
        let ids = selection
        perform {
            for index in stride(from: elements.count - 2, through: 0, by: -1)
            where ids.contains(elements[index].id) && !ids.contains(elements[index + 1].id) {
                elements.swapAt(index, index + 1)
            }
        }
    }

    func sendBackward() {
        guard !selection.isEmpty, elements.count > 1 else { return }
        let ids = selection
        perform {
            for index in 1..<elements.count
            where ids.contains(elements[index].id) && !ids.contains(elements[index - 1].id) {
                if elements[index].kind != .frame && elements[index - 1].kind == .frame { continue }
                elements.swapAt(index, index - 1)
            }
        }
    }

    // MARK: Size of the selection

    static let naturalFontSize: CGFloat = 28
    private static let naturalWritingHeight: CGFloat = 34
    static let sizeScaleRange: ClosedRange<CGFloat> = 0.1...10

    func sizeScale(of items: [BoardElement]) -> CGFloat {
        let known: [CGFloat] = items.compactMap { item in
            if item.kind == .text { return item.style.fontSize / Self.naturalFontSize }
            guard let zoom = item.naturalZoom, zoom > 0 else { return nil }
            return 1 / zoom
        }.sorted()
        if !known.isEmpty { return known[known.count / 2] }

        let heights = items.filter(\.isPenStroke).map(\.frame.height).sorted()
        guard !heights.isEmpty else { return 1 }
        let estimate = heights[min(heights.count * 3 / 4, heights.count - 1)] / Self.naturalWritingHeight
        return (0.5...2).contains(estimate) || estimate <= 0.03 ? 1 : estimate
    }

    var selectionSizeScale: CGFloat { sizeScale(of: selectedElements) }

    func resize(_ snapshot: [BoardElement], toScale target: CGFloat, keepsPenWidth: Bool = false) {
        let unlockedSnapshot = snapshot.filter { !$0.isLocked }
        guard let box = CanvasGeometry.boundingBox(of: unlockedSnapshot) else { return }
        let current = sizeScale(of: unlockedSnapshot)
        guard current > 0 else { return }
        let anchor = CGPoint(x: box.midX, y: box.midY)
        replaceElements(unlockedSnapshot.map { item in
            var item = item
            if item.naturalZoom == nil { item.naturalZoom = 1 / current }
            return CanvasGeometry.scaled(item, by: target / current, around: anchor, keepsPenWidth: keepsPenWidth)
        })
    }

    func autoSizeSelection() {
        let snapshot = selectedElements.filter { !$0.isLocked }
        guard !snapshot.isEmpty, abs(sizeScale(of: snapshot) - 1) > 0.01 else { return }
        perform { resize(snapshot, toScale: 1, keepsPenWidth: true) }
    }

    // MARK: Handwriting & Correction Sessions

    func enhanceSelectedHandwriting() {
        let ink = selectedElements.filter { $0.kind == .stroke && !$0.isLocked }
        guard !ink.isEmpty else { return }
        perform { replaceElements(HandwritingEnhancer.enhancedLine(ink)) }
    }

    /// Opens the non-destructive `Replace` preview card for the currently selected handwritten strokes.
    func beginReplaceSelectedHandwriting() {
        if editingTextID != nil { commitTextEditing() }
        let ink = selectedElements.filter { $0.isPenStroke && !$0.isLocked }
        guard !ink.isEmpty, let box = CanvasGeometry.boundingBox(of: ink) else { return }
        let dominantColor = dominantStrokeColor(in: ink)
        activeConversionSession = HandwritingConversionSession(
            mode: .replaceSelection(
                sourceStrokeIDs: Set(ink.map(\.id)),
                sourceStrokes: ink
            ),
            targetWorldBox: box,
            dominantColor: dominantColor
        )
    }

    /// Evaluates a completed freehand lasso circle from the `Correction Tool` and opens the inline correction popover.
    func beginLassoCorrection(worldPolygon: [CGPoint]) {
        if editingTextID != nil { commitTextEditing() }
        let capture = CanvasGeometry.captureCorrectionTarget(inLasso: worldPolygon, elements: elements)
        switch capture.kind {
        case .handwriting(let strokes, let fullIDs, let splits):
            activeConversionSession = HandwritingConversionSession(
                mode: .lassoHandwriting(
                    capturedStrokes: strokes,
                    completelyRemovedIDs: fullIDs,
                    splitReplacements: splits
                ),
                targetWorldBox: capture.targetWorldBox,
                dominantColor: dominantStrokeColor(in: strokes)
            )
        case .digitalText(let elementID, let subrange, let extracted, let isFull):
            let existing = element(elementID)?.style ?? .text(color: textColor, fontSize: fontSize)
            activeConversionSession = HandwritingConversionSession(
                mode: .lassoDigitalText(
                    elementID: elementID,
                    subrange: subrange,
                    extractedText: extracted,
                    isFullElement: isFull,
                    existingStyle: existing
                ),
                targetWorldBox: capture.targetWorldBox,
                dominantColor: existing.stroke
            )
        case .empty:
            activeConversionSession = HandwritingConversionSession(
                mode: .lassoEmpty,
                targetWorldBox: capture.targetWorldBox,
                dominantColor: penColor
            )
        }
    }

    func cancelConversionSession() {
        activeConversionSession = nil
    }

    /// Commits a confirmed `Replace` or `Correction Tool` edit as a single atomic Undo/Redo step.
    /// Returns `false` without altering the board if glyph coverage verification fails or the text is empty.
    @discardableResult
    func applyConversionSession(
        _ session: HandwritingConversionSession,
        confirmedText: String,
        fontStyle: BoardFontStyle?,
        recognizedTextForLearning: String = "",
        learningStore: HandwritingLearningStore = .shared
    ) -> Bool {
        let trimmed = confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if let chosenStyle = fontStyle {
            let support = BoardFontRegistry.verifyGlyphSupport(for: trimmed, style: chosenStyle)
            guard support.isFullySupported else {
                return false
            }
        }

        switch session.mode {
        case .replaceSelection(let sourceIDs, let strokes):
            learningStore.recordUserFeedback(
                strokes: strokes,
                recognizedText: recognizedTextForLearning,
                confirmedText: trimmed
            )
            let newElement = makeFittedTextElement(
                text: trimmed,
                targetBox: session.targetWorldBox,
                color: session.dominantColor,
                fontStyle: fontStyle,
                referenceStrokes: strokes
            )
            perform {
                let firstIdx = elements.firstIndex { sourceIDs.contains($0.id) && !$0.isLocked }
                elements.removeAll { sourceIDs.contains($0.id) && !$0.isLocked }
                pruneSingleElementGroups()
                if let insertIdx = firstIdx, insertIdx <= elements.count {
                    elements.insert(newElement, at: insertIdx)
                } else {
                    elements.append(newElement)
                }
                selection = [newElement.id]
            }
            activeTool = .selection
            activeConversionSession = nil
            return true

        case .lassoHandwriting(let strokes, let fullIDs, let splits):
            learningStore.recordUserFeedback(
                strokes: strokes,
                recognizedText: recognizedTextForLearning,
                confirmedText: trimmed
            )
            let newElement = makeFittedTextElement(
                text: trimmed,
                targetBox: session.targetWorldBox,
                color: session.dominantColor,
                fontStyle: fontStyle,
                referenceStrokes: strokes
            )
            perform {
                for split in splits.reversed() {
                    if let idx = elements.firstIndex(where: { $0.id == split.originalID && !$0.isLocked }) {
                        elements.replaceSubrange(idx...idx, with: split.outsidePieces)
                    }
                }
                elements.removeAll { fullIDs.contains($0.id) && !$0.isLocked }
                pruneSingleElementGroups()
                elements.append(newElement)
            }
            activeConversionSession = nil
            return true

        case .lassoDigitalText(let elementID, let subrange, _, let isFullElement, _):
            guard let index = elements.firstIndex(where: { $0.id == elementID && !$0.isLocked }) else {
                activeConversionSession = nil
                return false
            }
            let current = elements[index]
            let updatedText: String
            if isFullElement {
                updatedText = trimmed
            } else {
                let ns = current.text as NSString
                if subrange.location >= 0 && subrange.location + subrange.length <= ns.length {
                    updatedText = ns.replacingCharacters(in: subrange, with: trimmed)
                } else {
                    updatedText = trimmed
                }
            }

            if let existingFont = current.style.fontStyle {
                let check = BoardFontRegistry.verifyGlyphSupport(for: updatedText, style: existingFont)
                if !check.isFullySupported, let explicitFont = fontStyle,
                   BoardFontRegistry.verifyGlyphSupport(for: updatedText, style: explicitFont).isFullySupported {
                    // User explicitly chose a compatible font when adding characters unsupported by the old font.
                } else if !check.isFullySupported {
                    return false
                }
            }

            perform {
                var updated = elements[index]
                let oldMaxX = updated.frame.maxX
                updated.text = updatedText
                if let explicitFont = fontStyle, explicitFont != updated.style.fontStyle,
                   let oldFont = updated.style.fontStyle,
                   !BoardFontRegistry.verifyGlyphSupport(for: updatedText, style: oldFont).isFullySupported {
                    updated.style.fontStyle = explicitFont
                }
                if updated.kind == .text {
                    let newSize = TextLayout.size(
                        of: updatedText,
                        fontSize: updated.style.fontSize,
                        fontStyle: updated.style.fontStyle
                    )
                    updated.frame.size = newSize
                    if TextLayout.isRightToLeft(updatedText) {
                        updated.frame.origin.x = oldMaxX - newSize.width
                    }
                }
                elements[index] = updated
            }
            activeConversionSession = nil
            return true

        case .lassoEmpty:
            let chosen = fontStyle ?? BoardFontStyle.recommended(for: trimmed)
            guard BoardFontRegistry.verifyGlyphSupport(for: trimmed, style: chosen).isFullySupported else {
                return false
            }
            let newElement = makeFittedTextElement(
                text: trimmed,
                targetBox: session.targetWorldBox,
                color: session.dominantColor,
                fontStyle: chosen,
                referenceStrokes: []
            )
            perform {
                elements.append(newElement)
            }
            activeConversionSession = nil
            return true
        }
    }

    private func makeFittedTextElement(
        text: String,
        targetBox: CGRect,
        color: RGBAColor,
        fontStyle: BoardFontStyle?,
        referenceStrokes: [BoardElement]
    ) -> BoardElement {
        let fallback = max(fontSize * (referenceStrokes.isEmpty ? 1 : sizeScale(of: referenceStrokes)), 18)
        let fittedFontSize = TextLayout.fittedFontSize(
            for: text,
            targetBox: targetBox,
            fontStyle: fontStyle,
            fallbackSize: fallback
        )
        let style = ElementStyle.text(color: color, fontSize: fittedFontSize, fontStyle: fontStyle)
        let measured = TextLayout.size(of: text, fontSize: fittedFontSize, fontStyle: fontStyle)
        let isRTL = TextLayout.isRightToLeft(text)
        let originX = isRTL ? (targetBox.maxX - measured.width) : targetBox.minX
        let originY = targetBox.midY - measured.height * 0.5
        return BoardElement(
            kind: .text,
            frame: CGRect(origin: CGPoint(x: originX, y: originY), size: measured),
            style: style,
            text: text
        )
    }

    private func dominantStrokeColor(in strokes: [BoardElement]) -> RGBAColor {
        guard let first = strokes.first else { return penColor }
        var weights: [RGBAColor: CGFloat] = [:]
        for s in strokes {
            let approxLen = max(s.frame.width + s.frame.height, 8)
            weights[s.style.stroke, default: 0] += approxLen
        }
        return weights.max(by: { $0.value < $1.value })?.key ?? first.style.stroke
    }

    // MARK: Style of the selection

    func updateSelectionStyle(_ transform: (inout ElementStyle) -> Void) {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform {
            for index in elements.indices where ids.contains(elements[index].id) && !elements[index].isLocked {
                transform(&elements[index].style)
            }
        }
    }

    func updateSelectionStyleLive(_ transform: (inout ElementStyle) -> Void) {
        let ids = selection
        guard !ids.isEmpty else { return }
        for index in elements.indices where ids.contains(elements[index].id) && !elements[index].isLocked {
            transform(&elements[index].style)
        }
        markDirty()
    }

    func setSelectionFontSize(_ size: CGFloat) {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform {
            for index in elements.indices where ids.contains(elements[index].id) && !elements[index].isLocked {
                if elements[index].kind == .text {
                    elements[index].style.fontSize = size
                    elements[index].frame.size = TextLayout.size(
                        of: elements[index].text,
                        fontSize: size,
                        fontStyle: elements[index].style.fontStyle
                    )
                } else if elements[index].kind == .stickyNote {
                    elements[index].style.fontSize = size
                }
            }
        }
    }

    /// Applies an approved `BoardFontStyle` to selected `.text` / `.stickyNote` elements only if all characters are supported.
    @discardableResult
    func setSelectionFontStyle(_ fontStyle: BoardFontStyle?) -> FontGlyphSupportResult? {
        guard !selection.isEmpty else { return nil }
        let targets = selectedElements.filter { ($0.kind == .text || $0.kind == .stickyNote) && !$0.isLocked }
        guard !targets.isEmpty else { return nil }

        if let fontStyle {
            for item in targets {
                let check = BoardFontRegistry.verifyGlyphSupport(for: item.text, style: fontStyle)
                if !check.isFullySupported {
                    return check
                }
            }
        }

        let ids = selection
        perform {
            for index in elements.indices where ids.contains(elements[index].id) && !elements[index].isLocked {
                if elements[index].kind == .text {
                    let oldMaxX = elements[index].frame.maxX
                    elements[index].style.fontStyle = fontStyle
                    let newSize = TextLayout.size(
                        of: elements[index].text,
                        fontSize: elements[index].style.fontSize,
                        fontStyle: fontStyle
                    )
                    elements[index].frame.size = newSize
                    if TextLayout.isRightToLeft(elements[index].text) {
                        elements[index].frame.origin.x = oldMaxX - newSize.width
                    }
                } else if elements[index].kind == .stickyNote {
                    elements[index].style.fontStyle = fontStyle
                }
            }
        }
        return nil
    }
}

/// Active state for an open `Replace` (Handwriting-to-Text) or `Correction Tool` popover session.
struct HandwritingConversionSession: Identifiable {
    enum Mode {
        case replaceSelection(sourceStrokeIDs: Set<UUID>, sourceStrokes: [BoardElement])
        case lassoHandwriting(
            capturedStrokes: [BoardElement],
            completelyRemovedIDs: Set<UUID>,
            splitReplacements: [(originalID: UUID, outsidePieces: [BoardElement])]
        )
        case lassoDigitalText(
            elementID: UUID,
            subrange: NSRange,
            extractedText: String,
            isFullElement: Bool,
            existingStyle: ElementStyle
        )
        case lassoEmpty
    }

    let id = UUID()
    let mode: Mode
    let targetWorldBox: CGRect
    let dominantColor: RGBAColor

    var isReplaceSelectionMode: Bool {
        if case .replaceSelection = mode { return true }
        return false
    }

    var isDigitalTextCorrection: Bool {
        if case .lassoDigitalText = mode { return true }
        return false
    }
}
