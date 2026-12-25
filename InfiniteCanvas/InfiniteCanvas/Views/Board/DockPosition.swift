import SwiftUI

/// Where a floating bar or panel sits on the board.
enum DockPosition: String, CaseIterable, Identifiable {
    case topLeft
    case topCenter
    case topRight
    case bottomLeft
    case bottomCenter
    case bottomRight

    /// `UserDefaults` keys the board and the bars share.
    static let toolbarKey = "toolbarDock"
    static let panelKey = "panelDock"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .topLeft: return "Top Left"
        case .topCenter: return "Top Center"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomCenter: return "Bottom Center"
        case .bottomRight: return "Bottom Right"
        }
    }

    var symbolName: String {
        switch self {
        case .topLeft: return "arrow.up.left"
        case .topCenter: return "arrow.up"
        case .topRight: return "arrow.up.right"
        case .bottomLeft: return "arrow.down.left"
        case .bottomCenter: return "arrow.down"
        case .bottomRight: return "arrow.down.right"
        }
    }

    var isTop: Bool {
        switch self {
        case .topLeft, .topCenter, .topRight: return true
        case .bottomLeft, .bottomCenter, .bottomRight: return false
        }
    }

    var alignment: Alignment {
        switch self {
        case .topLeft, .bottomLeft: return .leading
        case .topCenter, .bottomCenter: return .center
        case .topRight, .bottomRight: return .trailing
        }
    }
}

/// The small "move" button on a bar or panel that picks where it is docked.
struct DockMenu: View {
    let title: String
    @Binding var position: DockPosition
    var size = CGSize(width: 28, height: 28)

    var body: some View {
        Menu {
            Picker(title, selection: $position) {
                ForEach(DockPosition.allCases) { option in
                    Label(option.title, systemImage: option.symbolName).tag(option)
                }
            }
        } label: {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}
