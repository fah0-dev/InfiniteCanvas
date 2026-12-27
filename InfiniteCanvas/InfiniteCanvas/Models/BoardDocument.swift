import CoreGraphics
import Foundation

enum PaperStyle: String, Codable, CaseIterable, Identifiable {
    case blank
    case dots
    case ruled
    case squared
    case cornell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blank: return "Blank Paper"
        case .dots: return "Dot Grid"
        case .ruled: return "Ruled Lines"
        case .squared: return "Squared Grid"
        case .cornell: return "Cornell Study"
        }
    }

    var symbolName: String {
        switch self {
        case .blank: return "rectangle"
        case .dots: return "circle.grid.3x3"
        case .ruled: return "line.3.horizontal"
        case .squared: return "squareshape.split.3x3"
        case .cornell: return "sidebar.left"
        }
    }
}

/// Everything that is persisted for a board: its elements, the camera the user left it at and the
/// paper template. Board content lives in `<boardID>.board` as JSON (see `BoardStore`).
struct BoardDocument: Codable, Equatable {
    var version: Int = 1
    var elements: [BoardElement] = []
    var camera: Camera = Camera()
    var gridEnabled: Bool = false
    var paperStyle: PaperStyle?
    /// False until the first layout has centered the initial view; stops a blank board from
    /// re-centering after the user pans it to the world origin.
    var initialized: Bool = false

    var effectivePaperStyle: PaperStyle {
        if let paperStyle { return paperStyle }
        return gridEnabled ? .dots : .blank
    }
}
