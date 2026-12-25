import CoreGraphics
import Foundation

/// Everything that is persisted for a board: its elements, the camera the user left it at and the
/// optional grid. Board content lives in `<boardID>.board` as JSON (see `BoardStore`).
struct BoardDocument: Codable, Equatable {
    var version: Int = 1
    var elements: [BoardElement] = []
    var camera: Camera = Camera()
    var gridEnabled: Bool = false
    /// False until the first layout has centered the initial view; stops a blank board from
    /// re-centering after the user pans it to the world origin.
    var initialized: Bool = false
}
