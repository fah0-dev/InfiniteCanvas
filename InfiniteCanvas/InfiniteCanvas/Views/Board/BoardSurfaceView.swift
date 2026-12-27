import UIKit

/// The pen, highlighter or finger stroke being drawn right now, in world coordinates.
struct LiveStroke {
    fileprivate final class IncrementalBuilder {
        static let penSteps: CGFloat = 6
        static let maxPenBucket = 9

        var penBuckets = [CGMutablePath?](repeating: nil, count: 10)
        var currentBucket = -1
        let markerSpine = CGMutablePath()
        var worldBox: CGRect = .null

        func reset(first: (point: CGPoint, pressure: CGFloat)) {
            penBuckets = [CGMutablePath?](repeating: nil, count: 10)
            currentBucket = -1
            worldBox = CGRect(x: first.point.x, y: first.point.y, width: 1, height: 1)
        }

        func appendSegment(
            from a: (point: CGPoint, pressure: CGFloat),
            to b: (point: CGPoint, pressure: CGFloat),
            isHighlighter: Bool,
            previousBeforeA: CGPoint?
        ) {
            let minX = min(worldBox.minX, b.point.x)
            let minY = min(worldBox.minY, b.point.y)
            let maxX = max(worldBox.maxX, b.point.x)
            let maxY = max(worldBox.maxY, b.point.y)
            worldBox = CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))

            if isHighlighter {
                if previousBeforeA != nil {
                    let nextMid = CGPoint(x: (a.point.x + b.point.x) * 0.5, y: (a.point.y + b.point.y) * 0.5)
                    markerSpine.addQuadCurve(to: nextMid, control: a.point)
                } else {
                    markerSpine.move(to: a.point)
                    let mid = CGPoint(x: (a.point.x + b.point.x) * 0.5, y: (a.point.y + b.point.y) * 0.5)
                    markerSpine.addQuadCurve(to: mid, control: a.point)
                }
            } else {
                let exact = (a.pressure + b.pressure) * 0.5 * Self.penSteps
                var level = min(max(Int(exact.rounded()), 1), Self.maxPenBucket)
                if currentBucket > 0, abs(exact - CGFloat(currentBucket)) < 0.65 {
                    level = currentBucket
                }
                let path: CGMutablePath
                if let existing = penBuckets[level] {
                    path = existing
                } else {
                    path = CGMutablePath()
                    penBuckets[level] = path
                }
                if level != currentBucket { path.move(to: a.point) }
                path.addLine(to: b.point)
                currentBucket = level
            }
        }
    }

    let id = UUID()
    private(set) var samples: [(point: CGPoint, pressure: CGFloat)]
    var style: ElementStyle
    fileprivate let builder = IncrementalBuilder()

    init(samples: [(point: CGPoint, pressure: CGFloat)], style: ElementStyle) {
        self.samples = []
        self.style = style
        for sample in samples {
            appendSample(sample)
        }
    }

    init(points: [CGPoint], style: ElementStyle) {
        self.init(samples: points.map { (point: $0, pressure: 1) }, style: style)
    }

    fileprivate mutating func appendSample(_ sample: (point: CGPoint, pressure: CGFloat)) {
        guard sample.point.x.isFinite, sample.point.y.isFinite, sample.pressure.isFinite else { return }
        if let last = samples.last {
            let prevBeforeLast = samples.count >= 2 ? samples[samples.count - 2].point : nil
            samples.append(sample)
            builder.appendSegment(from: last, to: sample, isHighlighter: style.isHighlighter, previousBeforeA: prevBeforeLast)
        } else {
            samples = [sample]
            builder.reset(first: sample)
        }
    }

    var paintedWorldBounds: CGRect {
        guard !builder.worldBox.isNull else { return .zero }
        let margin = style.strokeWidth * 0.75 + 4
        return builder.worldBox.insetBy(dx: -margin, dy: -margin)
    }

    var element: BoardElement? {
        var element = CanvasGeometry.strokeElement(worldPoints: samples, style: style)
        element?.id = id
        return element
    }

    fileprivate func drawPen(in context: CGContext, isDark: Bool) {
        guard !samples.isEmpty else { return }
        let color = style.stroke.adapted(forDarkMode: isDark).uiColor
        context.saveGState()
        context.setAlpha(CGFloat(style.opacity))
        if samples.count == 1 {
            let p = samples[0]
            let radius = max(style.strokeWidth * p.pressure * 0.5, 0.5)
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: p.point.x - radius, y: p.point.y - radius, width: radius * 2, height: radius * 2))
        } else {
            context.setStrokeColor(color.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for level in 1...IncrementalBuilder.maxPenBucket {
                guard let path = builder.penBuckets[level] else { continue }
                let share = CGFloat(level) / IncrementalBuilder.penSteps
                context.setLineWidth(max(style.strokeWidth * share, 0.4))
                context.addPath(path)
                context.strokePath()
            }
        }
        context.restoreGState()
    }
}

