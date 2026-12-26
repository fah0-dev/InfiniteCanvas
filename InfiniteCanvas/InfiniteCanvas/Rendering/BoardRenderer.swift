import CoreGraphics
import Foundation
import UIKit

struct RenderOptions {
    var isDark: Bool = false
    /// World-space area being painted; elements completely outside it are skipped.
    var visibleRect: CGRect?
    /// Screen points (or pixels) per world unit. Ink is simplified when it is painted small.
    var detail: CGFloat = 8
}

/// Draws board elements with Core Graphics. The same routines paint the live canvas, thumbnails,
/// PNG exports and PDF pages, so what you see on the board is exactly what gets exported.
enum BoardRenderer {
    // MARK: Scene drawing

    static func draw(elements: [BoardElement], in context: CGContext, options: RenderOptions) {
        var index = 0
        while index < elements.count {
            let element = elements[index]
            index += 1
            guard element.isHighlighterStroke else {
                if isVisible(element, options: options) {
                    draw(element: element, in: context, options: options)
                }
                continue
            }
            // Neighbouring passes of the same marker are painted together (see `drawHighlighter`).
            var passes = isVisible(element, options: options) ? [element] : []
            while index < elements.count, SceneChange.isSameMarker(elements[index], element) {
                if isVisible(elements[index], options: options) { passes.append(elements[index]) }
                index += 1
            }
            drawHighlighter(passes, in: context, options: options)
        }
    }

    /// Room for everything an element paints outside its frame: half its stroke and arrow heads.
    static func paintedBounds(of element: BoardElement) -> CGRect {
        let margin = element.kind == .arrow
            ? element.style.strokeWidth * 3 + 16
            : element.style.strokeWidth * 0.75 + 4
        return CanvasGeometry.boundingBox(of: element).insetBy(dx: -margin, dy: -margin)
    }

    private static func clippedLayerArea(_ worldArea: CGRect, options: RenderOptions) -> CGRect? {
        let rect = options.visibleRect.map { worldArea.intersection($0) } ?? worldArea
        guard !rect.isNull, !rect.isEmpty,
              rect.minX.isFinite, rect.minY.isFinite,
              rect.width.isFinite, rect.height.isFinite else {
            return nil
        }
        return rect
    }

    private static func isVisible(_ element: BoardElement, options: RenderOptions) -> Bool {
        guard let visible = options.visibleRect else { return true }
        return paintedBounds(of: element).intersects(visible)
    }

    private static func applyTransform(of element: BoardElement, to context: CGContext) {
        context.translateBy(x: element.frame.midX, y: element.frame.midY)
        if element.rotation != 0 {
            context.rotate(by: element.rotation)
        }
        context.translateBy(x: -element.frame.width / 2, y: -element.frame.height / 2)
    }

    /// Paints passes of one marker as a single sheet of translucent ink: they are drawn opaque into a
    /// layer and only the finished layer is blended, so going over the same spot again never builds up.
    /// Disjoint non-overlapping clusters are drawn separately so distant highlights never allocate a
    /// giant offscreen transparency buffer between them.
    private static func drawHighlighter(_ passes: [BoardElement], in context: CGContext, options: RenderOptions) {
        guard !passes.isEmpty else { return }
        for cluster in highlighterClusters(passes) {
            drawHighlighterCluster(cluster.passes, area: cluster.area, in: context, options: options)
        }
    }

    private static func highlighterClusters(_ passes: [BoardElement]) -> [(passes: [BoardElement], area: CGRect)] {
        var clusters: [(passes: [BoardElement], area: CGRect)] = []
        for pass in passes {
            let bounds = paintedBounds(of: pass)
            if let index = clusters.firstIndex(where: { $0.area.intersects(bounds) }) {
                clusters[index].passes.append(pass)
                clusters[index].area = clusters[index].area.union(bounds)
            } else {
                clusters.append(([pass], bounds))
            }
        }
        // Merge any two clusters bridged together by a later pass.
        var merged = true
        while merged && clusters.count > 1 {
            merged = false
            outer: for i in 0..<clusters.count {
                for j in (i + 1)..<clusters.count where clusters[i].area.intersects(clusters[j].area) {
                    clusters[i].passes.append(contentsOf: clusters[j].passes)
                    clusters[i].area = clusters[i].area.union(clusters[j].area)
                    clusters.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }
        return clusters
    }

    private static func drawHighlighterCluster(
        _ passes: [BoardElement],
        area: CGRect,
        in context: CGContext,
        options: RenderOptions
    ) {
        guard let first = passes.first,
              let layerArea = clippedLayerArea(area, options: options) else { return }
        let color = resolved(first.style.stroke, isDark: options.isDark).cgColor

        context.saveGState()
        // Marker ink multiplies into light paper and glows softly over dark paper.
        context.setBlendMode(options.isDark ? .screen : .multiply)
        context.setAlpha(CGFloat(first.style.opacity) * (options.isDark ? 0.35 : 0.55))
        context.beginTransparencyLayer(in: layerArea, auxiliaryInfo: nil)
        for pass in passes {
            context.saveGState()
            applyTransform(of: pass, to: context)
            let width = pass.style.strokeWidth
            if pass.points.count == 1 {
                let point = pass.points[0]
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(x: point.x - width / 2, y: point.y - width / 2, width: width, height: width))
            } else if pass.points.count > 1 {
                context.setStrokeColor(color)
                context.setLineWidth(width)
                // Flat ends, like a real marker tip.
                context.setLineCap(.butt)
                context.setLineJoin(.round)
                for part in StrokePathCache.shared.ink(for: pass, detail: options.detail).parts {
                    context.addPath(part.path)
                    context.strokePath()
                }
            }
            context.restoreGState()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    static func draw(element: BoardElement, in context: CGContext, options: RenderOptions) {
        if element.isHighlighterStroke {
            drawHighlighter([element], in: context, options: options)
            return
        }
        context.saveGState()
        context.setAlpha(CGFloat(element.style.opacity))
        // Blend translucent elements as a whole so their overlapping pieces do not show.
        let layerArea = element.style.opacity < 1 ? clippedLayerArea(paintedBounds(of: element), options: options) : nil
        if element.style.opacity < 1, layerArea == nil {
            context.restoreGState()
            return
        }
        if let layerArea {
            context.beginTransparencyLayer(in: layerArea, auxiliaryInfo: nil)
        }
        applyTransform(of: element, to: context)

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
        if layerArea != nil {
            context.endTransparencyLayer()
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

        context.setStrokeColor(color.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for part in StrokePathCache.shared.ink(for: element, detail: options.detail).parts {
            context.setLineWidth(max(element.style.strokeWidth * part.width, 0.4))
            context.addPath(part.path)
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
        let attributes = TextLayout.attributes(for: element.text, fontSize: element.style.fontSize, color: color)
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
            draw(elements: elements, in: context, options: RenderOptions(isDark: isDark, detail: effectiveScale))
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
            draw(elements: elements, in: context, options: RenderOptions(isDark: isDark, detail: zoom))
            context.restoreGState()
        }
    }
}
