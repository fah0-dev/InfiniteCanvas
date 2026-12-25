import CoreGraphics
import Foundation
import UIKit

struct RenderOptions {
    var isDark: Bool = false
}

/// Draws board elements with Core Graphics. The same routines paint the live canvas, thumbnails,
/// PNG exports and PDF pages, so what you see on the board is exactly what gets exported.
enum BoardRenderer {
    // MARK: Scene drawing

    static func draw(elements: [BoardElement], in context: CGContext, options: RenderOptions) {
        for element in elements {
            draw(element: element, in: context, options: options)
        }
    }

    static func draw(element: BoardElement, in context: CGContext, options: RenderOptions) {
        context.saveGState()
        context.translateBy(x: element.frame.midX, y: element.frame.midY)
        if element.rotation != 0 {
            context.rotate(by: element.rotation)
        }
        context.translateBy(x: -element.frame.width / 2, y: -element.frame.height / 2)
        context.setAlpha(CGFloat(element.style.opacity))

        switch element.kind {
        case .stroke:
            drawStroke(element, in: context, options: options)
        case .rectangle, .ellipse, .triangle, .diamond:
            drawShape(element, in: context, options: options)
        case .line, .arrow:
            drawLine(element, in: context, options: options)
        case .text:
            drawText(element, in: context, options: options)
        case .image:
            drawImage(element, in: context)
        }
        context.restoreGState()
    }

    private static func resolved(_ color: RGBAColor, isDark: Bool) -> UIColor {
        color.adapted(forDarkMode: isDark).uiColor
    }

    private static func drawStroke(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let points = element.points
        guard !points.isEmpty else { return }
        let color = resolved(element.style.stroke, isDark: options.isDark)

        if points.count == 1 {
            let radius = max(element.style.strokeWidth * points[0].pressure / 2, 0.5)
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(
                x: points[0].x - radius,
                y: points[0].y - radius,
                width: radius * 2,
                height: radius * 2
            ))
            return
        }

