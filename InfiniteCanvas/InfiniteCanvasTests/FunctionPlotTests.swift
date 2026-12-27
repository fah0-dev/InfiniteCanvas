import XCTest
@testable import InfiniteCanvas

extension CanvasTests {
    func testFunctionParsing() {
        let cases: [(String, Double, Double)] = [
            ("f(x) = x^2 - 3", 2, 1),
            ("g(x)=√(x+1)", 3, 2),
            ("y = 2^x", 3, 8),
            ("-x²", 3, -9),
            ("2x(x+1)", 2, 12),
            ("√(x)^2", 4, 4),
            ("2|x - 1|", -2, 6),
            ("e^x", 0, 1),
            ("جذر(س)", 9, 3),
            ("∛x", -8, -2),
            ("log(x) + ln(e)", 100, 3),
        ]
        for (text, x, expected) in cases {
            guard let function = FunctionPlot.compile(text) else {
                XCTFail("Could not read \(text)")
                continue
            }
            XCTAssertEqual(function(x), expected, accuracy: 1e-9, text)
        }
        for text in ["", "x+", "(x", "hello", "x=2x=3", "sin x"] {
            XCTAssertNil(FunctionPlot.compile(text), text)
        }
    }

    func testAsymptoteIsNotConnected() throws {
        let function = try XCTUnwrap(FunctionPlot.compile("1/x"))
        let segments = FunctionPlot.segments(of: function, range: 10)
        XCTAssertEqual(segments.count, 2)
        for segment in segments {
            XCTAssertTrue(segment.allSatisfy { abs($0.y) <= 10 })
            XCTAssertEqual(Set(segment.map { $0.y > 0 }).count, 1)
        }
    }

    func testGraphIsOneUndoableGroup() throws {
        let engine = CanvasEngine(boardID: UUID(), document: BoardDocument())
        let function = try XCTUnwrap(FunctionPlot.compile("x"))
        engine.addGraph(range: 5, curves: [.init(label: "f(x) = x", function: function, color: Palette.blue)])
        XCTAssertFalse(engine.elements.isEmpty)
        XCTAssertEqual(Set(engine.elements.map(\.groupID)).count, 1)
        engine.undo()
        XCTAssertTrue(engine.elements.isEmpty)
    }
}
