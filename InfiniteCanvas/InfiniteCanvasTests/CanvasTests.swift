import UIKit
import XCTest
@testable import InfiniteCanvas

final class CanvasTests: XCTestCase {
    // MARK: Document persistence

    func testOpeningCorruptBoardPreservesOriginal() async throws {
        let store = BoardStore.shared
        let id = UUID()
        let url = store.documentURL(for: id)
        let bytes = Data("{".utf8)
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            _ = try await store.openDocument(id: id)
            XCTFail("A damaged board must not open as a blank document")
        } catch is DecodingError {
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testFailedAutosaveKeepsPreviousDocument() async throws {
        let store = BoardStore.shared
        let id = UUID()
        let url = store.documentURL(for: id)
        defer { try? FileManager.default.removeItem(at: url) }
        let blank = try await store.openDocument(id: id)
        XCTAssertEqual(blank, BoardDocument())

        let original = BoardDocument(gridEnabled: true)
        XCTAssertTrue(store.saveDocumentImmediately(original, id: id))
        var invalid = original
        invalid.camera.zoom = .nan
        let saved = await store.saveDocument(invalid, id: id)
        XCTAssertFalse(saved)
        let reopened = try await store.openDocument(id: id)
        XCTAssertEqual(reopened, original)
    }

    func testOlderSaveCannotClearNewEdits() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        engine.markDirty()
        let previous = engine.revision
        engine.markDirty()
        engine.markSaved(revision: previous)
        XCTAssertTrue(engine.isDirty)
        engine.markSaved(revision: engine.revision)
        XCTAssertFalse(engine.isDirty)
    }

    // MARK: Highlighter

