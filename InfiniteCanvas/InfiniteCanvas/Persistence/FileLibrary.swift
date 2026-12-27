import Foundation
import SwiftData
import UIKit

/// SwiftData operations for the file explorer: create, template, import/export, rename, duplicate,
/// move and delete folders and boards, keeping the on-disk board files and search index in sync.
@MainActor
struct FileLibrary {
    let context: ModelContext

    private func allItems() -> [FileItem] {
        (try? context.fetch(FetchDescriptor<FileItem>())) ?? []
    }

    func children(of parentID: UUID?) -> [FileItem] {
        allItems()
            .filter { $0.parentID == parentID }
            .sorted { lhs, rhs in
                if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    func folders() -> [FileItem] {
        allItems()
            .filter { $0.isFolder }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func uniqueName(base: String, parentID: UUID?) -> String {
        let siblings = allItems().filter { $0.parentID == parentID }
        let existing = Set(siblings.map { $0.name.lowercased() })
        if !existing.contains(base.lowercased()) { return base }
        var index = 2
        while true {
            let candidate = "\(base) \(index)"
            if !existing.contains(candidate.lowercased()) { return candidate }
            index += 1
        }
    }

    @discardableResult
    func createBoard(named name: String? = nil, in parentID: UUID?) -> FileItem {
        let title = uniqueName(base: name ?? "Untitled Board", parentID: parentID)
        let item = FileItem(name: title, isFolder: false, parentID: parentID)
        context.insert(item)
        save()
        return item
    }

    @discardableResult
    func createBoard(fromTemplate template: BoardTemplateKind, in parentID: UUID?, isDark: Bool) -> FileItem? {
        let title = uniqueName(base: template.defaultBoardName, parentID: parentID)
        let item = FileItem(name: title, isFolder: false, parentID: parentID)
        let elements = template.buildElements()
        let document = BoardDocument(elements: elements, initialized: false)
        guard BoardStore.shared.saveDocumentImmediately(document, id: item.itemID) else { return nil }
        let preview = BoardRenderer.thumbnail(elements: elements, isDark: isDark)
        item.thumbnailName = BoardStore.shared.saveThumbnail(preview, for: item.itemID, previousName: nil)
        SearchIndexStore.shared.updateIndex(for: item.itemID, elements: elements, recognizeHandwriting: false)
        context.insert(item)
        save()
        return item
    }

    @discardableResult
    func importBoardArchive(from data: Data, in parentID: UUID?, isDark: Bool) -> FileItem? {
        guard let unpacked = BoardArchive.unpack(data: data) else { return nil }
        let title = uniqueName(base: unpacked.title, parentID: parentID)
        let item = FileItem(name: title, isFolder: false, parentID: parentID)
        guard BoardStore.shared.saveDocumentImmediately(unpacked.document, id: item.itemID) else { return nil }
        if !unpacked.document.elements.isEmpty {
            let preview = BoardRenderer.thumbnail(elements: unpacked.document.elements, isDark: isDark)
            item.thumbnailName = BoardStore.shared.saveThumbnail(preview, for: item.itemID, previousName: nil)
            SearchIndexStore.shared.updateIndex(for: item.itemID, elements: unpacked.document.elements)
        }
        context.insert(item)
        save()
        return item
    }

    @discardableResult
    func createFolder(named name: String? = nil, in parentID: UUID?) -> FileItem {
        let title = uniqueName(base: name ?? "New Folder", parentID: parentID)
        let item = FileItem(name: title, isFolder: true, parentID: parentID)
        context.insert(item)
        save()
        return item
    }

    func rename(_ item: FileItem, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        item.name = trimmed
        item.updatedAt = .now
        save()
    }

    func touch(_ item: FileItem) {
        item.updatedAt = .now
        save()
    }

    func duplicate(_ item: FileItem) {
        duplicateRecursively(item, parentID: item.parentID)
        save()
    }

    @discardableResult
    private func duplicateRecursively(_ item: FileItem, parentID: UUID?) -> FileItem {
        let newName = uniqueName(base: "\(item.name) Copy", parentID: parentID)
        let copy = FileItem(name: newName, isFolder: item.isFolder, parentID: parentID)
        context.insert(copy)
        if item.isFolder {
            for child in allItems().filter({ $0.parentID == item.itemID }) {
                duplicateRecursively(child, parentID: copy.itemID)
            }
        } else {
            BoardStore.shared.copyDocument(from: item.itemID, to: copy.itemID)
            copy.thumbnailName = BoardStore.shared.copyThumbnail(named: item.thumbnailName, for: copy.itemID)
        }
        return copy
    }

    // MARK: Move

    func canMove(_ item: FileItem, into destinationParentID: UUID?) -> Bool {
        guard destinationParentID != item.parentID else { return false }
        guard item.isFolder else { return true }
        if destinationParentID == item.itemID { return false }
        let items = allItems()
        let parents = Dictionary(uniqueKeysWithValues: items.map { ($0.itemID, $0.parentID) })
        var cursor = destinationParentID
        while let current = cursor {
            if current == item.itemID { return false }
            cursor = parents[current] ?? nil
        }
        return true
    }

    func move(_ item: FileItem, into destinationParentID: UUID?) {
        guard canMove(item, into: destinationParentID) else { return }
        item.parentID = destinationParentID
        item.name = uniqueName(base: item.name, parentID: destinationParentID)
        item.updatedAt = .now
        save()
    }

    func descendantFolderIDs(of id: UUID) -> Set<UUID> {
        let items = allItems()
        var result: Set<UUID> = []
        var queue: [UUID] = [id]
        while let current = queue.popLast() {
            let children = items.filter { $0.parentID == current && $0.isFolder }
            for child in children {
                result.insert(child.itemID)
                queue.append(child.itemID)
            }
        }
        return result
    }

    func path(of parentID: UUID?) -> [FileItem] {
        let items = allItems()
        let lookup = Dictionary(uniqueKeysWithValues: items.map { ($0.itemID, $0) })
        var chain: [FileItem] = []
        var cursor = parentID
        while let current = cursor, let item = lookup[current] {
            chain.insert(item, at: 0)
            cursor = item.parentID
        }
        return chain
    }

    // MARK: Delete

    func delete(_ item: FileItem) {
        if item.isFolder {
            let children = allItems().filter { $0.parentID == item.itemID }
            for child in children {
                delete(child)
            }
        } else {
            BoardStore.shared.deleteDocument(id: item.itemID)
            BoardStore.shared.deleteThumbnail(named: item.thumbnailName)
            SearchIndexStore.shared.remove(boardID: item.itemID)
        }
        context.delete(item)
        save()
    }

    func save() {
        try? context.save()
    }
}
