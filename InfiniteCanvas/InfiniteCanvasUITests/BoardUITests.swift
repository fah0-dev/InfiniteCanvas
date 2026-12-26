import XCTest

/// Drives the real app on an iPad simulator with a finger and keeps screenshots of every step.
final class BoardUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launchArguments = ["-fingerDrawing", "YES"]
        app.launch()
        app.buttons["Add board or folder"].firstMatch.tap()
        app.buttons["New Board"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Highlighter"].waitForExistence(timeout: 10))
    }

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func drag(_ from: CGVector, _ to: CGVector) {
        app.coordinate(withNormalizedOffset: from)
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: to))
    }

    private func write() {
        app.buttons["Pen"].firstMatch.tap()
        for x in stride(from: 0.42, to: 0.70, by: 0.05) {
            drag(CGVector(dx: x, dy: 0.40), CGVector(dx: x + 0.03, dy: 0.47))
        }
    }

    private func moveToolbar(to side: String) {
        app.buttons["Move toolbar"].firstMatch.tap()
        let option = app.buttons[side].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
    }

    private func touch(_ element: XCUIElement, _ x: Double, _ y: Double) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func testHighlighterAndColors() {
        write()
        app.buttons["Highlighter"].firstMatch.tap()
        for y in [0.40, 0.42, 0.44, 0.46] {
            drag(CGVector(dx: 0.40, dy: y), CGVector(dx: 0.74, dy: y + 0.01))
        }
        shoot("1-highlighter-dark")

        app.buttons["Pen"].firstMatch.tap()
        let square = app.otherElements["colorSquare"].firstMatch
        XCTAssertTrue(square.waitForExistence(timeout: 5))
        let before = square.value as? String
        touch(app.otherElements["hueStrip"].firstMatch, 0.1, 0.5)
            .press(forDuration: 0.05, thenDragTo: touch(app.otherElements["hueStrip"].firstMatch, 0.5, 0.5))
        let hue = square.value as? String
        XCTAssertNotEqual(hue, before)
        touch(square, 0.5, 0.5).press(forDuration: 0.05, thenDragTo: touch(square, 0.8, 0.3))
        XCTAssertNotEqual(square.value as? String, hue)

        let thickness = app.staticTexts["thicknessValue"].label
        app.sliders["Thickness"].adjust(toNormalizedSliderPosition: 0.6)
        XCTAssertNotEqual(app.staticTexts["thicknessValue"].label, thickness)
        drag(CGVector(dx: 0.45, dy: 0.60), CGVector(dx: 0.70, dy: 0.62))
        shoot("2-color-square")

        XCUIDevice.shared.appearance = .light
        shoot("3-color-square-light")
    }

    func testEraser() {
        write()
        app.buttons["Eraser"].firstMatch.tap()
        XCTAssertFalse(app.otherElements["floatingPanel"].exists)
        drag(CGVector(dx: 0.40, dy: 0.435), CGVector(dx: 0.60, dy: 0.435))
        shoot("4-half-erased")
        app.buttons["Undo"].firstMatch.tap()
        shoot("5-erase-undone")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testToolbarSidesAndPanel() {
        app.buttons["Pen"].firstMatch.tap()
        let screen = app.frame
        let toolbar = app.otherElements["floatingToolbar"].firstMatch
        let panel = app.otherElements["floatingPanel"].firstMatch
        for side in ["Left", "Right", "Top", "Bottom"] {
            moveToolbar(to: side)
            shoot("6-toolbar-\(side.lowercased())")
            let frame = toolbar.frame
            XCTAssertFalse(panel.frame.intersects(frame), side)
            switch side {
            case "Left":
                XCTAssertGreaterThan(frame.height, frame.width)
                XCTAssertLessThan(frame.maxX, screen.midX)
            case "Right":
                XCTAssertGreaterThan(frame.height, frame.width)
                XCTAssertGreaterThan(frame.minX, screen.midX)
            case "Top":
                XCTAssertGreaterThan(frame.width, frame.height)
                XCTAssertLessThan(frame.maxY, screen.midY)
            default:
                XCTAssertGreaterThan(frame.width, frame.height)
                XCTAssertGreaterThan(frame.minY, screen.midY)
            }
        }

        // Drag the panel by its title to the upper right.
        let start = panel.frame
        touch(panel, 0.35, 0.04)
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.2)))
        shoot("7-panel-dragged")
        XCTAssertGreaterThan(panel.frame.midX, start.midX + 200)
        XCTAssertLessThan(panel.frame.minY, start.minY - 50)

        // Hide it while writing, then bring it back.
        app.buttons["Hide panel"].firstMatch.tap()
        XCTAssertFalse(panel.exists)
        write()
        shoot("8-panel-hidden")
        app.buttons["Show panel"].firstMatch.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
    }

    func testAutoSizeAndTranslator() {
        for _ in 0..<12 { app.buttons["Zoom out"].firstMatch.tap() }
        write()
        app.buttons["Select"].firstMatch.tap()
        drag(CGVector(dx: 0.36, dy: 0.34), CGVector(dx: 0.76, dy: 0.54))
        let size = app.staticTexts["sizeValue"]
        XCTAssertTrue(size.waitForExistence(timeout: 5))
        XCTAssertEqual(size.label, "1000%")
        shoot("6-selected-at-10-percent")
        app.buttons["Auto size"].firstMatch.tap()
        XCTAssertEqual(size.label, "100%")
        app.buttons["Reset zoom to 100 percent"].firstMatch.tap()
        app.buttons["Zoom to fit"].firstMatch.tap()
        shoot("7-after-auto-size")
        app.sliders["Size"].adjust(toNormalizedSliderPosition: 0.7)
        XCTAssertNotEqual(size.label, "100%")
        shoot("8-size-slider")

        app.buttons["Translate"].firstMatch.tap()
        XCTAssertTrue(app.textViews["translatorSource"].waitForExistence(timeout: 10))
        shoot("9-translator")
    }
}
