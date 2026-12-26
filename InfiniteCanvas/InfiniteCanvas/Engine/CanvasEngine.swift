import CoreGraphics
import Foundation
import Observation
import UIKit

/// The heart of a board: owns the document in memory, the active tool and style, the selection,
/// undo/redo history and every operation the UI can invoke. It knows nothing about UIKit gestures or
/// SwiftUI views; the canvas host and the chrome panels only call into it.
@Observable
final class CanvasEngine {
    let boardID: UUID

    // MARK: Document

    var elements: [BoardElement] = [] {
        didSet { elementsRevision &+= 1 }
    }
    var camera = Camera()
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
    /// Smooths pen strokes as they are written (Arabic, English or anything else).
    var enhancesHandwriting = false

    // MARK: Transient UI state

    var selection: Set<UUID> = []
    var editingTextID: UUID?
    var viewportSize: CGSize = .zero

    /// Set whenever anything worth persisting changed; the board view autosaves and clears it. Not
    /// observed: it changes many times a second and nothing on screen shows it.
    @ObservationIgnored private(set) var isDirty = false
    /// Like `isDirty`, for the preview picture in the file list.
    @ObservationIgnored var thumbnailIsOutdated = false

    // MARK: History

    private var undoStack: [[BoardElement]] = []
    private var redoStack: [[BoardElement]] = []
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
        self.gridEnabled = document.gridEnabled
        self.initialized = document.initialized
    }

    // MARK: Persistence

    func snapshotDocument() -> BoardDocument {
        BoardDocument(elements: elements, camera: camera, gridEnabled: gridEnabled, initialized: initialized)
    }

    func markDirty() {
        isDirty = true
        thumbnailIsOutdated = true
    }

    func consumeDirty() -> Bool {
        let value = isDirty
        isDirty = false
        return value
    }

    /// A brand-new board starts with world `(0, 0)` at the viewport center instead of the corner.
    func centerInitialViewIfNeeded() {
        guard !initialized, viewportSize.width > 0, viewportSize.height > 0 else { return }
        initialized = true
        guard elements.isEmpty, camera.origin == .zero, camera.zoom == 1 else { return }
        camera.origin = CGPoint(x: -viewportSize.width / 2, y: -viewportSize.height / 2)
        markDirty()
    }

    // MARK: Camera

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
        guard let content = CanvasGeometry.boundingBox(of: elements), viewportSize.width > 0, viewportSize.height > 0 else {
            return
        }
        let padding: CGFloat = 64
        let scaleX = (viewportSize.width - padding * 2) / max(content.width, 1)
        let scaleY = (viewportSize.height - padding * 2) / max(content.height, 1)
        let zoom = min(max(min(scaleX, scaleY), Camera.minZoom), Camera.maxZoom)
        camera.zoom = zoom
        camera.origin = CGPoint(
            x: content.midX - viewportSize.width / 2 / zoom,
            y: content.midY - viewportSize.height / 2 / zoom
        )
        markDirty()
    }

    var viewportCenter: CGPoint {
        CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
    }

    func defaultInsertionCenter() -> CGPoint {
        guard viewportSize.width > 0 else { return .zero }
        return camera.worldPoint(for: viewportCenter)
    }

    // MARK: Undo / redo

    func beginGestureEdit() {
        gestureSnapshot = elements
    }

    func commitGestureEdit() {
        guard let snapshot = gestureSnapshot else { return }
        gestureSnapshot = nil
        if snapshot != elements {
            pushUndo(snapshot)
        }
    }

    func cancelGestureEdit() {
        guard let snapshot = gestureSnapshot else { return }
        gestureSnapshot = nil
        elements = snapshot
        pruneSelection()
    }

    private func pushUndo(_ snapshot: [BoardElement]) {
        undoStack.append(snapshot)
        if undoStack.count > 80 {
            undoStack.removeFirst(undoStack.count - 80)
        }
        redoStack.removeAll()
        markDirty()
    }

    /// Runs a discrete change as one undoable step.
    func perform(_ action: () -> Void) {
        let before = elements
        action()
        if elements != before {
            pushUndo(before)
        } else {
            markDirty()
        }
    }

    func undo() {
        if editingTextID != nil { commitTextEditing() }
        if gestureSnapshot != nil { commitGestureEdit() }
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(elements)
        elements = snapshot
        pruneSelection()
        markDirty()
    }

    func redo() {
        if editingTextID != nil { commitTextEditing() }
        if gestureSnapshot != nil { commitGestureEdit() }
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(elements)
        elements = snapshot
        pruneSelection()
        markDirty()
    }

    // MARK: Element access

    func element(_ id: UUID) -> BoardElement? {
        elements.first { $0.id == id }
    }

    func replaceElements(_ updated: [BoardElement]) {
        guard !updated.isEmpty else { return }
        var replacements = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
        for index in elements.indices {
            if let replacement = replacements.removeValue(forKey: elements[index].id) {
                elements[index] = replacement
            }
        }
        markDirty()
    }

    func removeElements(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var removedGroupedItem = false
        elements.removeAll { element in
            guard ids.contains(element.id) else { return false }
            if element.groupID != nil { removedGroupedItem = true }
            return true
        }
        pruneSelection(checkGroups: removedGroupedItem)
        markDirty()
    }

    /// Removes what the eraser touches on its way from one place to the next, so quick swipes do not
    /// skip over thin strokes. Grouped items go together.
    func erase(from start: CGPoint, to end: CGPoint) {
        let touched = CanvasGeometry.elementsTouched(from: start, to: end, elements: elements, tolerance: 10 / camera.zoom)
        guard !touched.isEmpty else { return }
        let groups = Set(touched.compactMap(\.groupID))
        var ids = Set(touched.map(\.id))
        if !groups.isEmpty {
            for element in elements {
                if let group = element.groupID, groups.contains(group) { ids.insert(element.id) }
            }
        }
        removeElements(ids)
    }

    // MARK: Selection

    var selectedElements: [BoardElement] {
        elements.filter { selection.contains($0.id) }
    }

    var primarySelectedStyle: ElementStyle? {
        selectedElements.first?.style
    }

    var selectedKinds: Set<ElementKind> {
        Set(selectedElements.map(\.kind))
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
        let hit = elements.filter { CanvasGeometry.boundingBox(of: $0).intersects(worldRect) }
        let groups = Set(hit.compactMap(\.groupID))
        var ids = Set(hit.map(\.id))
        if !groups.isEmpty {
            for element in elements {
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
        guard !elements.isEmpty else { return }
        activeTool = .selection
        selection = Set(elements.map(\.id))
    }

    func hitTest(atWorld point: CGPoint, toleranceScreen: CGFloat = 8) -> BoardElement? {
        CanvasGeometry.hitTest(point, elements: elements, tolerance: toleranceScreen / camera.zoom)
    }

    // MARK: Tools

    func setTool(_ tool: BoardTool) {
        if editingTextID != nil { commitTextEditing() }
        if gestureSnapshot != nil { commitGestureEdit() }
        activeTool = tool
        if tool != .selection {
            selection = []
        }
    }

    func toggleGrid() {
        gridEnabled.toggle()
        markDirty()
    }

    func styleForNewElement(tool: BoardTool) -> ElementStyle {
        switch tool {
        case .pen:
            return ElementStyle.pen(color: penColor, width: penWidth)
        case .highlighter:
            return ElementStyle.highlighter(color: highlighterColor, width: highlighterWidth)
        case .rectangle, .square, .ellipse, .triangle, .diamond, .arrow, .line:
            return ElementStyle.shape(stroke: shapeStrokeColor, fill: shapeFillColor, width: shapeStrokeWidth)
        case .text:
            return ElementStyle.text(color: textColor, fontSize: fontSize)
        default:
            return ElementStyle.pen(color: penColor, width: penWidth)
        }
    }

    // MARK: Creating elements

    /// Commits a shape that was dragged out on the canvas and returns to the selection tool.
    func finishCreating(_ element: BoardElement) {
        perform {
            elements.append(element)
            selection = [element.id]
        }
        recordColorUse(of: element)
        activeTool = .selection
    }

    /// Remembers how often a color is really drawn with, for the "Most used" swatches.
    private func recordColorUse(of element: BoardElement) {
        guard element.kind != .image else { return }
        ColorUsageStore.shared.record(
            element.style.stroke,
            slot: element.style.isHighlighter ? .highlighter : .ink
        )
    }

    func addShape(tool: BoardTool, at point: CGPoint) {
        let element = CanvasGeometry.defaultShape(tool: tool, at: point, style: styleForNewElement(tool: tool))
        finishCreating(element)
    }

    func addElement(_ element: BoardElement, select: Bool = true) {
        perform {
            elements.append(element)
            if select { selection = expandedSelection(for: element.id) }
        }
    }

    /// Adds a finished pen/highlighter stroke from world-space points.
    func addStroke(worldPoints: [(point: CGPoint, pressure: CGFloat)], tool: BoardTool) {
        guard let element = CanvasGeometry.strokeElement(
            worldPoints: worldPoints,
            style: styleForNewElement(tool: tool)
        ) else { return }
        addStrokeElement(element)
    }

    /// Commits an already-built stroke element (used by the PencilKit capture pipeline).
    func addStrokeElement(_ element: BoardElement) {
        var element = element
        element.naturalZoom = camera.zoom
        if enhancesHandwriting, element.isPenStroke {
            element = HandwritingEnhancer.smoothed(element, unit: 1 / camera.zoom)
        }
        perform {
            elements.append(element)
        }
        recordColorUse(of: element)
    }

    // MARK: Text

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
        guard editingTextID == nil, let target = element(id), target.kind == .text else { return }
        editingTextID = id
        selection = []
        beginGestureEdit()
    }

    func updateEditingText(_ newText: String) {
        guard let id = editingTextID, let index = elements.firstIndex(where: { $0.id == id }) else { return }
        var updated = elements[index]
        updated.text = newText
        updated.frame = CGRect(
            origin: updated.frame.origin,
            size: TextLayout.size(of: newText, fontSize: updated.style.fontSize)
        )
        elements[index] = updated
        markDirty()
    }

    func commitTextEditing() {
        guard let id = editingTextID else { return }
        editingTextID = nil
        if let target = element(id), target.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            elements.removeAll { $0.id == id }
        }
        commitGestureEdit()
    }

    func cancelTextEditing() {
        guard editingTextID != nil else { return }
        editingTextID = nil
        cancelGestureEdit()
    }

    /// Puts typed text on the board next to (or in place of) existing elements, e.g. a translation.
    func insertText(_ text: String, sourceIDs: Set<UUID>, replacing: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sources = elements.filter { sourceIDs.contains($0.id) }

        var style = ElementStyle.text(color: textColor, fontSize: fontSize)
        if let text = sources.first(where: { $0.kind == .text }) {
            style = text.style
        } else if !sources.isEmpty {
            style.fontSize = fontSize * sizeScale(of: sources)
            if let ink = sources.first(where: \.isPenStroke) { style.stroke = ink.style.stroke }
        }

        let size = TextLayout.size(of: trimmed, fontSize: style.fontSize)
        let origin: CGPoint
        if let box = CanvasGeometry.boundingBox(of: sources) {
            // Right-to-left text lines up with the right edge of what it came from.
            let x = TextLayout.isRightToLeft(trimmed) ? box.maxX - size.width : box.minX
            origin = CGPoint(x: x, y: replacing ? box.minY : box.maxY + style.fontSize * 0.5)
        } else {
            let center = defaultInsertionCenter()
            origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
        }

        let element = BoardElement(kind: .text, frame: CGRect(origin: origin, size: size), style: style, text: trimmed)
        perform {
            if replacing {
                elements.removeAll { sourceIDs.contains($0.id) }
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
        guard !selection.isEmpty else { return }
        let ids = selection
        perform {
            elements.removeAll { ids.contains($0.id) }
            pruneSingleElementGroups()
            selection = []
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
        return originals.map { original in
            var copy = original
            copy.id = UUID()
            copy.frame = original.frame.offsetBy(dx: offset.x, dy: offset.y)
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
            elements.insert(contentsOf: picked, at: 0)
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
                elements.swapAt(index, index - 1)
            }
        }
    }

    // MARK: Size of the selection

    /// Font size and handwriting height that count as "100%" when the board is not zoomed.
    static let naturalFontSize: CGFloat = 28
    private static let naturalWritingHeight: CGFloat = 34
    static let sizeScaleRange: ClosedRange<CGFloat> = 0.1...10

    /// How big elements are compared with content made at 100% zoom: writing done while the board
    /// was at 10% has a scale of 10, writing done at 800% has a scale of 0.125.
    func sizeScale(of items: [BoardElement]) -> CGFloat {
        let known: [CGFloat] = items.compactMap { item in
            if item.kind == .text { return item.style.fontSize / Self.naturalFontSize }
            guard let zoom = item.naturalZoom, zoom > 0 else { return nil }
            return 1 / zoom
        }.sorted()
        if !known.isEmpty { return known[known.count / 2] }

        // Boards saved before the zoom was recorded: judge by the height of the taller letters, and
        // only call it mis-sized when it is clearly off.
        let heights = items.filter(\.isPenStroke).map(\.frame.height).sorted()
        guard !heights.isEmpty else { return 1 }
        let estimate = heights[min(heights.count * 3 / 4, heights.count - 1)] / Self.naturalWritingHeight
        return (0.5...2).contains(estimate) || estimate <= 0.03 ? 1 : estimate
    }

    var selectionSizeScale: CGFloat { sizeScale(of: selectedElements) }

    /// Rescales `snapshot` (the elements as they were when a slider drag began) to an absolute scale.
    func resize(_ snapshot: [BoardElement], toScale target: CGFloat, keepsPenWidth: Bool = false) {
        guard let box = CanvasGeometry.boundingBox(of: snapshot) else { return }
        let current = sizeScale(of: snapshot)
        guard current > 0 else { return }
        let anchor = CGPoint(x: box.midX, y: box.midY)
        replaceElements(snapshot.map { item in
            var item = item
            if item.naturalZoom == nil { item.naturalZoom = 1 / current }
            return CanvasGeometry.scaled(item, by: target / current, around: anchor, keepsPenWidth: keepsPenWidth)
        })
    }

    /// One tap: makes the selection look as if it had been written at 100% zoom.
    func autoSizeSelection() {
        let snapshot = selectedElements
        guard !snapshot.isEmpty, abs(sizeScale(of: snapshot) - 1) > 0.01 else { return }
        perform { resize(snapshot, toScale: 1, keepsPenWidth: true) }
    }

    // MARK: Handwriting

    /// Smooths the selected handwriting and straightens a slanted line of it.
    func enhanceSelectedHandwriting() {
        let ink = selectedElements.filter { $0.kind == .stroke }
        guard !ink.isEmpty else { return }
        perform { replaceElements(HandwritingEnhancer.enhancedLine(ink)) }
    }

    // MARK: Style of the selection

    func updateSelectionStyle(_ transform: (inout ElementStyle) -> Void) {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform {
            for index in elements.indices where ids.contains(elements[index].id) {
                transform(&elements[index].style)
            }
        }
    }

    /// Applies a style change live while a continuous control (slider) is dragged. The caller wraps
    /// the drag with `beginGestureEdit()` / `commitGestureEdit()` so it stays a single undo step.
    func updateSelectionStyleLive(_ transform: (inout ElementStyle) -> Void) {
        let ids = selection
        guard !ids.isEmpty else { return }
        for index in elements.indices where ids.contains(elements[index].id) {
            transform(&elements[index].style)
        }
        markDirty()
    }

    /// Applies a new font size to selected text elements and re-measures their frames.
    func setSelectionFontSize(_ size: CGFloat) {
        guard !selection.isEmpty else { return }
        let ids = selection
        perform {
            for index in elements.indices where ids.contains(elements[index].id) && elements[index].kind == .text {
                elements[index].style.fontSize = size
                let measured = TextLayout.size(of: elements[index].text, fontSize: size)
                elements[index].frame.size = measured
            }
        }
    }
}
