import UIKit

/// The highlighter, wide pen or finger stroke being drawn right now, in world coordinates.
struct LiveStroke {
    let id = UUID()
    var samples: [(point: CGPoint, pressure: CGFloat)]
    var style: ElementStyle

    init(samples: [(point: CGPoint, pressure: CGFloat)], style: ElementStyle) {
        self.samples = samples
        self.style = style
    }

    init(points: [CGPoint], style: ElementStyle) {
        self.samples = points.map { (point: $0, pressure: 1) }
        self.style = style
    }

    /// The element this stroke becomes when it ends; the surface paints exactly this while drawing.
    var element: BoardElement? {
        var element = CanvasGeometry.strokeElement(worldPoints: samples, style: style)
        element?.id = id
        return element
    }
}

/// Paints the board with Core Graphics: paper, optional dot grid, every element through the camera
/// transform and the in-progress shape or finger stroke.
///
/// Painting is the most expensive thing the app does, so this view does as little of it as possible:
/// - `sync()` compares the board with what is already painted and repaints only what changed.
/// - While panning and zooming a full board, the finished picture is moved and scaled by the GPU and
///   repainted a few times a second, then once more, sharp, when the movement stops.
///
/// It never handles touches; `CanvasHostView` owns all gestures and feeds this view transient state.
final class BoardSurfaceView: UIView {
    /// The state of the board that is painted, or about to be.
    private struct Scene {
        var elements: [BoardElement]
        var camera: Camera
        var gridEnabled: Bool
        var isDark: Bool
        var size: CGSize
    }

    var engine: CanvasEngine?
    private var scene: Scene?