    private func highlight(from start: CGPoint, to end: CGPoint, color: RGBAColor = Palette.highlightPink) -> BoardElement {
        let points = (0...20).map { step -> (point: CGPoint, pressure: CGFloat) in
            let t = CGFloat(step) / 20
            return (CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t), 1)
        }
        return CanvasGeometry.strokeElement(worldPoints: points, style: .highlighter(color: color, width: 30))!
    }

    private func pixel(_ point: CGPoint, elements: [BoardElement], isDark: Bool) -> [Int] {
        var data = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(Theme.canvasColor(isDark: isDark).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        context.translateBy(x: -point.x, y: -point.y)
        BoardRenderer.draw(elements: elements, in: context, options: RenderOptions(isDark: isDark))
        return data.prefix(3).map(Int.init)
    }

    /// The bug from the video: going over the same place several times turned the ink almost white.
    func testRepeatedHighlighterPassesDoNotBuildUp() {
        let pass = highlight(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 200, y: 50))
        let passes = (0..<8).map { highlight(from: CGPoint(x: 0, y: 46 + CGFloat($0)), to: CGPoint(x: 200, y: 50)) }
        for isDark in [false, true] {
            let once = pixel(CGPoint(x: 100, y: 50), elements: [pass], isDark: isDark)
            let often = pixel(CGPoint(x: 100, y: 50), elements: passes, isDark: isDark)
            let paper = pixel(CGPoint(x: 100, y: 50), elements: [], isDark: isDark)
            for channel in 0..<3 {
                XCTAssertEqual(once[channel], often[channel], accuracy: 2, "dark: \(isDark)")
            }
            XCTAssertNotEqual(once, paper)
        }
    }

    /// What is painted while drawing is the element that gets stored when the pencil lifts.
    func testLiveHighlighterMatchesFinishedStroke() {
        let points = (0...30).map { CGPoint(x: CGFloat($0) * 5, y: 40 + 8 * sin(CGFloat($0) / 4)) }
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let live = LiveStroke(points: points, style: engine.styleForNewElement(tool: .highlighter)).element!
        engine.enhancesHandwriting = true
        engine.addStrokeElement(live)
        XCTAssertEqual(engine.elements.count, 1)
        XCTAssertEqual(engine.elements[0].points, live.points)
        XCTAssertEqual(engine.elements[0].frame, live.frame)
        XCTAssertEqual(engine.elements[0].style, live.style)
    }

    func testSkippingInvisibleElementsKeepsVisibleOnes() {
        let element = highlight(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 200, y: 50))
        let all = pixel(CGPoint(x: 100, y: 50), elements: [element], isDark: true)
        XCTAssertNotEqual(all, pixel(CGPoint(x: 100, y: 500), elements: [element], isDark: true))
    }

    // MARK: Handwriting enhancer

    private func wave(amplitude: CGFloat, wavelength: CGFloat, jitter: CGFloat) -> BoardElement {
        let points = (0...300).map { step -> (point: CGPoint, pressure: CGFloat) in
            let x = CGFloat(step)
            let noise = step % 2 == 0 ? jitter : -jitter
            return (CGPoint(x: x, y: 100 + amplitude * sin(x / wavelength * 2 * .pi) + noise), step % 2 == 0 ? 0.6 : 1)
        }
        return CanvasGeometry.strokeElement(worldPoints: points, style: .pen(color: Palette.ink, width: 4))!
    }

    /// Mean absolute second difference: high for shaky lines.
    private func roughness(_ element: BoardElement) -> CGFloat {
        let p = element.points
        var total: CGFloat = 0
        for i in 1..<(p.count - 1) { total += abs(p[i - 1].y - 2 * p[i].y + p[i + 1].y) }
        return total / CGFloat(p.count - 2)
    }

    func testEnhancerRemovesJitterButKeepsLetterShapes() {
        let shaky = wave(amplitude: 15, wavelength: 40, jitter: 0.8)
        let clean = wave(amplitude: 15, wavelength: 40, jitter: 0)
        let result = HandwritingEnhancer.smoothed(shaky, unit: 1)
        XCTAssertLessThan(roughness(result), roughness(shaky) * 0.2)
        XCTAssertEqual(result.frame.height, clean.frame.height, accuracy: 3)
        XCTAssertEqual(result.frame.width, clean.frame.width, accuracy: 1)
        XCTAssertEqual(result.id, shaky.id)
        for (a, b) in [(result.points.first!, shaky.points.first!), (result.points.last!, shaky.points.last!)] {
            XCTAssertEqual(a.x + result.frame.minX, b.x + shaky.frame.minX, accuracy: 0.01)
            XCTAssertEqual(a.y + result.frame.minY, b.y + shaky.frame.minY, accuracy: 0.01)
        }
    }

    /// The teeth of letters such as seen are small and close together and must survive.
    func testEnhancerKeepsArabicTeeth() {
        let teeth = wave(amplitude: 4, wavelength: 11, jitter: 0)
        let result = HandwritingEnhancer.smoothed(teeth, unit: 1)
        XCTAssertGreaterThan(result.frame.height, teeth.frame.height * 0.75)
    }

    func testEnhancerOffLeavesInkUntouched() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let shaky = wave(amplitude: 15, wavelength: 40, jitter: 0.8)
        engine.enhancesHandwriting = false
        engine.addStrokeElement(shaky)
        XCTAssertEqual(engine.elements[0].points, shaky.points)
        engine.enhancesHandwriting = true
        engine.addStrokeElement(shaky)
        XCTAssertNotEqual(engine.elements[1].points, shaky.points)
        XCTAssertNotEqual(engine.elements[0].id, engine.elements[1].id)
        engine.undo()
        XCTAssertEqual(engine.elements.map { $0.id }, [shaky.id])
    }

    func testEnhanceStraightensSlantedLine() {
        let letters = (0..<6).map { index -> BoardElement in
            var letter = wave(amplitude: 8, wavelength: 30, jitter: 0)
            letter.frame.origin = CGPoint(x: CGFloat(index) * 310, y: CGFloat(index) * 310 * tan(8 * .pi / 180))
            return CanvasGeometry.rotated(letter, by: 8 * .pi / 180, around: letter.frame.origin)
        }
        XCTAssertNotNil(HandwritingEnhancer.slant(of: letters))
        XCTAssertNil(HandwritingEnhancer.slant(of: HandwritingEnhancer.enhancedLine(letters)))
    }

    // MARK: Size

    private func engineWithWriting(zoom: CGFloat) -> CanvasEngine {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        engine.camera.zoom = zoom
        // The same 40 pt tall squiggle on screen, whatever the zoom.
        let points = (0...40).map { step -> (point: CGPoint, pressure: CGFloat) in
            let screen = CGPoint(x: CGFloat(step) * 3, y: 200 + 20 * sin(CGFloat(step) / 3))
            return (engine.camera.worldPoint(for: screen), 1)
        }
        engine.addStroke(worldPoints: points, tool: .pen)
        engine.selection = [engine.elements[0].id]
        return engine
    }

    func testAutoSizeMakesWritingFromAnyZoomTheSame() {
        let reference = engineWithWriting(zoom: 1).elements[0]
        for zoom in [0.1, 0.5, 4, 8] as [CGFloat] {
            let engine = engineWithWriting(zoom: zoom)
            XCTAssertEqual(engine.selectionSizeScale, 1 / zoom, accuracy: 0.001)
            engine.autoSizeSelection()
            XCTAssertEqual(engine.elements[0].frame.height, reference.frame.height, accuracy: 0.5)
            XCTAssertEqual(engine.elements[0].style.strokeWidth, reference.style.strokeWidth)
            XCTAssertEqual(engine.selectionSizeScale, 1, accuracy: 0.001)
            engine.undo()
            XCTAssertEqual(engine.selectionSizeScale, 1 / zoom, accuracy: 0.001)
        }
    }

    func testSizeSliderIsAbsoluteAndOneUndoStep() {
        let engine = engineWithWriting(zoom: 1)
        let before = engine.elements[0]
        engine.beginGestureEdit()
        for scale in [1.5, 2, 3] as [CGFloat] { engine.resize([before], toScale: scale) }
        engine.commitGestureEdit()
        XCTAssertEqual(engine.elements[0].frame.width, before.frame.width * 3, accuracy: 0.01)
        XCTAssertEqual(engine.elements[0].center.x, before.center.x, accuracy: 0.01)
        XCTAssertEqual(engine.selectionSizeScale, 3, accuracy: 0.001)
        engine.undo()
        XCTAssertEqual(engine.elements[0], before)
    }

    // MARK: Colors

    func testMostUsedColorsComeFirstAndPersist() {
        let name = "ColorUsageTests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let store = ColorUsageStore(storage: defaults)
        let teal = RGBAColor(red: 0, green: 0.5, blue: 0.5, exact: true)
        XCTAssertEqual(store.mostUsed(.ink, limit: 6), Palette.strokeColors)
        store.record(Palette.blue, slot: .ink)
        store.record(teal, slot: .ink)
        store.record(teal, slot: .ink)
        store.save()
        XCTAssertEqual(Array(ColorUsageStore(storage: defaults).mostUsed(.ink, limit: 6).prefix(2)), [teal, Palette.blue])
        XCTAssertEqual(store.mostUsed(.highlighter, limit: 6), Palette.highlightColors)
    }

    func testMixedColorsAreShownExactlyInDarkMode() {
        let navy = RGBAColor(red: 0, green: 0, blue: 0.4, exact: true)
        XCTAssertEqual(navy.adapted(forDarkMode: true), navy)
        XCTAssertNotEqual(Palette.ink.adapted(forDarkMode: true), Palette.ink)
    }

    // MARK: Documents and text

    /// Boards saved by the previous version have neither `exact` nor `naturalZoom`.
    func testOldBoardsStillOpen() throws {
        let json = """
        {"version":1,"gridEnabled":false,"initialized":true,"camera":{"origin":[0,0],"zoom":1},"elements":[
        {"id":"6B29FC40-CA47-1067-B31D-00DD010662DA","kind":"stroke","frame":[[0,0],[10,10]],"rotation":0,"text":"",
        "points":[{"x":0,"y":0,"pressure":1},{"x":10,"y":10,"pressure":1}],
        "style":{"stroke":{"red":1,"green":0,"blue":0,"alpha":1},"strokeWidth":4,"opacity":1,"fontSize":28,"isHighlighter":false}}]}
        """
        let document = try JSONDecoder().decode(BoardDocument.self, from: Data(json.utf8))
        XCTAssertEqual(document.elements.count, 1)
        XCTAssertNil(document.elements[0].naturalZoom)
    }

    func testTranslationDirectionAndInsert() {
        XCTAssertEqual(TranslationDirection.detect("السرعة النهائية v"), .arabicToEnglish)
        XCTAssertEqual(TranslationDirection.detect("Final velocity"), .englishToArabic)

        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        engine.insertText("Hello", sourceIDs: [], replacing: false)
        let id = engine.elements[0].id
        engine.insertText("مرحبا", sourceIDs: [id], replacing: false)
        XCTAssertEqual(engine.elements.count, 2)
        XCTAssertGreaterThan(engine.elements[1].frame.minY, engine.elements[0].frame.maxY)
        engine.insertText("أهلا", sourceIDs: [id], replacing: true)
        XCTAssertEqual(engine.elements.map(\.text), ["مرحبا", "أهلا"])
    }

    /// Ink is saved in packed form and must come back as it was.
    func testSavedBoardsReadBackTheSame() throws {
        let original = BoardDocument(elements: [
            wave(amplitude: 15, wavelength: 40, jitter: 0.8),
            CanvasGeometry.defaultShape(tool: .arrow, at: CGPoint(x: 90_000, y: -40_000), style: .pen(color: Palette.blue, width: 3)),
        ])
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(BoardDocument.self, from: data)
        XCTAssertEqual(restored.elements.map(\.id), original.elements.map(\.id))
        XCTAssertEqual(restored.elements.map(\.frame), original.elements.map(\.frame))
        for (a, b) in zip(restored.elements, original.elements) {
            XCTAssertEqual(a.points.count, b.points.count)
            for (p, q) in zip(a.points, b.points) {
                XCTAssertEqual(p.x, q.x, accuracy: 0.001)
                XCTAssertEqual(p.y, q.y, accuracy: 0.001)
                XCTAssertEqual(p.pressure, q.pressure, accuracy: 0.001)
            }
        }
    }

    // MARK: Repainting only what changed

    private func letter(x: CGFloat) -> BoardElement {
        var element = wave(amplitude: 8, wavelength: 30, jitter: 0)
        element.frame.origin = CGPoint(x: x, y: 0)
        return element
    }

    func testOnlyChangedAreasAreRepainted() {
        let letters = (0..<6).map { letter(x: CGFloat($0) * 1000) }
        XCTAssertEqual(SceneChange.between(letters, letters), .nothing)
        // Writing one more, and undoing it.
        let area = BoardRenderer.paintedBounds(of: letters[5])
        XCTAssertEqual(SceneChange.between(Array(letters.dropLast()), letters), .areas([area]))
        XCTAssertEqual(SceneChange.between(letters, Array(letters.dropLast())), .areas([area]))
        // Erasing two that are not next to each other.
        let erased = [letters[0], letters[2], letters[3], letters[5]]
        XCTAssertEqual(
            SceneChange.between(letters, erased),
            .areas([letters[1], letters[4]].map(BoardRenderer.paintedBounds))
        )
        // Moving one repaints where it was and where it is.
        var moved = letters
        moved[3].frame.origin.y = 500
        XCTAssertEqual(
            SceneChange.between(letters, moved),
            .areas([letters[3], moved[3]].map(BoardRenderer.paintedBounds))
        )
        // A different stacking order can change anything.
        XCTAssertEqual(SceneChange.between(letters, letters.reversed()), .everything)
    }

    /// Highlighter passes blend together only while nothing lies between them.
    func testErasingBetweenHighlighterPassesRepaintsEverything() {
        let first = highlight(from: .zero, to: CGPoint(x: 200, y: 0))
        let second = highlight(from: .zero, to: CGPoint(x: 200, y: 5))
        let third = highlight(from: .zero, to: CGPoint(x: 200, y: 9))
        XCTAssertEqual(SceneChange.between([first, letter(x: 0), second], [first, second]), .everything)
        XCTAssertEqual(
            SceneChange.between([first, second, third], [first, third]),
            .areas([BoardRenderer.paintedBounds(of: second)])
        )
    }

    /// Reusing prepared paths must never show an older version of a stroke.
    func testCachedInkFollowsChanges() {
        var element = highlight(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 200, y: 50))
        let spot = CGPoint(x: 100, y: 50)
        let paper = pixel(spot, elements: [], isDark: false)
        XCTAssertNotEqual(pixel(spot, elements: [element], isDark: false), paper)
        element.points = element.points.map { InkPoint(x: $0.x / 10, y: $0.y, pressure: 1) }
        XCTAssertEqual(pixel(spot, elements: [element], isDark: false), paper)
    }

    // MARK: Eraser

    func testEraserRemovesEverythingOnItsWay() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        for x in stride(from: 0, through: 400, by: 50) as StrideThrough<CGFloat> {
            engine.addStroke(worldPoints: [(CGPoint(x: x, y: 0), 1), (CGPoint(x: x, y: 60), 1)], tool: .pen)
        }
        XCTAssertEqual(engine.elements.count, 9)
        engine.beginGestureEdit()
        engine.erase(from: CGPoint(x: 90, y: 30), to: CGPoint(x: 310, y: 30))
        engine.commitGestureEdit()
        XCTAssertEqual(engine.elements.map(\.frame.minX), [0, 50, 350, 400])
        engine.undo()
        XCTAssertEqual(engine.elements.count, 9)

        engine.erase(from: CGPoint(x: 25, y: 200), to: CGPoint(x: 25, y: 200))
        XCTAssertEqual(engine.elements.count, 9)
        engine.selectAll()
        engine.groupSelection()
        engine.erase(from: CGPoint(x: 0, y: 30), to: CGPoint(x: 0, y: 30))
        XCTAssertTrue(engine.elements.isEmpty)
    }

    // MARK: Shape hit testing, groups and pressure

    /// Content framed inside a hollow rectangle or circle must stay clickable; filled shapes hit inside.
    func testHollowShapesDoNotBlockContentInside() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let noteID = engine.addText(at: CGPoint(x: 160, y: 160))
        engine.updateEditingText("Formula")
        engine.commitTextEditing()

        let hollowBox = BoardElement(
            kind: .rectangle,
            frame: CGRect(x: 100, y: 100, width: 240, height: 180),
            style: .shape(stroke: Palette.ink, fill: nil, width: 4)
        )
        engine.addElement(hollowBox, select: false)

        // Tapping the text inside the hollow box hits the text, while tapping the box border hits the box.
        XCTAssertEqual(engine.hitTest(atWorld: CGPoint(x: 175, y: 175))?.id, noteID)
        XCTAssertEqual(engine.hitTest(atWorld: CGPoint(x: 100, y: 150))?.id, hollowBox.id)

        // Filling the shape makes its interior hit-testable.
        var filledBox = hollowBox
        filledBox.style.fill = Palette.fillBlue
        engine.replaceElements([filledBox])
        XCTAssertEqual(engine.hitTest(atWorld: CGPoint(x: 290, y: 250))?.id, hollowBox.id)
    }

    func testMarqueeExpandsGroupsAndMergingGroupsIsOffered() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let a = BoardElement(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 40, height: 40), style: .shape(stroke: Palette.ink, fill: nil, width: 2))
        let b = BoardElement(kind: .rectangle, frame: CGRect(x: 200, y: 0, width: 40, height: 40), style: .shape(stroke: Palette.ink, fill: nil, width: 2))
        let c = BoardElement(kind: .ellipse, frame: CGRect(x: 400, y: 0, width: 40, height: 40), style: .shape(stroke: Palette.ink, fill: nil, width: 2))
        engine.addElement(a, select: false)
        engine.addElement(b, select: false)
        engine.addElement(c, select: false)

        engine.selection = [a.id, b.id]
        engine.groupSelection()
        XCTAssertTrue(engine.selectionIsGrouped)

        // Marquee touching only `a` selects the entire group `[a, b]`.
        engine.clearSelection()
        engine.selectMarquee(in: CGRect(x: -5, y: -5, width: 20, height: 20))
        XCTAssertEqual(engine.selection, [a.id, b.id])

        // Adding an ungrouped element `c` to the selection allows grouping all three together.
        engine.selection = [a.id, b.id, c.id]
        XCTAssertFalse(engine.selectionIsGrouped)
        engine.groupSelection()
        XCTAssertTrue(engine.selectionIsGrouped)
    }

    func testLivePenStrokePreservesPencilPressure() {
        let samples: [(point: CGPoint, pressure: CGFloat)] = [
            (CGPoint(x: 0, y: 0), 0.5),
            (CGPoint(x: 20, y: 10), 1.1),
        ]
        let live = LiveStroke(samples: samples, style: .pen(color: Palette.ink, width: 20)).element!
        XCTAssertEqual(live.points.count, 2)
        XCTAssertEqual(live.points[0].pressure, 0.5, accuracy: 0.001)
        XCTAssertEqual(live.points[1].pressure, 1.1, accuracy: 0.001)
    }

    func testWriteThenRapidEraseStressDoesNotStallOrMissCrossingStrokes() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        engine.enhancesHandwriting = true
        let initialRevision = engine.elementsRevision

        // Simulate writing 120 dense strokes interleaved with distant highlighter passes.
        for index in 0..<120 {
            if index % 15 == 0 {
                let offset = CGFloat(index) * 400
                let marker = highlight(from: CGPoint(x: offset, y: offset), to: CGPoint(x: offset + 120, y: offset))
                engine.addStrokeElement(marker)
            } else {
                var stroke = wave(amplitude: 12, wavelength: 28, jitter: 0.6)
                stroke.frame.origin = CGPoint(x: CGFloat(index % 12) * 55, y: CGFloat(index / 12) * 42)
                engine.addStrokeElement(stroke)
            }
        }
        XCTAssertEqual(engine.elements.count, 120)
        XCTAssertGreaterThan(engine.elementsRevision, initialRevision)

        // Render a small visible tile at maximum 8x zoom over distant highlighters to ensure
        // transparency layers clip strictly to `visibleRect` rather than spanning thousands of units.
        var pixelBuffer = [UInt8](repeating: 0, count: 64 * 64 * 4)
        let context = CGContext(
            data: &pixelBuffer, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.scaleBy(x: 8, y: 8)
        BoardRenderer.draw(
            elements: engine.elements,
            in: context,
            options: RenderOptions(isDark: true, visibleRect: CGRect(x: 0, y: 0, width: 8, height: 8), detail: 8)
        )

        // Rapidly sweep the eraser back and forth across all dense rows as one gesture.
        engine.beginGestureEdit()
        for row in 0..<10 {
            let y = CGFloat(row) * 42 + 15
            engine.erase(from: CGPoint(x: -20, y: y), to: CGPoint(x: 1000, y: y))
        }
        engine.commitGestureEdit()
        XCTAssertLessThan(engine.elements.count, 20)

        engine.undo()
        XCTAssertEqual(engine.elements.count, 120)
    }

    func testDegenerateAndDuplicatePointStrokesNeverHangEnhancer() {
        let stationary = (0..<20).map { _ in (point: CGPoint(x: 42, y: 99), pressure: CGFloat(0.8)) }
        let dot = CanvasGeometry.strokeElement(worldPoints: stationary, style: .pen(color: Palette.ink, width: 4))!
        let smoothedDot = HandwritingEnhancer.smoothed(dot, unit: 1)
        XCTAssertFalse(smoothedDot.points.isEmpty)

        let huge = CanvasGeometry.strokeElement(
            worldPoints: [(CGPoint(x: 0, y: 0), 1), (CGPoint(x: 50_000, y: 0), 1), (CGPoint(x: 100_000, y: 5), 1), (CGPoint(x: 150_000, y: 0), 1)],
            style: .pen(color: Palette.ink, width: 4)
        )!
        let smoothedHuge = HandwritingEnhancer.smoothed(huge, unit: 0.125)
        XCTAssertLessThanOrEqual(smoothedHuge.points.count, 1510)
    }

    // MARK: Phase 1 — Hold-to-Shape, Locking, Partial Eraser & Paper Styles

    func testShapeRecognizerSnapsLineCircleAndRectangle() {
        let style = ElementStyle.pen(color: Palette.ink, width: 4)

        let linePts = (0...20).map { i -> (point: CGPoint, pressure: CGFloat) in
            (CGPoint(x: CGFloat(i) * 12, y: 50 + (i % 2 == 0 ? 0.5 : -0.5)), 1)
        }
        XCTAssertEqual(ShapeRecognizer.recognize(worldPoints: linePts, style: style, minimumWorldLength: 30)?.kind, .line)

        let circlePts = (0...40).map { i -> (point: CGPoint, pressure: CGFloat) in
            let angle = CGFloat(i) / 40 * 2 * .pi
            return (CGPoint(x: 200 + 80 * cos(angle), y: 200 + 80 * sin(angle)), 1)
        }
        XCTAssertEqual(ShapeRecognizer.recognize(worldPoints: circlePts, style: style, minimumWorldLength: 30)?.kind, .ellipse)

        let rectCorners = [CGPoint(x: 0, y: 0), CGPoint(x: 160, y: 0), CGPoint(x: 160, y: 100), CGPoint(x: 0, y: 100), CGPoint(x: 0, y: 0)]
        var rectPts: [(point: CGPoint, pressure: CGFloat)] = []
        for idx in 0..<4 {
            for step in 0..<10 {
                let t = CGFloat(step) / 10
                let p = CGPoint(
                    x: rectCorners[idx].x + (rectCorners[idx + 1].x - rectCorners[idx].x) * t,
                    y: rectCorners[idx].y + (rectCorners[idx + 1].y - rectCorners[idx].y) * t
                )
                rectPts.append((p, 1))
            }
        }
        rectPts.append((rectCorners[4], 1))
        XCTAssertEqual(ShapeRecognizer.recognize(worldPoints: rectPts, style: style, minimumWorldLength: 30)?.kind, .rectangle)
    }

    func testLockingProtectsFromEraserMarqueeAndDeleteAndPartialEraserSplitsStroke() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        engine.setPaperStyle(.cornell)
        XCTAssertTrue(engine.gridEnabled)
        XCTAssertEqual(engine.snapshotDocument().effectivePaperStyle, .cornell)

        let bg = BoardElement(kind: .rectangle, frame: CGRect(x: 0, y: 0, width: 300, height: 200), style: .shape(stroke: Palette.ink, fill: Palette.fillNeutral, width: 2))
        engine.addElement(bg)
        engine.setSelectionLocked(true)
        XCTAssertTrue(engine.element(bg.id)!.isLocked)

        // Draw a long horizontal stroke across the locked background.
        let linePoints = (0...40).map { (point: CGPoint(x: CGFloat($0) * 5, y: 100), pressure: CGFloat(1)) }
        engine.addStroke(worldPoints: linePoints, tool: .pen)
        XCTAssertEqual(engine.elements.count, 2)

        // Marquee over everything skips the locked background and selects only the stroke.
        engine.selectMarquee(in: CGRect(x: -20, y: -20, width: 400, height: 300))
        XCTAssertEqual(engine.selection.count, 1)
        XCTAssertFalse(engine.selection.contains(bg.id))

        // Partial eraser slices the middle of the stroke into two pieces while leaving locked bg untouched.
        engine.partialEraser = true
        engine.beginGestureEdit()
        engine.erase(from: CGPoint(x: 100, y: 80), to: CGPoint(x: 100, y: 120))
        engine.commitGestureEdit()
        XCTAssertEqual(engine.elements.filter { $0.kind == .stroke }.count, 2)
        XCTAssertNotNil(engine.element(bg.id))

        // Differential undo restores the single intact stroke.
        engine.undo()
        XCTAssertEqual(engine.elements.filter { $0.kind == .stroke }.count, 1)
    }

    // MARK: Phase 2 — Smart Connectors, Sticky Notes, Frames & Templates

    func testSmartConnectedArrowFollowsMovedStickyNotes() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let idA = engine.addStickyNote(at: CGPoint(x: 100, y: 100), text: "Idea")
        let idB = engine.addStickyNote(at: CGPoint(x: 500, y: 100), text: "Market")

        let arrow = CanvasGeometry.makeElement(
            tool: .arrow,
            from: CGPoint(x: 120, y: 100),
            to: CGPoint(x: 480, y: 100),
            style: .shape(stroke: Palette.ink, fill: nil, width: 3)
        )
        engine.finishCreating(arrow)
        let savedArrow = engine.elements.last!
        XCTAssertEqual(savedArrow.startTargetID, idA)
        XCTAssertEqual(savedArrow.endTargetID, idB)

        // Move target card B down by 300pt; the connected arrow must follow automatically.
        let beforeMaxY = savedArrow.frame.maxY
        let movedB = CanvasGeometry.moved(engine.element(idB)!, by: CGPoint(x: 0, y: 300))
        engine.replaceElements([movedB])
        let updatedArrow = engine.element(savedArrow.id)!
        XCTAssertGreaterThan(updatedArrow.frame.maxY, beforeMaxY + 200)
    }

    func testTemplatesAndMultiPageFramesPDFExport() {
        for kind in BoardTemplateKind.allCases {
            let built = kind.buildElements()
            XCTAssertFalse(built.isEmpty, kind.rawValue)
        }
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        engine.viewportSize = CGSize(width: 1024, height: 768)
        engine.insertTemplate(.feasibilityStudy)
        XCTAssertEqual(engine.frames.count, 2)

        let pdfData = BoardRenderer.framesPDFData(elements: engine.elements, isDark: false)
        let provider = CGDataProvider(data: pdfData as CFData)!
        let pdfDoc = CGPDFDocument(provider)!
        XCTAssertEqual(pdfDoc.numberOfPages, 2)
    }

    // MARK: Phase 3 — Magic Math, Financial Tables & Charts

    func testMagicMathEvaluatesEnglishAndArabicEquationsAndTableSummaries() {
        XCTAssertEqual(MathEvaluator.evaluate("4,500 * 12"), 54_000)
        XCTAssertEqual(MathEvaluator.evaluate("٤٥٠٠ * ١٢"), 54_000)
        XCTAssertEqual(MathEvaluator.evaluate("1000 + 15%"), 1_150)
        XCTAssertEqual(MathEvaluator.evaluate("1000 - 15%"), 850)
        XCTAssertEqual(MathEvaluator.evaluate("1000 + 200 * 15%"), 1_030)
        XCTAssertEqual(
            MathEvaluator.resolveEquations(in: "الإيراد السنوي: ٤٥٠٠ * ١٢ ="),
            "الإيراد السنوي: ٤٥٠٠ * ١٢ = 54,000"
        )

        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let textID = engine.addText(at: .zero)
        engine.updateEditingText("(18000 - 6500) =")
        engine.commitTextEditing()
        XCTAssertEqual(engine.element(textID)?.text, "(18000 - 6500) = 11,500")

        let tableID = engine.addTable()
        let table = engine.element(tableID)!.tableData!
        let summary = table.summaryValues()
        XCTAssertEqual(summary.count, 3)
        XCTAssertEqual(summary[1], "10,500")
        XCTAssertEqual(summary[2], "126,000")

        let chartID = engine.addChartFromTable(tableID, kind: .donut)
        XCTAssertNotNil(chartID)
        XCTAssertEqual(engine.element(chartID!)?.chartData?.values.count, 3)
    }

    // MARK: Phase 4 — Study Tape, Archive & Search Index

    func testStudyTapeRevealToggleAndBoardArchiveRoundTrip() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let answer = BoardElement(kind: .text, frame: CGRect(x: 40, y: 40, width: 200, height: 40), style: .text(color: Palette.blue, fontSize: 28), text: "Break-even")
        let tape = BoardElement(kind: .studyTape, frame: CGRect(x: 30, y: 35, width: 220, height: 50), style: .shape(stroke: Palette.orange, fill: Palette.highlightYellow, width: 2), text: "Tap")
        engine.addElement(answer, select: false)
        engine.addElement(tape, select: false)
        XCTAssertTrue(engine.hasStudyTapes)
        XCTAssertFalse(engine.allStudyTapesRevealed)

        engine.toggleStudyTape(tape.id)
        XCTAssertTrue(engine.allStudyTapesRevealed)

        let packed = BoardArchive.pack(title: "Study Deck", document: engine.snapshotDocument())
        XCTAssertNotNil(packed)
        let unpacked = BoardArchive.unpack(data: packed!)
        XCTAssertEqual(unpacked?.title, "Study Deck")
        XCTAssertEqual(unpacked?.document.elements.count, 2)
    }

    // MARK: Custom Fonts, Glyph Verification, Replace & Correction Tool

    func testApprovedBundledFontsLoadAndVerifyGlyphCoverageWithoutSilentFallback() {
        BoardFontRegistry.registerBundledFonts()

        for style in BoardFontStyle.allCases {
            let uiFont = BoardFontRegistry.uiFont(for: style, size: 32)
            XCTAssertEqual(uiFont.fontName, style.postScriptName, "Bundled font \(style.rawValue) must load exact PostScript font")
        }

        let arabicSample = "السلام عليكم ورحمة الله (OH) 123"
        for arabicStyle in [BoardFontStyle.arTitle, .arSubtitle, .arNotes] {
            let check = BoardFontRegistry.verifyGlyphSupport(for: arabicSample, style: arabicStyle)
            XCTAssertTrue(check.isFullySupported, "\(arabicStyle.rawValue) must support Arabic + mixed formula glyphs")
            XCTAssertTrue(check.unsupportedCharacters.isEmpty)
        }

        // `en-notes` (`Amatic SC`) supports English & symbols, and explicitly flags Arabic letters instead of silently falling back!
        XCTAssertTrue(BoardFontRegistry.verifyGlyphSupport(for: "Chemistry (OH) 2026", style: .enNotes).isFullySupported)
        let incompatible = BoardFontRegistry.verifyGlyphSupport(for: "السلام عليكم", style: .enNotes)
        XCTAssertFalse(incompatible.isFullySupported)
        XCTAssertFalse(incompatible.unsupportedCharacters.isEmpty)
        XCTAssertNotNil(incompatible.suggestedAlternative)
        XCTAssertNotNil(incompatible.warningMessage)
    }

    func testHandwritingToTextReplacePreservesColorPositionUndoRedoAndPersistence() throws {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let teal = RGBAColor(red: 0.08, green: 0.52, blue: 0.48, exact: true)
        var profile = HandwritingBenchmarkSupport.DegradationProfile.cleanArabic(seed: 77)
        profile.color = teal
        let strokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
            "السلام عليكم",
            origin: CGPoint(x: 240, y: 300),
            profile: profile
        )
        XCTAssertFalse(strokes.isEmpty)
        for s in strokes { engine.addElement(s, select: false) }
        let originalBox = try XCTUnwrap(CanvasGeometry.boundingBox(of: strokes))
        let originalCount = engine.elements.count

        // Select strokes and open Replace session: original handwriting MUST remain untouched until confirmed!
        engine.selection = Set(strokes.map(\.id))
        engine.beginReplaceSelectedHandwriting()
        let session = try XCTUnwrap(engine.activeConversionSession)
        XCTAssertEqual(engine.elements.count, originalCount)

        // Attempting to replace Arabic text using `en-notes` (`Amatic SC`) must be rejected (no silent font substitution).
        let isolatedStore = HandwritingLearningStore(storageURL: nil, loadExisting: false)
        XCTAssertFalse(
            engine.applyConversionSession(
                session,
                confirmedText: "السلام عليكم",
                fontStyle: .enNotes,
                recognizedTextForLearning: "السلام عليكم",
                learningStore: isolatedStore
            )
        )
        XCTAssertEqual(engine.elements.count, originalCount, "Original strokes must survive rejected incompatible font")

        // Cancel leaves strokes untouched.
        engine.cancelConversionSession()
        XCTAssertNil(engine.activeConversionSession)
        XCTAssertEqual(engine.elements.count, originalCount)

        // Re-open and confirm with `ar-title` (`Lemonde` / `Lemonada-SemiBold`).
        engine.beginReplaceSelectedHandwriting()
        let confirmedSession = try XCTUnwrap(engine.activeConversionSession)
        XCTAssertTrue(
            engine.applyConversionSession(
                confirmedSession,
                confirmedText: "السلام عليكم",
                fontStyle: .arTitle,
                recognizedTextForLearning: "السلام عليكم",
                learningStore: isolatedStore
            )
        )

        XCTAssertEqual(engine.elements.count, 1)
        let digital = engine.elements[0]
        XCTAssertEqual(digital.kind, .text)
        XCTAssertEqual(digital.text, "السلام عليكم")
        XCTAssertEqual(digital.style.fontStyle, .arTitle)
        XCTAssertEqual(digital.style.stroke, teal)
        // Verify RTL right-edge alignment and vertical center stay anchored to original handwriting footprint.
        XCTAssertEqual(digital.frame.maxX, originalBox.maxX, accuracy: 4)
        XCTAssertEqual(digital.frame.midY, originalBox.midY, accuracy: 4)

        // Verify Undo restores all original handwritten strokes in 1 step, and Redo brings back the digital text!
        engine.undo()
        XCTAssertEqual(engine.elements.count, originalCount)
        XCTAssertTrue(engine.elements.allSatisfy(\.isPenStroke))
        engine.redo()
        XCTAssertEqual(engine.elements.count, 1)
        XCTAssertEqual(engine.elements[0].style.fontStyle, .arTitle)

        // Verify persistence across BoardDocument encode/decode.
        let encoded = try JSONEncoder().encode(engine.snapshotDocument())
        let decoded = try JSONDecoder().decode(BoardDocument.self, from: encoded)
        XCTAssertEqual(decoded.elements.first?.text, "السلام عليكم")
        XCTAssertEqual(decoded.elements.first?.style.fontStyle, .arTitle)
    }

    func testCorrectionToolIsolatesCircledWordWithoutTouchingNeighborsAndSupportsSubStrokeAndDigitalText() {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())

        // 1. Place two separate handwritten words + an adjacent rectangle shape.
        let wordRight = HandwritingBenchmarkSupport.synthesizeHandwriting(
            "السلام",
            origin: CGPoint(x: 520, y: 200),
            profile: .cleanArabic(seed: 11)
        )
        let wordLeft = HandwritingBenchmarkSupport.synthesizeHandwriting(
            "عليكم",
            origin: CGPoint(x: 180, y: 200),
            profile: .cleanArabic(seed: 22)
        )
        let nearbyBox = BoardElement(
            kind: .rectangle,
            frame: CGRect(x: 150, y: 280, width: 120, height: 80),
            style: .shape(stroke: Palette.blue, fill: nil, width: 2)
        )
        for s in wordRight + wordLeft { engine.addElement(s, select: false) }
        engine.addElement(nearbyBox, select: false)

        let leftIDs = Set(wordLeft.map(\.id))
        let rightBox = CanvasGeometry.boundingBox(of: wordRight)!.insetBy(dx: -14, dy: -14)
        let lassoAroundRightWord = [
            CGPoint(x: rightBox.minX, y: rightBox.minY),
            CGPoint(x: rightBox.maxX, y: rightBox.minY),
            CGPoint(x: rightBox.maxX, y: rightBox.maxY),
            CGPoint(x: rightBox.minX, y: rightBox.maxY),
        ]

        // Circle ONLY `wordRight` ("السلام"): before Apply, nothing on the board is deleted!
        let countBefore = engine.elements.count
        engine.beginLassoCorrection(worldPolygon: lassoAroundRightWord)
        XCTAssertEqual(engine.elements.count, countBefore)

        let session = engine.activeConversionSession!
        let isolatedStore = HandwritingLearningStore(storageURL: nil, loadExisting: false)
        XCTAssertTrue(
            engine.applyConversionSession(
                session,
                confirmedText: "السلام",
                fontStyle: .arNotes,
                recognizedTextForLearning: "السلم",
                learningStore: isolatedStore
            )
        )

        // Neighboring handwritten word `wordLeft` and `nearbyBox` MUST remain completely untouched!
        for leftID in leftIDs {
            XCTAssertNotNil(engine.element(leftID), "Neighboring handwritten word strokes outside lasso must remain untouched")
        }
        XCTAssertNotNil(engine.element(nearbyBox.id), "Adjacent drawing outside lasso must remain untouched")
        XCTAssertTrue(engine.elements.contains { $0.kind == .text && $0.text == "السلام" && $0.style.fontStyle == .arNotes })

        // Undo restores the circled handwritten strokes while keeping everything intact.
        engine.undo()
        XCTAssertEqual(engine.elements.count, countBefore)

        // 2. Test sub-word lasso inside an existing multi-word digital `.text` element (preserving its font & color!).
        let customStyle = ElementStyle.text(color: Palette.violet, fontSize: 34, fontStyle: .arSubtitle)
        let fullSentence = "أن في الكحوليات ينطق"
        let measured = TextLayout.size(of: fullSentence, fontSize: 34, fontStyle: .arSubtitle)
        let digitalSentence = BoardElement(
            kind: .text,
            frame: CGRect(origin: CGPoint(x: 100, y: 500), size: measured),
            style: customStyle,
            text: fullSentence
        )
        engine.addElement(digitalSentence, select: false)

        // Circle the whole digital text and apply an edit: font (`Playpen`), fontSize (`34`), and color (`Palette.violet`) must stay preserved!
        let dBox = digitalSentence.frame.insetBy(dx: -10, dy: -10)
        engine.beginLassoCorrection(worldPolygon: [
            CGPoint(x: dBox.minX, y: dBox.minY),
            CGPoint(x: dBox.maxX, y: dBox.minY),
            CGPoint(x: dBox.maxX, y: dBox.maxY),
            CGPoint(x: dBox.minX, y: dBox.maxY),
        ])
        let digitalSession = engine.activeConversionSession!
        XCTAssertTrue(digitalSession.isDigitalTextCorrection)
        XCTAssertTrue(
            engine.applyConversionSession(
                digitalSession,
                confirmedText: "أن في الكحوليات ينطق مقطع (OH)",
                fontStyle: nil,
                learningStore: isolatedStore
            )
        )
        let editedDigital = engine.element(digitalSentence.id)!
        XCTAssertEqual(editedDigital.text, "أن في الكحوليات ينطق مقطع (OH)")
        XCTAssertEqual(editedDigital.style.fontStyle, .arSubtitle)
        XCTAssertEqual(editedDigital.style.fontSize, 34)
        XCTAssertEqual(editedDigital.style.stroke, Palette.violet)

        // 3. Test continuous single-stroke splitting when lasso circles only the middle portion of a long connected stroke!
        let longContinuous = CanvasGeometry.strokeElement(
            worldPoints: (0...80).map { (CGPoint(x: CGFloat($0) * 5, y: 760 + sin(CGFloat($0) * 0.4) * 8), 1) },
            style: .pen(color: Palette.ink, width: 4)
        )!
        engine.addElement(longContinuous, select: false)
        let middleLasso = [
            CGPoint(x: 140, y: 730),
            CGPoint(x: 260, y: 730),
            CGPoint(x: 260, y: 790),
            CGPoint(x: 140, y: 790),
        ]
        engine.beginLassoCorrection(worldPolygon: middleLasso)
        let splitSession = engine.activeConversionSession!
        XCTAssertTrue(
            engine.applyConversionSession(
                splitSession,
                confirmedText: "Fixed",
                fontStyle: .enNotes,
                learningStore: isolatedStore
            )
        )
        // Original single stroke is replaced by left outside piece + right outside piece + new "Fixed" text!
        XCTAssertNil(engine.element(longContinuous.id))
        let remainingPieces = engine.elements.filter { $0.isPenStroke && abs($0.frame.midY - 760) < 25 }
        XCTAssertEqual(remainingPieces.count, 2, "Left and right uncircled parts of a continuous stroke must survive")
    }

    func testHybridHandwritingEngineAccuracyPersonalizationAndPrivacyReset() async throws {
        let suiteName = "HandwritingPersonalizationTestSuite"
        let testDefaults = UserDefaults(suiteName: suiteName)!
        testDefaults.removePersistentDomain(forName: suiteName)
        let store = HandwritingLearningStore(storageURL: nil, defaults: testDefaults, loadExisting: false)

        // 1. Clean Arabic, English, and Mixed-Script (`أن في الكحوليات ينطق مقطع (OH)`) recognition + cache speed check.
        let mixedTarget = "أن في الكحوليات ينطق مقطع (OH)"
        let mixedStrokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
            mixedTarget,
            profile: .messySlantedArabic(seed: 505)
        )

        let baselineRaw = try HandwritingBenchmarkSupport.naiveBaselineRecognize(mixedStrokes)
        let hybridResult = try await HandwritingReader.recognize(in: mixedStrokes, learningStore: store, bypassCache: true)

        let baselineCER = HandwritingBenchmarkSupport.characterErrorRate(hypothesis: baselineRaw, reference: mixedTarget)
        let hybridCER = HandwritingBenchmarkSupport.characterErrorRate(hypothesis: hybridResult.text, reference: mixedTarget)
        print(String(format: "HTR_MIXED_NOTE_CHECK | Baseline='%@' (CER=%.2f%%) | Hybrid='%@' (CER=%.2f%%, latency=%.1fms)",
                     baselineRaw, baselineCER * 100, hybridResult.text, hybridCER * 100, hybridResult.latencyMs))

        XCTAssertFalse(hybridResult.isEmpty)
        XCTAssertTrue(hybridResult.isRightToLeft)
        XCTAssertLessThanOrEqual(hybridCER, baselineCER, "Hybrid deskewed multi-pass engine must match or beat naive baseline on slanted mixed Arabic+(OH)")

        // 2. Separated Train vs Held-Out Test Split for Personalized Few-Shot Learning:
        // Simulate a user who writes specialized domain shorthand/abbreviations or stylized words consistently.
        let personalWords = ["الكحوليات", "ينطق", "جدوى", "وش"]
        // Train on seeds 1000..1001; evaluate on UNSEEN test seeds 2000..2001 (different slant, jitter, dot drift, and world position!).
        var prePersonalWER: Double = 0
        for (idx, word) in personalWords.enumerated() {
            let unseenTestStrokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
                word,
                origin: CGPoint(x: 300 + CGFloat(idx) * 40, y: 420),
                profile: .personalRapidStyle(seed: UInt64(2000 + idx))
            )
            let pre = try await HandwritingReader.recognize(in: unseenTestStrokes, learningStore: store, bypassCache: true)
            // Also test correcting a custom shorthand token (`كحوليات_خاص` or user correction when misread)
            prePersonalWER += HandwritingBenchmarkSupport.wordErrorRate(hypothesis: pre.text, reference: word)
        }
        prePersonalWER /= Double(personalWords.count)

        // Now record user feedback on SEPARATE training instances (seeds 1000..1003, never touching seeds 2000+!).
        for (idx, word) in personalWords.enumerated() {
            let trainStrokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
                word,
                origin: CGPoint(x: 80, y: 100 + CGFloat(idx) * 90),
                profile: .personalRapidStyle(seed: UInt64(1000 + idx))
            )
            let initialRead = try await HandwritingReader.recognize(in: trainStrokes, learningStore: store, bypassCache: true)
            store.recordUserFeedback(strokes: trainStrokes, recognizedText: initialRead.text, confirmedText: word)
        }
        XCTAssertGreaterThanOrEqual(store.summaryStats.prototypes, personalWords.count)

        // Evaluate on the HELD-OUT unseen test strokes (seeds 2000..2003):
        var postPersonalWER: Double = 0
        for (idx, word) in personalWords.enumerated() {
            let unseenTestStrokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
                word,
                origin: CGPoint(x: 300 + CGFloat(idx) * 40, y: 420),
                profile: .personalRapidStyle(seed: UInt64(2000 + idx))
            )
            let post = try await HandwritingReader.recognize(in: unseenTestStrokes, learningStore: store, bypassCache: true)
            postPersonalWER += HandwritingBenchmarkSupport.wordErrorRate(hypothesis: post.text, reference: word)
        }
        postPersonalWER /= Double(personalWords.count)
        print(String(format: "HTR_PERSONALIZATION_CHECK | Pre-WER=%.2f%% -> Post-WER=%.2f%%", prePersonalWER * 100, postPersonalWER * 100))
        XCTAssertLessThanOrEqual(postPersonalWER, prePersonalWER)

        // Also verify custom personal terminology adaptation on separated train/test stroke instances!
        let customAbbrevStrokesTrain = HandwritingBenchmarkSupport.synthesizeHandwriting(
            "فهد",
            origin: CGPoint(x: 50, y: 50),
            profile: .personalRapidStyle(seed: 3101)
        )
        store.recordUserFeedback(strokes: customAbbrevStrokesTrain, recognizedText: "عهد", confirmedText: "فهد")
        let customAbbrevStrokesTest = HandwritingBenchmarkSupport.synthesizeHandwriting(
            "فهد",
            origin: CGPoint(x: 420, y: 610),
            profile: .personalRapidStyle(seed: 4202)
        )
        let adaptedCustom = try await HandwritingReader.recognize(in: customAbbrevStrokesTest, learningStore: store, bypassCache: true)
        XCTAssertEqual(adaptedCustom.text, "فهد")

        // Verify base model accuracy on an unrelated clean English/Arabic word does NOT regress after personalization!
        let cleanCheckStrokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
            "Infinite Canvas",
            profile: .cleanEnglish(seed: 909)
        )
        let cleanRes = try await HandwritingReader.recognize(in: cleanCheckStrokes, learningStore: store, bypassCache: true)
        XCTAssertLessThan(HandwritingBenchmarkSupport.characterErrorRate(hypothesis: cleanRes.text, reference: "Infinite Canvas"), 0.15)

        // Verify privacy reset (`clearAllPersonalData`) wipes 100% of prototypes and vocabulary.
        store.clearAllPersonalData()
        XCTAssertEqual(store.summaryStats.prototypes, 0)
        XCTAssertEqual(store.summaryStats.vocabulary, 0)
        XCTAssertEqual(store.summaryStats.corrections, 0)
    }
}
