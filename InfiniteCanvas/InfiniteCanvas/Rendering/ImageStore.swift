import UIKit

/// In-memory cache for board images so Core Graphics drawing never hits the disk per frame.
final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()

    private let cache = NSCache<NSString, UIImage>()

    private init() {
        // Decoded images are large; keep about a screenful of them and reload the rest from disk.
        cache.totalCostLimit = 192 * 1024 * 1024
    }

    func image(for id: UUID) -> UIImage? {
        let key = id.uuidString as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let url = BoardStore.shared.imageURL(for: id)
        guard let file = UIImage(contentsOfFile: url.path) else { return nil }
        // Decode once now instead of again on every repaint.
        let image = file.preparingForDisplay() ?? file
        store(image, for: id)
        return image
    }

    func store(_ image: UIImage, for id: UUID) {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        cache.setObject(image, forKey: id.uuidString as NSString, cost: Int(pixels) * 4)
    }

    func remove(_ id: UUID) {
        cache.removeObject(forKey: id.uuidString as NSString)
    }
}
