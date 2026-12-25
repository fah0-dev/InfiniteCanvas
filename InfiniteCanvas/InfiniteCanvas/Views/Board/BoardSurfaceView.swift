import UIKit

struct LiveStroke {
    var points: [CGPoint]
    var style: ElementStyle
}

/// Paints the whole board with Core Graphics: paper, optional dot grid, every element through the
/// camera transform, the in-progress shape/finger stroke, marquee and the selection overlay.
/// It never handles touches; `CanvasHostView` owns all gestures and feeds this view transient state.
final class BoardSurfaceView: UIView {
    var engine: CanvasEngine? {
        didSet { setNeedsDisplay() }
    }

    var draftElement: BoardElement? {
        didSet { setNeedsDisplay() }
    }

    var liveStroke: LiveStroke? {
        didSet { setNeedsDisplay() }
    }

    var marqueeWorld: CGRect? {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let engine else { return }
        let isDark = traitCollection.userInterfaceStyle == .dark
        let camera = engine.camera

        Theme.canvasColor(isDark: isDark).setFill()
        context.fill(bounds)

        if engine.gridEnabled {
            drawGrid(in: context, camera: camera, isDark: isDark)
        }

        context.saveGState()
        camera.apply(to: context)
        BoardRenderer.draw(elements: engine.elements, in: context, options: RenderOptions(isDark: isDark))
        if let draftElement {
            BoardRenderer.draw(element: draftElement, in: context, options: RenderOptions(isDark: isDark))
        }
        if let liveStroke {
            drawLiveStroke(liveStroke, in: context, isDark: isDark)
        }
        context.restoreGState()

        if let marqueeWorld {
            drawMarquee(camera.screenRect(for: marqueeWorld), in: context, isDark: isDark)
        }
        drawSelection(in: context, engine: engine, camera: camera, isDark: isDark)
    }

    // MARK: Grid

    private func drawGrid(in context: CGContext, camera: Camera, isDark: Bool) {
        var spacing = CanvasGeometry.gridSpacing
        while spacing * camera.zoom < 18 {
            spacing *= 2
        }
        let screenSpacing = spacing * camera.zoom
        let radius: CGFloat = 1.15
        let offsetX = -camera.origin.x * camera.zoom
        let offsetY = -camera.origin.y * camera.zoom
        let startX = offsetX - floor(offsetX / screenSpacing) * screenSpacing
        let startY = offsetY - floor(offsetY / screenSpacing) * screenSpacing

        let path = CGMutablePath()
        var x = startX
        while x <= bounds.width + screenSpacing {
            var y = startY
            while y <= bounds.height + screenSpacing {
                path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                y += screenSpacing
            }
            x += screenSpacing
        }
        context.setFillColor(Theme.gridDotColor(isDark: isDark).cgColor)
        context.addPath(path)
        context.fillPath()
    }

    // MARK: Transient drawing

    private func drawLiveStroke(_ stroke: LiveStroke, in context: CGContext, isDark: Bool) {
        let points = stroke.points
        guard let first = points.first else { return }
        let color = stroke.style.stroke.adapted(forDarkMode: isDark).uiColor

        if stroke.style.isHighlighter {
            guard points.count > 1 else { return }
            let path = CGMutablePath()
            path.move(to: first)
            for point in points.dropFirst() {
                path.addLine(to: point)
            }
            context.saveGState()
            context.setBlendMode(isDark ? .screen : .multiply)
            context.setAlpha(0.55)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(stroke.style.strokeWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(path)
            context.strokePath()
            context.restoreGState()
            return
        }

        context.setFillColor(color.cgColor)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(stroke.style.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        if points.count == 1 {
            let radius = stroke.style.strokeWidth / 2
            context.fillEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
            return
        }

        context.beginPath()
        context.move(to: first)
        var previous = first
        for index in 1..<points.count {
            let current = points[index]
            let mid = CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)
            context.addQuadCurve(to: mid, control: previous)
            previous = current
        }
        context.addLine(to: previous)
        context.strokePath()
    }

    private func drawMarquee(_ rect: CGRect, in context: CGContext, isDark: Bool) {
        let color = Theme.selectionColor(isDark: isDark)
        context.saveGState()
        context.setFillColor(color.withAlphaComponent(0.12).cgColor)
        context.fill(rect)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1.5)
        context.stroke(rect)
        context.restoreGState()
    }

    // MARK: Selection overlay

    private func drawSelection(in context: CGContext, engine: CanvasEngine, camera: Camera, isDark: Bool) {
        let selected = engine.selectedElements
        guard !selected.isEmpty else { return }
        let color = Theme.selectionColor(isDark: isDark)
        context.saveGState()

        let single = selected.count == 1 ? selected.first : nil

        // Outline of each selected element in screen space (constant stroke width at any zoom).
        context.setStrokeColor(color.withAlphaComponent(single == nil ? 0.45 : 0.9).cgColor)
        context.setLineWidth(single == nil ? 1 : 1.5)
        for element in selected {
            let corners = CanvasGeometry.corners(of: element).map { camera.screenPoint(for: $0) }
            guard let first = corners.first else { continue }
            context.beginPath()
            context.move(to: first)
            for point in corners.dropFirst() {
                context.addLine(to: point)
            }
            context.closePath()
            context.strokePath()
        }

        // Axis-aligned group box for multi-selection.
        if selected.count > 1, let box = CanvasGeometry.boundingBox(of: selected) {
            context.setStrokeColor(color.withAlphaComponent(0.7).cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [5, 4])
            context.stroke(camera.screenRect(for: box))
            context.setLineDash(phase: 0, lengths: [])
        }

        guard let handles = CanvasGeometry.handlePositions(for: selected, camera: camera) else {
            context.restoreGState()
            return
        }

        if let rotate = handles.rotate {
            let anchor: CGPoint?
            if let element = single {
                let size = element.frame.size
                anchor = camera.screenPoint(
                    for: CanvasGeometry.worldPoint(fromLocal: CGPoint(x: size.width / 2, y: 0), in: element)
                )
            } else if let box = CanvasGeometry.boundingBox(of: selected) {
                anchor = camera.screenPoint(for: CGPoint(x: box.midX, y: box.minY))
            } else {
                anchor = nil
            }
            if let anchor {
                context.setStrokeColor(color.withAlphaComponent(0.6).cgColor)
                context.setLineWidth(1)
                context.beginPath()
                context.move(to: anchor)
                context.addLine(to: rotate)
                context.strokePath()
            }
            drawRotateHandle(at: rotate, color: color, in: context)
        }

        if let single, single.supportsCornerResize {
            for (_, point) in handles.corners {
                drawCornerHandle(at: point, color: color, in: context)
            }
        }

        context.restoreGState()
    }

    private func drawCornerHandle(at point: CGPoint, color: UIColor, in context: CGContext) {
        let size: CGFloat = 9
        let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
        let path = CGPath(roundedRect: rect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
        context.setFillColor(UIColor.white.cgColor)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1.5)
        context.addPath(path)
        context.strokePath()
    }

    private func drawRotateHandle(at point: CGPoint, color: UIColor, in context: CGContext) {
        let radius: CGFloat = 7
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(UIColor.white.cgColor)
        context.fillEllipse(in: rect)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(1.5)
        context.strokeEllipse(in: rect)
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: rect.insetBy(dx: radius * 0.55, dy: radius * 0.55))
    }
}
