import CoreGraphics
import UIKit

enum PDFImport {
    /// Rasterizes the first page of a PDF document so it can be placed on the board as an image.
    static func firstPageImage(from data: Data, maxDimension: CGFloat = 2048) -> UIImage? {
        guard
            let provider = CGDataProvider(data: data as CFData),
            let document = CGPDFDocument(provider),
            let page = document.page(at: 1)
        else { return nil }

        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }

        let isSideways = page.rotationAngle % 180 != 0
        let pageSize = isSideways ? CGSize(width: box.height, height: box.width) : box.size
        let longestSide = max(pageSize.width, pageSize.height)
        let scale = min(maxDimension / longestSide, 4)
        let size = CGSize(width: ceil(pageSize.width * scale), height: ceil(pageSize.height * scale))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            context.saveGState()
            // PDF pages use a bottom-left origin, and getDrawingTransform never scales a page up.
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: scale, y: -scale)
            let transform = page.getDrawingTransform(
                .mediaBox,
                rect: CGRect(origin: .zero, size: pageSize),
                rotate: 0,
                preserveAspectRatio: true
            )
            context.concatenate(transform)
            context.drawPDFPage(page)
            context.restoreGState()
        }
    }
}
