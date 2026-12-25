import Foundation
import SwiftData

/// A row in the file explorer: either a folder or a board file.
///
/// Hierarchy is stored with `parentID` instead of a SwiftData relationship so folders can be
/// arbitrarily nested, filtered and duplicated without relationship bookkeeping. The board's actual
/// content lives on disk (see `BoardStore`), keyed by `itemID`. The property is deliberately not
/// named `id` because `PersistentModel` already provides `id` (`PersistentIdentifier`) for
/// `Identifiable`.
@Model
final class FileItem {
    @Attribute(.unique) var itemID: UUID
    var name: String
    var isFolder: Bool
    var parentID: UUID?
    var createdAt: Date
    var updatedAt: Date
    /// File name of the cached preview image inside the thumbnails directory.
    var thumbnailName: String?

    init(
        itemID: UUID = UUID(),
        name: String,
        isFolder: Bool,
        parentID: UUID? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        thumbnailName: String? = nil
    ) {
        self.itemID = itemID
        self.name = name
        self.isFolder = isFolder
        self.parentID = parentID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.thumbnailName = thumbnailName
    }
}
