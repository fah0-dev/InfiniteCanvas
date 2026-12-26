import UIKit

/// FileManager-backed storage for board documents, thumbnails and imported images.
///
/// Everything lives in `Application Support/InfiniteCanvas/`:
/// - `Boards/<uuid>.board`  JSON `BoardDocument`
/// - `Thumbnails/<name>.png` cached previews referenced by `FileItem.thumbnailName`
/// - `Images/<uuid>`        imported image / PDF page assets referenced by element `imageID`
final class BoardStore {
    static let shared = BoardStore()

    private let fileManager = FileManager.default
    private let root: URL
    private let boardsDirectory: URL
    private let thumbnailsDirectory: URL
    private let imagesDirectory: URL
    private let ioQueue = DispatchQueue(label: "com.infinitecanvas.boardstore.io", qos: .utility)

    private init() {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        root = base.appendingPathComponent("InfiniteCanvas", isDirectory: true)
        boardsDirectory = root.appendingPathComponent("Boards", isDirectory: true)
        thumbnailsDirectory = root.appendingPathComponent("Thumbnails", isDirectory: true)
        imagesDirectory = root.appendingPathComponent("Images", isDirectory: true)
        for directory in [root, boardsDirectory, thumbnailsDirectory, imagesDirectory] {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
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
            try? fileManager.copyItem(at: url, to: backup)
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
        guard let data = image.pngData() else { return nil }
        let name = "\(id.uuidString)-\(Int(Date().timeIntervalSince1970)).png"
        let url = thumbnailsDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        if let previousName, previousName != name {
            ThumbnailCache.shared.remove(previousName)
            let previousURL = thumbnailsDirectory.appendingPathComponent(previousName)
            ioQueue.async {
                try? FileManager.default.removeItem(at: previousURL)
            }
        }
        ThumbnailCache.shared.insert(image, for: name)
        return name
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
}

final class ThumbnailCache {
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
