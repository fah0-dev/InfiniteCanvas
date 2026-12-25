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

    private func dock(_ menu: String, _ position: String) {
        app.buttons[menu].firstMatch.tap()
        let option = app.buttons[position].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
    }

    func testHighlighterAndColors() {
        write()
        app.buttons["Highlighter"].firstMatch.tap()
        for y in [0.40, 0.42, 0.44, 0.46] {
            drag(CGVector(dx: 0.40, dy: y), CGVector(dx: 0.74, dy: y + 0.01))
        }
        shoot("1-highlighter-dark")

        app.buttons["Pen"].firstMatch.tap()
        app.buttons["RGB"].firstMatch.tap()
        let hex = app.staticTexts["rgbHex"]
        XCTAssertTrue(hex.waitForExistence(timeout: 5))
        let before = hex.label
        app.sliders["G channel"].adjust(toNormalizedSliderPosition: 0.2)
        app.sliders["B channel"].adjust(toNormalizedSliderPosition: 0.9)
        shoot("2-rgb-sliders")
        XCTAssertNotEqual(hex.label, before)
        let thickness = app.staticTexts["thicknessValue"].label
        app.sliders["Thickness"].adjust(toNormalizedSliderPosition: 0.6)
        shoot("2-thickness")
        XCTAssertNotEqual(app.staticTexts["thicknessValue"].label, thickness)
        drag(CGVector(dx: 0.45, dy: 0.60), CGVector(dx: 0.70, dy: 0.62))
        shoot("2-rgb-stroke")

        XCUIDevice.shared.appearance = .light
        app.buttons["Most used"].firstMatch.tap()
        shoot("3-most-used-light")
    }

    func testDocking() {
        app.buttons["Pen"].firstMatch.tap()
        let screen = app.frame
        dock("Move toolbar", "Top Right")
        dock("Move panel", "Bottom Right")
        let toolbar = app.otherElements["floatingToolbar"].firstMatch
        let panel = app.otherElements["floatingPanel"].firstMatch
        shoot("4-toolbar-top-right")
        XCTAssertLessThan(toolbar.frame.midY, screen.midY)
        XCTAssertGreaterThan(toolbar.frame.midX, screen.midX)
        XCTAssertGreaterThan(panel.frame.midX, screen.midX)
        XCTAssertGreaterThan(panel.frame.maxY, screen.midY)

        dock("Move toolbar", "Bottom Left")
        dock("Move panel", "Top Left")
        shoot("5-toolbar-bottom-left")
        XCTAssertGreaterThan(toolbar.frame.midY, screen.midY)
        XCTAssertLessThan(panel.frame.midX, screen.midX)
        XCTAssertFalse(panel.frame.intersects(toolbar.frame))

        dock("Move toolbar", "Bottom Center")
        dock("Move panel", "Bottom Left")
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