        if element.style.isHighlighter {
            let path = CGMutablePath()
            path.move(to: points[0].point)
            for point in points.dropFirst() {
                path.addLine(to: point.point)
            }
            context.saveGState()
            // Marker ink multiplies into light paper and glows over dark paper.
            context.setBlendMode(options.isDark ? .screen : .multiply)
            context.setAlpha(CGFloat(element.style.opacity) * 0.55)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(element.style.strokeWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(path)
            context.strokePath()
            context.restoreGState()
            return
        }

        context.setStrokeColor(color.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // Group segments by pressure level so a long pencil stroke becomes a few stroke calls.
        var paths: [Int: CGMutablePath] = [:]
        for index in 1..<points.count {
            let a = points[index - 1]
            let b = points[index]
            let pressure = (a.pressure + b.pressure) / 2
            let level = max(Int((pressure * 4).rounded()), 1)
            let path = paths[level] ?? CGMutablePath()
            path.move(to: a.point)
            path.addLine(to: b.point)
            paths[level] = path
        }
        for (level, path) in paths {
            context.setLineWidth(max(element.style.strokeWidth * CGFloat(level) / 4, 0.4))
            context.addPath(path)
            context.strokePath()
        }
    }

    private static func shapePath(for element: BoardElement) -> CGPath {
        let rect = CGRect(origin: .zero, size: element.frame.size)
        switch element.kind {
        case .rectangle:
            return CGPath(rect: rect, transform: nil)
        case .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .triangle:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        case .diamond:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.closeSubpath()
            return path
        default:
            return CGPath(rect: rect, transform: nil)
        }
    }

    private static func drawShape(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        let path = shapePath(for: element)
        if let fill = element.style.fill {
            context.setFillColor(resolved(fill, isDark: options.isDark).cgColor)
            context.addPath(path)
            context.fillPath()
        }
        context.setStrokeColor(resolved(element.style.stroke, isDark: options.isDark).cgColor)
        context.setLineWidth(element.style.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path)
        context.strokePath()
    }

    private static func drawLine(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        guard element.points.count >= 2 else { return }
        let start = element.points[0].point
        let end = element.points[1].point
        context.setStrokeColor(resolved(element.style.stroke, isDark: options.isDark).cgColor)
        context.setLineWidth(element.style.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()

        guard element.kind == .arrow else { return }
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 1 else { return }
        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLength = min(length * 0.4, 12 + element.style.strokeWidth * 2.5)
        let spread: CGFloat = 0.48
        context.beginPath()
        for offset in [-spread, spread] {
            let wing = CGPoint(
                x: end.x - headLength * cos(angle + offset),
                y: end.y - headLength * sin(angle + offset)
            )
            context.move(to: end)
            context.addLine(to: wing)
        }
        context.strokePath()
    }

    private static func drawText(_ element: BoardElement, in context: CGContext, options: RenderOptions) {
        guard !element.text.isEmpty else { return }
        let color = resolved(element.style.stroke, isDark: options.isDark)
        let attributes = TextLayout.attributes(fontSize: element.style.fontSize, color: color)
        let string = NSAttributedString(string: element.text, attributes: attributes)
        UIGraphicsPushContext(context)
        string.draw(
            with: CGRect(origin: .zero, size: element.frame.size),
            options: TextLayout.drawingOptions,
            context: nil
        )
        UIGraphicsPopContext()
    }

    private static func drawImage(_ element: BoardElement, in context: CGContext) {
        let box = CGRect(origin: .zero, size: element.frame.size)
        guard let imageID = element.imageID, let image = ImageStore.shared.image(for: imageID) else {
            context.setStrokeColor(UIColor.systemGray.cgColor)
            context.setLineWidth(2)
            context.setLineDash(phase: 0, lengths: [6, 6])
            context.stroke(box)
            return
        }
        UIGraphicsPushContext(context)
        image.draw(in: box)
        UIGraphicsPopContext()
    }

    // MARK: Export

    static func contentBounds(for elements: [BoardElement], padding: CGFloat = 48) -> CGRect {
        let base = CanvasGeometry.boundingBox(of: elements) ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        return base.insetBy(dx: -padding, dy: -padding)
    }

    static func renderImage(elements: [BoardElement], scale: CGFloat = 2, isDark: Bool) -> UIImage {
        let area = contentBounds(for: elements)
        let longestSide = max(area.width, area.height, 1)
        let maxPixel: CGFloat = 8192
        let effectiveScale = max(min(scale, maxPixel / longestSide), 0.05)

        let format = UIGraphicsImageRendererFormat()
        format.scale = effectiveScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: area.size, format: format)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            Theme.canvasColor(isDark: isDark).setFill()
            context.fill(CGRect(origin: .zero, size: area.size))
            context.saveGState()
            context.translateBy(x: -area.minX, y: -area.minY)
            draw(elements: elements, in: context, options: RenderOptions(isDark: isDark))
            context.restoreGState()
        }
    }

    static func pdfData(elements: [BoardElement], isDark: Bool) -> Data {
        let area = contentBounds(for: elements)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextCreator as String: "Infinite Canvas",
            kCGPDFContextTitle as String: "Infinite Canvas Board",
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: area.size), format: format)
        return renderer.pdfData { pdfContext in
            pdfContext.beginPage()
            let context = pdfContext.cgContext
            Theme.canvasColor(isDark: isDark).setFill()
            context.fill(CGRect(origin: .zero, size: area.size))
            context.saveGState()
            context.translateBy(x: -area.minX, y: -area.minY)
            draw(elements: elements, in: context, options: RenderOptions(isDark: isDark))
            context.restoreGState()
        }
    }

    static func thumbnail(elements: [BoardElement], size: CGSize = CGSize(width: 640, height: 480), isDark: Bool) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { rendererContext in
            let context = rendererContext.cgContext
            Theme.canvasColor(isDark: isDark).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            guard let content = CanvasGeometry.boundingBox(of: elements) else { return }
            let padding: CGFloat = 36
            let available = CGSize(width: size.width - padding * 2, height: size.height - padding * 2)
            let fit = min(available.width / max(content.width, 1), available.height / max(content.height, 1))
            let zoom = min(fit, 2)
            context.saveGState()
            context.translateBy(
                x: padding + (available.width - content.width * zoom) / 2,
                y: padding + (available.height - content.height * zoom) / 2
            )
            context.scaleBy(x: zoom, y: zoom)
            context.translateBy(x: -content.minX, y: -content.minY)
            draw(elements: elements, in: context, options: RenderOptions(isDark: isDark))
            context.restoreGState()
        }
    }
}
