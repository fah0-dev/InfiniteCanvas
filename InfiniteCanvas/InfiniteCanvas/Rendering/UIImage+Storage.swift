import UIKit

extension UIImage {
    var hasAlphaChannel: Bool {
        guard let alpha = cgImage?.alphaInfo else { return false }
        switch alpha {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            return true
        default:
            return false
        }
    }

    /// Bakes orientation into pixels and shrinks oversized imports before they are stored on disk.
    func normalizedForStorage(maxDimension: CGFloat) -> UIImage {
        let pixelWidth = size.width * scale
        let pixelHeight = size.height * scale
        let largest = max(pixelWidth, pixelHeight, 1)
        let targetScale = largest > maxDimension ? maxDimension / largest : 1
        let targetSize = CGSize(
            width: max(floor(pixelWidth * targetScale), 1),
            height: max(floor(pixelHeight * targetScale), 1)
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !hasAlphaChannel
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
