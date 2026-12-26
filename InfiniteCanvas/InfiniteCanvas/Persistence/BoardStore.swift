import UIKit

/// FileManager-backed storage for board documents, thumbnails and imported images.
///
/// Everything lives in `Application Support/InfiniteCanvas/`:
/// - `Boards/<uuid>.board`   JSON `BoardDocument`
/// - `Thumbnails/<name>.png` cached previews referenced by `FileItem.thumbnailName`
/// - `Images/<uuid>`         imported image / PDF page assets referenced by element `imageID`
final class BoardStore: @unchecked Sendable {
    static let shared = BoardStore()

    private let root: URL
    private let boardsDirectory: URL
    private let thumbnailsDirectory: URL
    private let imagesDirectory: URL
    private let ioQueue = DispatchQueue(label: "com.infinitecanvas.boardstore.io", qos: .utility)

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        root = base.appendingPathComponent("InfiniteCanvas", isDirectory: true)
        boardsDirectory = root.appendingPathComponent("Boards", isDirectory: true)
        thumbnailsDirectory = root.appendingPathComponent("Thumbnails", isDirectory: true)
        imagesDirectory = root.appendingPathComponent("Images", isDirectory: true)
        for directory in [root, boardsDirectory, thumbnailsDirectory, imagesDirectory] {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    // MARK: Boards

    func documentURL(for id: UUID) -> URL {
        boardsDirectory.appendingPathComponent("\(id.uuidString).board")
    }

    func loadDocument(id: UUID) -> BoardDocument {
        let url = documentURL(for: id)
        guard let data = try? Data(contentsOf: url) else { return BoardDocument() }
        do {
            return try JSONDecoder().decode(BoardDocument.self, from: data)
        } catch {
            // Keep a copy of the unreadable file, otherwise the next save would overwrite it.
            let backup = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.copyItem(at: url, to: backup)
            return BoardDocument()
        }
    }

    /// Reads a board without blocking the interface. Waits for saves of the board still in progress.
    func openDocument(id: UUID) async -> BoardDocument {
        await withCheckedContinuation { continuation in
            ioQueue.async { continuation.resume(returning: self.loadDocument(id: id)) }
        }
    }

    /// Encodes and writes on the I/O queue so autosaves never stall drawing. Returns once written.
    func saveDocument(_ document: BoardDocument, id: UUID) async {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                self.write(document, id: id)
                continuation.resume()
            }
        }
    }

    private func write(_ document: BoardDocument, id: UUID) {
        guard let data = try? JSONEncoder().encode(document) else { return }
        try? data.write(to: documentURL(for: id), options: .atomic)
    }

    /// Synchronous variant used when the board is closing. Runs on the same serial queue as
    /// `saveDocument` so an earlier queued autosave can never land after the final state.
    func saveDocumentImmediately(_ document: BoardDocument, id: UUID) {
        ioQueue.sync { write(document, id: id) }
    }

    /// Returns once every save that was started has reached the disk.
    func finishSaving() {
        ioQueue.sync {}
    }

    func deleteDocument(id: UUID) {
        let url = documentURL(for: id)
        ioQueue.async {
            try? FileManager.default.removeItem(at: url)
            self.cleanupUnreferencedImagesOnQueue()
        }
    }

    func copyDocument(from sourceID: UUID, to destinationID: UUID) {
        let source = documentURL(for: sourceID)
        let destination = documentURL(for: destinationID)
        ioQueue.async {
            try? FileManager.default.copyItem(at: source, to: destination)
        }
    }

    // MARK: Thumbnails

    func saveThumbnail(_ image: UIImage, for id: UUID, previousName: String?) -> String? {
        let name = "\(id.uuidString)-\(Int(Date().timeIntervalSince1970)).png"
        let url = thumbnailsDirectory.appendingPathComponent(name)
        ThumbnailCache.shared.insert(image, for: name)
        if let previousName, previousName != name {
            ThumbnailCache.shared.remove(previousName)
        }
        let previousURL = (previousName != nil && previousName != name)
            ? thumbnailsDirectory.appendingPathComponent(previousName!)
            : nil
        ioQueue.async {
            if let data = image.pngData() {
                try? data.write(to: url, options: .atomic)
            }
            if let previousURL {
                try? FileManager.default.removeItem(at: previousURL)
            }
        }
        return name
    }

    func copyThumbnail(named sourceName: String?, for destinationID: UUID) -> String? {
        guard let sourceName, let image = thumbnailImage(named: sourceName) else { return nil }
        return saveThumbnail(image, for: destinationID, previousName: nil)
    }

    func thumbnailImage(named name: String) -> UIImage? {
        if let cached = ThumbnailCache.shared.image(for: name) {
            return cached
        }
        let url = thumbnailsDirectory.appendingPathComponent(name)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        ThumbnailCache.shared.insert(image, for: name)
        return image
    }

    func deleteThumbnail(named name: String?) {
        guard let name else { return }
        ThumbnailCache.shared.remove(name)
        let url = thumbnailsDirectory.appendingPathComponent(name)
        ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Images

    func imageURL(for id: UUID) -> URL {
        imagesDirectory.appendingPathComponent(id.uuidString)
    }

    func storeImage(_ image: UIImage) -> UUID? {
        let normalized = image.normalizedForStorage(maxDimension: 2048)
        let data: Data?
        if normalized.hasAlphaChannel {
            data = normalized.pngData()
        } else {
            data = normalized.jpegData(compressionQuality: 0.92)
        }
        guard let data else { return nil }
        let id = UUID()
        do {
            try data.write(to: imageURL(for: id), options: .atomic)
        } catch {
            return nil
        }
        ImageStore.shared.store(normalized, for: id)
        return id
    }

    /// Removes image files no longer referenced by any saved `.board` file (ignoring files created in
    /// the last minute so an image imported moments ago in an open board is never touched).
    private func cleanupUnreferencedImagesOnQueue() {
        let fm = FileManager.default
        guard let boardFiles = try? fm.contentsOfDirectory(at: boardsDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        var usedImages: Set<UUID> = []
        let decoder = JSONDecoder()
        for file in boardFiles where file.pathExtension == "board" {
            guard let data = try? Data(contentsOf: file),
                  let doc = try? decoder.decode(BoardDocument.self, from: data) else {
                return
            }
            for element in doc.elements {
                if let imageID = element.imageID { usedImages.insert(imageID) }
            }
        }

        let cutoff = Date().addingTimeInterval(-60)
        guard let imageFiles = try? fm.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        for url in imageFiles {
            guard let id = UUID(uuidString: url.lastPathComponent), !usedImages.contains(id) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture
            if modified < cutoff {
                ImageStore.shared.remove(id)
                try? fm.removeItem(at: url)
            }
        }
    }
}

final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 60
    }

    func image(for name: String) -> UIImage? {
        cache.object(forKey: name as NSString)
    }

    func insert(_ image: UIImage, for name: String) {
        cache.setObject(image, forKey: name as NSString)
    }

    func remove(_ name: String) {
        cache.removeObject(forKey: name as NSString)
    }
}