    /// A repaint that takes longer than this is too slow to do for every frame of a gesture.
    private static let frameBudget: CFTimeInterval = 0.010
    private var fullPaintDuration: CFTimeInterval = 0
    private var lastFullPaint: CFTimeInterval = 0
    private var settleTimer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        isUserInteractionEnabled = false
        contentMode = .redraw
        // Every color in the app is sRGB; the default on wide-color iPads takes twice the memory.
        layer.contentsFormat = .RGBA8Uint
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        settleTimer?.invalidate()
    }

    // MARK: Following the board

    /// Brings the picture up to date with the engine. Cheap when nothing changed, so call it freely.
    func sync() {
        guard let engine, bounds.width > 0, bounds.height > 0 else { return }
        let isDark = traitCollection.userInterfaceStyle == .dark
        guard let painted = scene, painted.isDark == isDark, painted.gridEnabled == engine.gridEnabled,
              painted.size == bounds.size else {
            repaintAll()
            return
        }

        switch SceneChange.between(painted.elements, engine.elements) {
        case .nothing:
            break
        case .areas(let areas):
            scene?.elements = engine.elements
            areas.forEach(repaint)
        case .everything:
            repaintAll()
            return
        }

        guard painted.camera != engine.camera else {
            if !transform.isIdentity { transform = .identity }
            return
        }
        let now = CACurrentMediaTime()
        if fullPaintDuration < Self.frameBudget || now - lastFullPaint > max(fullPaintDuration * 5, 0.15) {
            repaintAll()
        } else {
            showPicture(from: painted.camera, at: engine.camera)
            settleTimer?.invalidate()
            let timer = Timer(timeInterval: 0.08, repeats: false) { [weak self] _ in self?.settle() }
            RunLoop.main.add(timer, forMode: .common)
            settleTimer = timer
        }
    }

    /// Makes sure the picture is painted for the current camera and not just moved into place.
    private func settle() {
        guard let engine, let scene, scene.camera != engine.camera else { return }
        repaintAll()
    }

    private func repaintAll() {
        guard let engine else { return }
        settleTimer?.invalidate()
        settleTimer = nil
        scene = Scene(
            elements: engine.elements,
            camera: engine.camera,
            gridEnabled: engine.gridEnabled,
            isDark: traitCollection.userInterfaceStyle == .dark,
            size: bounds.size
        )
        if !transform.isIdentity { transform = .identity }
        setNeedsDisplay()
    }

    private func repaint(_ world: CGRect) {
        guard let scene else { return }
        let area = scene.camera.screenRect(for: world).insetBy(dx: -2, dy: -2)
        if area.intersects(bounds) { setNeedsDisplay(area.intersection(bounds).integral) }
    }

    /// Moves and scales the picture painted for one camera to where another camera shows it.
    private func showPicture(from old: Camera, at new: Camera) {
        let scale = new.zoom / old.zoom
        let shift = CGPoint(x: (old.origin.x - new.origin.x) * new.zoom, y: (old.origin.y - new.origin.y) * new.zoom)
        // View transforms work around the center of the view.
        let middle = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: shift.x + middle.x * (scale - 1),
            ty: shift.y + middle.y * (scale - 1)
        )
    }

    // MARK: Things being drawn

    var draftElement: BoardElement? {
        didSet {
            if oldValue == nil { settle() }
            for element in [oldValue, draftElement].compactMap({ $0 }) {
                repaint(BoardRenderer.paintedBounds(of: element))
            }
        }
    }

    private(set) var liveStroke: LiveStroke?

    func beginLiveStroke(_ stroke: LiveStroke) {
        settle()
        liveStroke = stroke
        repaintLiveStroke()
    }

    /// Extends the live stroke and repaints only the part that changed, which keeps drawing fluid on
    /// boards with a lot of content.
    func extendLiveStroke(with samples: [(point: CGPoint, pressure: CGFloat)]) {
        guard var stroke = liveStroke, let engine else { return }
        let minimumStep = 0.7 / engine.camera.zoom
        var added = 0
        for sample in samples {
            if let last = stroke.samples.last?.point,
               hypot(sample.point.x - last.x, sample.point.y - last.y) < minimumStep { continue }
            stroke.samples.append(sample)
            added += 1
        }
        guard added > 0 else { return }
        liveStroke = stroke

        // The curve and flat end next to the new points move too.
        let changed = stroke.samples.suffix(added + 3).map(\.point)
        guard let first = changed.first else { return }
        let margin = stroke.style.strokeWidth + 4 / engine.camera.zoom
        let area = changed.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
        repaint(area.insetBy(dx: -margin, dy: -margin))
    }

    func extendLiveStroke(with points: [CGPoint]) {
        extendLiveStroke(with: points.map { (point: $0, pressure: 1) })
    }

    func endLiveStroke() -> LiveStroke? {
        repaintLiveStroke()
        defer { liveStroke = nil }
        return liveStroke
    }

    private func repaintLiveStroke() {
        guard let element = liveStroke?.element else { return }
        repaint(BoardRenderer.paintedBounds(of: element))
    }

    // MARK: Painting

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let scene else { return }
        let began = CACurrentMediaTime()
        let camera = scene.camera

        Theme.canvasColor(isDark: scene.isDark).setFill()
        context.fill(rect)

        if scene.gridEnabled {
            drawGrid(in: context, rect: rect, camera: camera, isDark: scene.isDark)
        }

        context.saveGState()
        camera.apply(to: context)
        let origin = camera.worldPoint(for: rect.origin)
        let options = RenderOptions(
            isDark: scene.isDark,
            visibleRect: CGRect(x: origin.x, y: origin.y, width: rect.width / camera.zoom, height: rect.height / camera.zoom),
            detail: camera.zoom
        )
        // The live stroke goes through the same pass as finished ones, so lifting changes nothing.
        BoardRenderer.draw(elements: scene.elements + [liveStroke?.element].compactMap { $0 }, in: context, options: options)
        if let draftElement {
            BoardRenderer.draw(element: draftElement, in: context, options: options)
        }
        context.restoreGState()

        if rect.contains(bounds) {
            lastFullPaint = CACurrentMediaTime()
            fullPaintDuration = lastFullPaint - began
        }
    }

    private func drawGrid(in context: CGContext, rect: CGRect, camera: Camera, isDark: Bool) {
        var spacing = CanvasGeometry.gridSpacing
        while spacing * camera.zoom < 18 {
            spacing *= 2
        }
        let step = spacing * camera.zoom
        let radius: CGFloat = 1.15
        let offsetX = -camera.origin.x * camera.zoom
        let offsetY = -camera.origin.y * camera.zoom
        // Only the dots that touch the area being painted.
        let startX = offsetX + ((rect.minX - radius - offsetX) / step).rounded(.down) * step
        let startY = offsetY + ((rect.minY - radius - offsetY) / step).rounded(.down) * step

        let path = CGMutablePath()
        for x in stride(from: startX, through: rect.maxX + radius, by: step) {
            for y in stride(from: startY, through: rect.maxY + radius, by: step) {
                path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            }
        }
        context.setFillColor(Theme.gridDotColor(isDark: isDark).cgColor)
        context.addPath(path)
        context.fillPath()
    }
}