/// Paints the board with Core Graphics: paper pattern, committed elements, active live stroke or draft
/// shape, and transient fading laser pointer trails.
final class BoardSurfaceView: UIView {
    private struct Scene {
        var elements: [BoardElement]
        var elementsRevision: UInt64
        var studyStateRevision: UInt64
        var revealedStudyTapes: Set<UUID>
        var camera: Camera
        var paperStyle: PaperStyle
        var isDark: Bool
        var size: CGSize
    }

    private struct LaserSample {
        let point: CGPoint
        let timestamp: CFTimeInterval
    }

    var engine: CanvasEngine?
    private var scene: Scene?

    private static let frameBudget: CFTimeInterval = 0.010
    private static let laserLifetime: CFTimeInterval = 1.3
    private var fullPaintDuration: CFTimeInterval = 0
    private var lastFullPaint: CFTimeInterval = 0
    private var settleTimer: Timer?

    private var laserStrokes: [[LaserSample]] = []
    private var laserDisplayLink: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        isUserInteractionEnabled = false
        contentMode = .redraw
        layer.contentsFormat = .RGBA8Uint
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        settleTimer?.invalidate()
        laserDisplayLink?.invalidate()
    }

    // MARK: Following the board

    func sync() {
        guard let engine, bounds.width > 0, bounds.height > 0 else { return }
        let isDark = traitCollection.userInterfaceStyle == .dark
        guard let painted = scene,
              painted.isDark == isDark,
              painted.paperStyle == engine.paperStyle,
              painted.studyStateRevision == engine.studyStateRevision,
              painted.size == bounds.size else {
            repaintAll()
            return
        }

        if painted.elementsRevision != engine.elementsRevision {
            if painted.camera != engine.camera || !transform.isIdentity {
                repaintAll()
                return
            }
            switch SceneChange.between(painted.elements, engine.elements) {
            case .nothing:
                scene?.elements = engine.elements
                scene?.elementsRevision = engine.elementsRevision
            case .areas(let areas):
                scene?.elements = engine.elements
                scene?.elementsRevision = engine.elementsRevision
                areas.forEach(repaint)
            case .everything:
                repaintAll()
                return
            }
        }

        guard let currentScene = scene, currentScene.camera != engine.camera else {
            if !transform.isIdentity { transform = .identity }
            return
        }
        let now = CACurrentMediaTime()
        if fullPaintDuration < Self.frameBudget || now - lastFullPaint > max(fullPaintDuration * 5, 0.15) {
            repaintAll()
        } else {
            showPicture(from: currentScene.camera, at: engine.camera)
            settleTimer?.invalidate()
            let timer = Timer(timeInterval: 0.08, repeats: false) { [weak self] _ in self?.settle() }
            RunLoop.main.add(timer, forMode: .common)
            settleTimer = timer
        }
    }

    private func settle() {
        guard let engine, let scene, scene.camera != engine.camera || !transform.isIdentity else { return }
        repaintAll()
    }

    private func repaintAll() {
        guard let engine else { return }
        settleTimer?.invalidate()
        settleTimer = nil
        scene = Scene(
            elements: engine.elements,
            elementsRevision: engine.elementsRevision,
            studyStateRevision: engine.studyStateRevision,
            revealedStudyTapes: engine.revealedTapeIDs,
            camera: engine.camera,
            paperStyle: engine.paperStyle,
            isDark: traitCollection.userInterfaceStyle == .dark,
            size: bounds.size
        )
        if !transform.isIdentity { transform = .identity }
        setNeedsDisplay()
    }

    private func repaint(_ world: CGRect) {
        guard let scene,
              world.minX.isFinite, world.minY.isFinite,
              world.width.isFinite, world.height.isFinite else { return }
        let area = scene.camera.screenRect(for: world).insetBy(dx: -2, dy: -2)
        guard area.minX.isFinite, area.minY.isFinite, area.width.isFinite, area.height.isFinite else { return }
        if area.intersects(bounds) { setNeedsDisplay(area.intersection(bounds).integral) }
    }

    private func showPicture(from old: Camera, at new: Camera) {
        guard old.zoom > 0, new.zoom.isFinite else { return }
        let scale = new.zoom / old.zoom
        let shift = CGPoint(x: (old.origin.x - new.origin.x) * new.zoom, y: (old.origin.y - new.origin.y) * new.zoom)
        let middle = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: shift.x + middle.x * (scale - 1),
            ty: shift.y + middle.y * (scale - 1)
        )
    }

    // MARK: Live strokes & Draft shapes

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

    func extendLiveStroke(with samples: [(point: CGPoint, pressure: CGFloat)]) {
        guard var stroke = liveStroke, let engine, engine.camera.zoom > 0 else { return }
        let minimumStep = 0.65 / engine.camera.zoom
        var added = 0
        for sample in samples {
            guard sample.point.x.isFinite, sample.point.y.isFinite else { continue }
            if let last = stroke.samples.last?.point,
               hypot(sample.point.x - last.x, sample.point.y - last.y) < minimumStep { continue }
            stroke.appendSample(sample)
            added += 1
        }
        guard added > 0 else { return }
        liveStroke = stroke

        let tail = stroke.samples.suffix(added + 3)
        guard let first = tail.first?.point else { return }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for item in tail {
            minX = min(minX, item.point.x)
            maxX = max(maxX, item.point.x)
            minY = min(minY, item.point.y)
            maxY = max(maxY, item.point.y)
        }
        let margin = stroke.style.strokeWidth + 4 / engine.camera.zoom
        repaint(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -margin, dy: -margin))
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
        guard let stroke = liveStroke, !stroke.samples.isEmpty else { return }
        repaint(stroke.paintedWorldBounds)
    }

    // MARK: Laser pointer

    func beginLaserStroke(at worldPoint: CGPoint) {
        settle()
        laserStrokes.append([LaserSample(point: worldPoint, timestamp: CACurrentMediaTime())])
        startLaserLinkIfNeeded()
        repaintLaserPoint(worldPoint)
    }

    func extendLaserStroke(with worldPoints: [CGPoint]) {
        guard !laserStrokes.isEmpty else { return }
        let now = CACurrentMediaTime()
        let lastIndex = laserStrokes.count - 1
        let prev = laserStrokes[lastIndex].last?.point
        for pt in worldPoints where pt.x.isFinite && pt.y.isFinite {
            laserStrokes[lastIndex].append(LaserSample(point: pt, timestamp: now))
        }
        if let first = prev ?? worldPoints.first {
            var box = CGRect(x: first.x, y: first.y, width: 1, height: 1)
            for pt in worldPoints { box = box.union(CGRect(x: pt.x, y: pt.y, width: 1, height: 1)) }
            let margin = 20 / max(engine?.camera.zoom ?? 1, 0.1)
            repaint(box.insetBy(dx: -margin, dy: -margin))
        }
        startLaserLinkIfNeeded()
    }

    private func repaintLaserPoint(_ pt: CGPoint) {
        let margin = 20 / max(engine?.camera.zoom ?? 1, 0.1)
        repaint(CGRect(x: pt.x - margin, y: pt.y - margin, width: margin * 2, height: margin * 2))
    }

    private func startLaserLinkIfNeeded() {
        guard laserDisplayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(stepLaser))
        link.add(to: .main, forMode: .common)
        laserDisplayLink = link
    }

    @objc private func stepLaser() {
        let now = CACurrentMediaTime()
        var dirtyArea: CGRect = .null
        for stroke in laserStrokes {
            for sample in stroke {
                let sampleBox = CGRect(x: sample.point.x, y: sample.point.y, width: 1, height: 1)
                dirtyArea = dirtyArea.isNull ? sampleBox : dirtyArea.union(sampleBox)
            }
        }
        laserStrokes = laserStrokes.compactMap { stroke in
            let kept = stroke.filter { now - $0.timestamp < Self.laserLifetime }
            return kept.isEmpty ? nil : kept
        }
        if !dirtyArea.isNull {
            let margin = 22 / max(engine?.camera.zoom ?? 1, 0.1)
            repaint(dirtyArea.insetBy(dx: -margin, dy: -margin))
        }
        if laserStrokes.isEmpty {
            laserDisplayLink?.invalidate()
            laserDisplayLink = nil
        }
    }

    // MARK: Painting

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let scene, scene.camera.zoom > 0 else { return }
        let began = CACurrentMediaTime()
        let camera = scene.camera

        Theme.canvasColor(isDark: scene.isDark).setFill()
        context.fill(rect)

        if scene.paperStyle != .blank {
            BoardRenderer.drawPaperPattern(scene.paperStyle, in: context, screenRect: rect, camera: camera, isDark: scene.isDark)
        }

        context.saveGState()
        camera.apply(to: context)
        let origin = camera.worldPoint(for: rect.origin)
        let visibleWorld = CGRect(
            x: origin.x,
            y: origin.y,
            width: rect.width / camera.zoom,
            height: rect.height / camera.zoom
        )
        let options = RenderOptions(
            isDark: scene.isDark,
            visibleRect: visibleWorld,
            detail: camera.zoom,
            revealedStudyTapes: scene.revealedStudyTapes
        )

        if let stroke = liveStroke, !stroke.samples.isEmpty {
            if stroke.style.isHighlighter, let liveElement = stroke.element {
                var splitIndex = scene.elements.count
                while splitIndex > 0, SceneChange.isSameMarker(scene.elements[splitIndex - 1], liveElement) {
                    splitIndex -= 1
                }
                if splitIndex > 0 {
                    BoardRenderer.draw(elements: Array(scene.elements[..<splitIndex]), in: context, options: options)
                }
                var tailGroup = Array(scene.elements[splitIndex...])
                tailGroup.append(liveElement)
                BoardRenderer.draw(elements: tailGroup, in: context, options: options)
            } else {
                BoardRenderer.draw(elements: scene.elements, in: context, options: options)
                if stroke.paintedWorldBounds.intersects(visibleWorld) {
                    stroke.drawPen(in: context, isDark: scene.isDark)
                }
            }
        } else {
            BoardRenderer.draw(elements: scene.elements, in: context, options: options)
        }

        if let draftElement {
            BoardRenderer.draw(element: draftElement, in: context, options: options)
        }

        if !laserStrokes.isEmpty {
            drawLaserTrails(in: context, zoom: camera.zoom)
        }
        context.restoreGState()

        let screenArea = bounds.width * bounds.height
        if screenArea > 0, rect.width * rect.height >= screenArea * 0.5 {
            lastFullPaint = CACurrentMediaTime()
            fullPaintDuration = lastFullPaint - began
        }
    }

    private func drawLaserTrails(in context: CGContext, zoom: CGFloat) {
        let now = CACurrentMediaTime()
        let glowWidth = 11 / max(zoom, 0.1)
        let coreWidth = 3.5 / max(zoom, 0.1)
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)

        for stroke in laserStrokes where !stroke.isEmpty {
            let age = now - (stroke.last?.timestamp ?? now)
            let fade = CGFloat(max(1 - age / Self.laserLifetime, 0))
            guard fade > 0.01 else { continue }

            let path = CGMutablePath()
            path.move(to: stroke[0].point)
            for sample in stroke.dropFirst() {
                path.addLine(to: sample.point)
            }

            context.setStrokeColor(UIColor(red: 1, green: 0.18, blue: 0.22, alpha: 0.35 * fade).cgColor)
            context.setLineWidth(glowWidth)
            context.addPath(path)
            context.strokePath()

            context.setStrokeColor(UIColor(red: 1, green: 0.35, blue: 0.38, alpha: 0.95 * fade).cgColor)
            context.setLineWidth(coreWidth)
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
    }
}
