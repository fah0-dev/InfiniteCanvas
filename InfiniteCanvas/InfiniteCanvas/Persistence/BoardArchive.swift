import Foundation
import UIKit

/// Self-contained portable board archive (`.icboard`) bundling a board's title, vector elements,
/// paper style and embedded image files so boards can be backed up or shared for editing on another iPad.
struct BoardArchive: Codable {
    static let fileExtension = "icboard"

    var formatVersion: Int = 1
    var title: String
    var document: BoardDocument
    /// Raw image file bytes keyed by `UUID.uuidString`.
    var images: [String: Data]

    static func pack(title: String, document: BoardDocument) -> Data? {
        var embeddedImages: [String: Data] = [:]
        let imageIDs = Set(document.elements.compactMap(\.imageID))
        for id in imageIDs {
            let url = BoardStore.shared.imageURL(for: id)
            if let data = try? Data(contentsOf: url) {
                embeddedImages[id.uuidString] = data
            }
        }
        let archive = BoardArchive(title: title, document: document, images: embeddedImages)
        return try? JSONEncoder().encode(archive)
    }

    /// Unpacks an `.icboard` archive, writes its images into `BoardStore` with fresh UUIDs (preventing
    /// collisions if imported multiple times) and returns the ready-to-save title and `BoardDocument`.
    static func unpack(data: Data) -> (title: String, document: BoardDocument)? {
        guard let archive = try? JSONDecoder().decode(BoardArchive.self, from: data) else {
            return nil
        }
        var remappedImages: [UUID: UUID] = [:]
        for (key, bytes) in archive.images {
            guard let oldID = UUID(uuidString: key),
                  let image = UIImage(data: bytes),
                  let newID = BoardStore.shared.storeImage(image) else { continue }
            remappedImages[oldID] = newID
        }
        var document = archive.document
        for index in document.elements.indices {
            if let oldImageID = document.elements[index].imageID,
               let newImageID = remappedImages[oldImageID] {
                document.elements[index].imageID = newImageID
            }
        }
        let cleanTitle = archive.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleanTitle.isEmpty ? "Imported Board" : cleanTitle, document)
    }
}
