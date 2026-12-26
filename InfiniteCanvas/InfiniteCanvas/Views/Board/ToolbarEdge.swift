import SwiftUI

/// The side of the board the tool bar sits on: a row at the top or bottom, a column at the sides.
enum ToolbarEdge: String, CaseIterable, Identifiable {
    case top
    case bottom
    case left
    case right

    /// The `UserDefaults` key the board and the bar share.
    static let key = "toolbarEdge"

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbolName: String {
        switch self {
        case .top: return "arrow.up"
        case .bottom: return "arrow.down"
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        }
    }

    var isColumn: Bool { self == .left || self == .right }

    var alignment: Alignment {
        switch self {
        case .top: return .top
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }
}
