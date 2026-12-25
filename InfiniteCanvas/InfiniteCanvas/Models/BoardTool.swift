import Foundation

enum BoardTool: String, CaseIterable, Identifiable, Codable {
    case selection
    case pen
    case highlighter
    case eraser
    case rectangle
    case square
    case ellipse
    case triangle
    case diamond
    case arrow
    case line
    case text
    case image

    var id: String { rawValue }

    var title: String {
        switch self {
        case .selection: return "Select"
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .eraser: return "Eraser"
        case .rectangle: return "Rectangle"
        case .square: return "Square"
        case .ellipse: return "Circle"
        case .triangle: return "Triangle"
        case .diamond: return "Diamond"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .text: return "Text"
        case .image: return "Image"
        }
    }

    var symbolName: String {
        switch self {
        case .selection: return "cursorarrow"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .rectangle: return "rectangle"
        case .square: return "square"
        case .ellipse: return "circle"
        case .triangle: return "triangle"
        case .diamond: return "diamond"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .text: return "textformat"
        case .image: return "photo"
        }
    }

    var isInkTool: Bool {
        self == .pen || self == .highlighter
    }

    var isShapeTool: Bool {
        switch self {
        case .rectangle, .square, .ellipse, .triangle, .diamond, .arrow, .line: return true
        default: return false
        }
    }

    /// Tools that stay selected after being tapped in the floating palette.
    static let paletteTools: [BoardTool] = [
        .selection, .pen, .highlighter, .eraser,
        .rectangle, .square, .ellipse, .triangle, .diamond, .arrow, .line, .text
    ]
}
