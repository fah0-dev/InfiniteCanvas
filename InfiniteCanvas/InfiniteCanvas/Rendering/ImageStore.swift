import UIKit

/// In-memory cache for board images so Core Graphics drawing never hits the disk per frame.
final class ImageStore {
    static let shared = ImageStore()

    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 80
    }

    func image(for id: UUID) -> UIImage? {
        let key = id.uuidString as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let url = BoardStore.shared.imageURL(for: id)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    func store(_ image: UIImage, for id: UUID) {
        cache.setObject(image, forKey: id.uuidString as NSString)
    }

    func remove(_ id: UUID) {
        cache.removeObject(forKey: id.uuidString as NSString)
    }
}
