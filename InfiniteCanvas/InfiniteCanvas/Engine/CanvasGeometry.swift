import CoreGraphics
import Foundation

enum HandleCorner: String, CaseIterable {
    case topLeft
    case topRight
    case bottomRight
    case bottomLeft
}

enum SelectionHandle: Equatable {
    case corner(HandleCorner)
    case rotate
}

/// Pure geometry on world coordinates. Nothing here touches UIKit or SwiftUI so the same math
/// drives drawing, hit testing, smart connectors, gestures and export.
enum CanvasGeometry {
    static let gridSpacing: CGFloat = 24
    static let rotateHandleOffset: CGFloat = 30
    static let frameHeaderHeight: CGFloat = 32

    // MARK: Local <-> world

    static func worldPoint(fromLocal local: CGPoint, in element: BoardElement) -> CGPoint {
        let size = element.frame.size
        let relative = rotate(
            CGPoint(x: local.x - size.width / 2, y: local.y - size.height / 2),
            by: element.rotation
        )
        return CGPoint(x: element.center.x + relative.x, y: element.center.y + relative.y)
    }

    static func localPoint(fromWorld world: CGPoint, in element: BoardElement) -> CGPoint {
        let size = element.frame.size
        let relative = rotate(
            CGPoint(x: world.x - element.center.x, y: world.y - element.center.y),
            by: -element.rotation
        )
        return CGPoint(x: relative.x + size.width / 2, y: relative.y + size.height / 2)
    }

    static func rotate(_ point: CGPoint, by angle: CGFloat) -> CGPoint {
        let c = cos(angle)
        let s = sin(angle)
        return CGPoint(x: point.x * c - point.y * s, y: point.x * s + point.y * c)
    }

    static func rotate(_ point: CGPoint, by angle: CGFloat, around center: CGPoint) -> CGPoint {
        let r = rotate(CGPoint(x: point.x - center.x, y: point.y - center.y), by: angle)
        return CGPoint(x: center.x + r.x, y: center.y + r.y)
    }

    static func shortestAngleDelta(_ radians: CGFloat) -> CGFloat {
        var value = radians.truncatingRemainder(dividingBy: 2 * .pi)
        if value > .pi { value -= 2 * .pi }
        if value < -.pi { value += 2 * .pi }
        return value
    }

    // MARK: Bounds

    static func corners(of element: BoardElement) -> [CGPoint] {
        let size = element.frame.size
        let locals = [
            CGPoint.zero,
            CGPoint(x: size.width, y: 0),
            CGPoint(x: size.width, y: size.height),
            CGPoint(x: 0, y: size.height),
        ]
        return locals.map { worldPoint(fromLocal: $0, in: element) }
    }

    static func boundingBox(of element: BoardElement) -> CGRect {
        var base: CGRect
        if element.rotation == 0 {
            base = element.frame
        } else {
            let points = corners(of: element)
            let xs = points.map(\.x)
            let ys = points.map(\.y)
            let minX = xs.min() ?? 0
            let maxX = xs.max() ?? 0
            let minY = ys.min() ?? 0
            let maxY = ys.max() ?? 0
            base = CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
        }
        if element.kind == .frame {
            // Include the header tab painted just above `frame.minY`.
            base = base.union(CGRect(x: base.minX, y: base.minY - frameHeaderHeight - 4, width: base.width, height: frameHeaderHeight + 4))
        }
        return base
    }

    static func boundingBox(of elements: [BoardElement]) -> CGRect? {
        guard let first = elements.first else { return nil }
        var box = boundingBox(of: first)
        for element in elements.dropFirst() {
            box = box.union(boundingBox(of: element))
        }
        return box
    }

    // MARK: Hit testing

    static func distanceSquaredToSegment(_ point: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let abX = b.x - a.x
        let abY = b.y - a.y
        let apX = point.x - a.x
        let apY = point.y - a.y
        let lengthSquared = abX * abX + abY * abY
        if lengthSquared < 0.0001 {
            return apX * apX + apY * apY
        }
        let t = min(max((apX * abX + apY * abY) / lengthSquared, 0), 1)
        let dx = point.x - (a.x + abX * t)
        let dy = point.y - (a.y + abY * t)
        return dx * dx + dy * dy
    }

    static func distanceToSegment(_ point: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        sqrt(distanceSquaredToSegment(point, a, b))
    }

    static func segmentsDistanceSquared(
        _ p1: CGPoint,
        _ p2: CGPoint,
        _ q1: CGPoint,
        _ q2: CGPoint
    ) -> CGFloat {
        if segmentsProperlyIntersect(p1, p2, q1, q2) { return 0 }
        return min(
            min(distanceSquaredToSegment(p1, q1, q2), distanceSquaredToSegment(p2, q1, q2)),
            min(distanceSquaredToSegment(q1, p1, p2), distanceSquaredToSegment(q2, p1, p2))
        )
    }

    private static func segmentsProperlyIntersect(
        _ p1: CGPoint,
        _ p2: CGPoint,
        _ q1: CGPoint,
        _ q2: CGPoint
    ) -> Bool {
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        let d1 = cross(q1, q2, p1)
        let d2 = cross(q1, q2, p2)
        let d3 = cross(p1, p2, q1)
        let d4 = cross(p1, p2, q2)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0))
            && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }

    static func isPoint(_ point: CGPoint, within distance: CGFloat, of points: [InkPoint]) -> Bool {
        guard let first = points.first else { return false }
        let limit = distance * distance
        if points.count == 1 {
            let dx = point.x - first.x
            let dy = point.y - first.y
            return dx * dx + dy * dy <= limit
        }
        let minX = point.x - distance
        let maxX = point.x + distance
        let minY = point.y - distance
        let maxY = point.y + distance
        for index in 1..<points.count {
            let a = points[index - 1]
            let b = points[index]
            if max(a.x, b.x) < minX || min(a.x, b.x) > maxX || max(a.y, b.y) < minY || min(a.y, b.y) > maxY {
                continue
            }
            if distanceSquaredToSegment(point, a.point, b.point) <= limit {
                return true
            }
        }
        return false
    }

    static func hitTest(_ point: CGPoint, element: BoardElement, tolerance: CGFloat) -> Bool {
        let local = localPoint(fromWorld: point, in: element)
        let box = CGRect(origin: .zero, size: element.frame.size)
        switch element.kind {
        case .stroke:
            let halfStroke = element.style.isHighlighter
                ? element.style.strokeWidth * 0.45
                : element.style.strokeWidth * 0.5
            let threshold = max(halfStroke, tolerance)
            guard box.insetBy(dx: -threshold, dy: -threshold).contains(local) else { return false }
            return isPoint(local, within: threshold, of: element.points)

        case .line, .arrow:
            guard element.points.count >= 2 else { return false }
            let start = element.points[0].point
            let end = element.points[1].point
            let threshold = element.style.strokeWidth * 0.5 + tolerance
            if distanceToSegment(local, start, end) <= threshold { return true }
            if !element.text.isEmpty {
                let mid = CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5)
                let labelBox = CGRect(x: mid.x - 48, y: mid.y - 16, width: 96, height: 32)
                if labelBox.insetBy(dx: -tolerance, dy: -tolerance).contains(local) { return true }
            }
            return false

        case .text, .image, .stickyNote, .table, .kpiCard, .chart, .studyTape:
            return box.insetBy(dx: -tolerance, dy: -tolerance).contains(local)

        case .frame:
            let threshold = element.style.strokeWidth * 0.5 + tolerance
            let headerRect = CGRect(x: 0, y: -frameHeaderHeight, width: min(max(box.width * 0.5, 180), box.width), height: frameHeaderHeight)
            if headerRect.insetBy(dx: -tolerance, dy: -tolerance).contains(local) {
                return true
            }
            guard box.insetBy(dx: -threshold, dy: -threshold).contains(local) else { return false }
            return hitTestShape(local, kind: .rectangle, size: box.size, isFilled: false, threshold: threshold)

        case .rectangle, .ellipse, .triangle, .diamond:
            let threshold = element.style.strokeWidth * 0.5 + tolerance
            guard box.insetBy(dx: -threshold, dy: -threshold).contains(local) else { return false }
            return hitTestShape(
                local,
                kind: element.kind,
                size: box.size,
                isFilled: element.style.fill != nil,
                threshold: threshold
            )
        }
    }

    private static func hitTestShape(
        _ point: CGPoint,
        kind: ElementKind,
        size: CGSize,
        isFilled: Bool,
        threshold: CGFloat
    ) -> Bool {
        let vertices = shapeOutlineVertices(kind: kind, size: size)
        guard vertices.count >= 3 else { return false }
        for index in vertices.indices {
            let next = vertices[(index + 1) % vertices.count]
            if distanceToSegment(point, vertices[index], next) <= threshold {
                return true
            }
        }
        guard isFilled else { return false }
        if kind == .ellipse {
            let rx = size.width / 2
            let ry = size.height / 2
            guard rx > 0, ry > 0 else { return false }
            let nx = (point.x - rx) / rx
            let ny = (point.y - ry) / ry
            return nx * nx + ny * ny <= 1
        }
        return pointInConvexPolygon(point, vertices: vertices)
    }

    private static func shapeOutlineVertices(kind: ElementKind, size: CGSize) -> [CGPoint] {
        let w = size.width
        let h = size.height
        switch kind {
        case .rectangle, .frame:
            return [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)]
        case .triangle:
            return [CGPoint(x: w / 2, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)]
        case .diamond:
            return [CGPoint(x: w / 2, y: 0), CGPoint(x: w, y: h / 2), CGPoint(x: w / 2, y: h), CGPoint(x: 0, y: h / 2)]
        case .ellipse:
            let rx = w / 2
            let ry = h / 2
            let segments = 32
            return (0..<segments).map { step in
                let angle = CGFloat(step) / CGFloat(segments) * 2 * .pi
                return CGPoint(x: rx + rx * cos(angle), y: ry + ry * sin(angle))
            }
        default:
            return []
        }
    }

    private static func pointInConvexPolygon(_ point: CGPoint, vertices: [CGPoint]) -> Bool {
        var positive = false
        var negative = false
        for index in vertices.indices {
            let a = vertices[index]
            let b = vertices[(index + 1) % vertices.count]
            let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
            if cross > 0 { positive = true }
            if cross < 0 { negative = true }
            if positive && negative { return false }
        }
        return true
    }

    /// Topmost element under the point.
    static func hitTest(
        _ point: CGPoint,
        elements: [BoardElement],
        tolerance: CGFloat,
        includeLocked: Bool = true
    ) -> BoardElement? {
        for element in elements.reversed() {
            if !includeLocked && element.isLocked { continue }
            if hitTest(point, element: element, tolerance: tolerance) {
                return element
            }
        }
        return nil
    }

    /// Every unlocked non-frame element touched by an eraser sweep from `start` to `end`.
    static func elementsTouched(
        from start: CGPoint,
        to end: CGPoint,
        elements: [BoardElement],
        candidateIndices: [Int]? = nil,
        tolerance: CGFloat
    ) -> [BoardElement] {
        guard tolerance > 0, tolerance.isFinite,
              start.x.isFinite, start.y.isFinite, end.x.isFinite, end.y.isFinite else {
            return []
        }
        let sweep = CGRect(
            x: min(start.x, end.x) - tolerance,
            y: min(start.y, end.y) - tolerance,
            width: abs(end.x - start.x) + tolerance * 2,
            height: abs(end.y - start.y) + tolerance * 2
        )
        var touched: [BoardElement] = []
        if let candidateIndices {
            for index in candidateIndices.reversed() where index < elements.count {
                let element = elements[index]
                guard !element.isLocked, element.kind != .frame else { continue }
                let margin = element.style.strokeWidth * 0.5
                guard boundingBox(of: element).insetBy(dx: -margin, dy: -margin).intersects(sweep) else { continue }
                if segmentTouchesElement(from: start, to: end, element: element, tolerance: tolerance) {
                    touched.append(element)
                }
            }
        } else {
            for element in elements.reversed() {
                guard !element.isLocked, element.kind != .frame else { continue }
                let margin = element.style.strokeWidth * 0.5
                guard boundingBox(of: element).insetBy(dx: -margin, dy: -margin).intersects(sweep) else { continue }
                if segmentTouchesElement(from: start, to: end, element: element, tolerance: tolerance) {
                    touched.append(element)
                }
            }
        }
        return touched
    }

    private static func segmentTouchesElement(
        from worldStart: CGPoint,
        to worldEnd: CGPoint,
        element: BoardElement,
        tolerance: CGFloat
    ) -> Bool {
        if worldStart == worldEnd {
            return hitTest(worldStart, element: element, tolerance: tolerance)
        }
        let a = localPoint(fromWorld: worldStart, in: element)
        let b = localPoint(fromWorld: worldEnd, in: element)
        let box = CGRect(origin: .zero, size: element.frame.size)

        switch element.kind {
        case .stroke:
            let halfStroke = element.style.isHighlighter
                ? element.style.strokeWidth * 0.45
                : element.style.strokeWidth * 0.5
            let threshold = max(halfStroke, tolerance)
            let localSweep = CGRect(
                x: min(a.x, b.x) - threshold,
                y: min(a.y, b.y) - threshold,
                width: abs(b.x - a.x) + threshold * 2,
                height: abs(b.y - a.y) + threshold * 2
            )
            guard box.insetBy(dx: -threshold, dy: -threshold).intersects(localSweep) else { return false }
            let points = element.points
            guard let first = points.first else { return false }
            let limit = threshold * threshold
            if points.count == 1 {
                return distanceSquaredToSegment(first.point, a, b) <= limit
            }
            for index in 1..<points.count {
                let p0 = points[index - 1]
                let p1 = points[index]
                if max(p0.x, p1.x) < localSweep.minX || min(p0.x, p1.x) > localSweep.maxX
                    || max(p0.y, p1.y) < localSweep.minY || min(p0.y, p1.y) > localSweep.maxY {
                    continue
                }
                if segmentsDistanceSquared(a, b, p0.point, p1.point) <= limit {
                    return true
                }
            }
            return false

        case .line, .arrow:
            guard element.points.count >= 2 else { return false }
            let threshold = element.style.strokeWidth * 0.5 + tolerance
            return segmentsDistanceSquared(a, b, element.points[0].point, element.points[1].point) <= threshold * threshold

        case .text, .image, .stickyNote, .table, .kpiCard, .chart, .studyTape:
            let expanded = box.insetBy(dx: -tolerance, dy: -tolerance)
            if expanded.contains(a) || expanded.contains(b) { return true }
            let corners = [
                CGPoint(x: expanded.minX, y: expanded.minY),
                CGPoint(x: expanded.maxX, y: expanded.minY),
                CGPoint(x: expanded.maxX, y: expanded.maxY),
                CGPoint(x: expanded.minX, y: expanded.maxY),
            ]
            for index in corners.indices {
                if segmentsProperlyIntersect(a, b, corners[index], corners[(index + 1) % 4]) { return true }
            }
            return false

        case .frame:
            return false

        case .rectangle, .ellipse, .triangle, .diamond:
            let threshold = element.style.strokeWidth * 0.5 + tolerance
            guard box.insetBy(dx: -threshold, dy: -threshold).intersects(
                CGRect(
                    x: min(a.x, b.x) - threshold,
                    y: min(a.y, b.y) - threshold,
                    width: abs(b.x - a.x) + threshold * 2,
                    height: abs(b.y - a.y) + threshold * 2
                )
            ) else { return false }
            if hitTestShape(a, kind: element.kind, size: box.size, isFilled: element.style.fill != nil, threshold: threshold)
                || hitTestShape(b, kind: element.kind, size: box.size, isFilled: element.style.fill != nil, threshold: threshold) {
                return true
            }
            let vertices = shapeOutlineVertices(kind: element.kind, size: box.size)
            let limit = threshold * threshold
            for index in vertices.indices {
                if segmentsDistanceSquared(a, b, vertices[index], vertices[(index + 1) % vertices.count]) <= limit {
                    return true
                }
            }
            return false
        }
    }

    // MARK: Partial / split stroke eraser

    /// Cuts out points of `element` touched by the eraser segment `(worldStart, worldEnd)`, returning
    /// `nil` when untouched, `[]` when completely erased, or the remaining sub-strokes.
    static func splitStroke(
        _ element: BoardElement,
        erasingFrom worldStart: CGPoint,
        to worldEnd: CGPoint,
        tolerance: CGFloat
    ) -> [BoardElement]? {
        guard element.kind == .stroke, !element.isLocked, !element.points.isEmpty else { return nil }
        let radius = max(element.style.strokeWidth * 0.5, tolerance)
        let limit = radius * radius
        let a = localPoint(fromWorld: worldStart, in: element)
        let b = localPoint(fromWorld: worldEnd, in: element)
        let localSweep = CGRect(
            x: min(a.x, b.x) - radius,
            y: min(a.y, b.y) - radius,
            width: abs(b.x - a.x) + radius * 2,
            height: abs(b.y - a.y) + radius * 2
        )
        guard CGRect(origin: .zero, size: element.frame.size).insetBy(dx: -radius, dy: -radius).intersects(localSweep) else {
            return nil
        }

        // Subdivide long segments near the eraser so cutting across a straight line slices cleanly.
        var denseWorld: [(point: CGPoint, pressure: CGFloat)] = []
        denseWorld.reserveCapacity(element.points.count)
        let stepSize = max(tolerance * 0.65, 3)
        for index in element.points.indices {
            let currentWorld = worldPoint(fromLocal: element.points[index].point, in: element)
            if index > 0 {
                let prevWorld = denseWorld.last?.point ?? currentWorld
                let dist = hypot(currentWorld.x - prevWorld.x, currentWorld.y - prevWorld.y)
                if dist > stepSize * 1.5 {
                    let prevPressure = element.points[index - 1].pressure
                    let currPressure = element.points[index].pressure
                    let subdivisions = min(Int((dist / stepSize).rounded(.up)), 64)
                    if subdivisions >= 2 {
                        for sub in 1..<subdivisions {
                            let t = CGFloat(sub) / CGFloat(subdivisions)
                            denseWorld.append((
                                CGPoint(x: prevWorld.x + (currentWorld.x - prevWorld.x) * t, y: prevWorld.y + (currentWorld.y - prevWorld.y) * t),
                                prevPressure + (currPressure - prevPressure) * t
                            ))
                        }
                    }
                }
            }
            denseWorld.append((currentWorld, element.points[index].pressure))
        }

        var erasedAny = false
        var chunks: [[(point: CGPoint, pressure: CGFloat)]] = []
        var currentChunk: [(point: CGPoint, pressure: CGFloat)] = []

        for sample in denseWorld {
            let distSq = distanceSquaredToSegment(sample.point, worldStart, worldEnd)
            if distSq <= limit {
                erasedAny = true
                if !currentChunk.isEmpty {
                    chunks.append(currentChunk)
                    currentChunk = []
                }
            } else {
                currentChunk.append(sample)
            }
        }
        if !currentChunk.isEmpty {
            chunks.append(currentChunk)
        }
        guard erasedAny else { return nil }

        return chunks.compactMap { chunk in
            guard var piece = strokeElement(worldPoints: chunk, style: element.style) else { return nil }
            piece.naturalZoom = element.naturalZoom
            piece.groupID = element.groupID
            return piece
        }
    }

    // MARK: Smart connectors

    /// Finds the topmost connector-capable element near `worldPoint` (excluding the connector itself).
    static func snapConnectorTarget(
        at worldPoint: CGPoint,
        elements: [BoardElement],
        excluding: Set<UUID> = [],
        tolerance: CGFloat = 20
    ) -> BoardElement? {
        for element in elements.reversed() where element.isConnectorTarget && !excluding.contains(element.id) {
            let local = localPoint(fromWorld: worldPoint, in: element)
            let box = CGRect(origin: .zero, size: element.frame.size).insetBy(dx: -tolerance, dy: -tolerance)
            if box.contains(local) {
                return element
            }
        }
        return nil
    }

    /// Computes clean boundary anchor points for an arrow/line connecting `source` to `target`.
    static func connectorAnchorPoints(from source: BoardElement, to target: BoardElement) -> (start: CGPoint, end: CGPoint) {
        let start = boundaryIntersection(of: source, toward: target.center, gap: 6)
        let end = boundaryIntersection(of: target, toward: source.center, gap: 6)
        return (start, end)
    }

    static func boundaryIntersection(of element: BoardElement, toward externalWorld: CGPoint, gap: CGFloat = 6) -> CGPoint {
        let localTarget = localPoint(fromWorld: externalWorld, in: element)
        let cx = element.frame.width * 0.5
        let cy = element.frame.height * 0.5
        let dx = localTarget.x - cx
        let dy = localTarget.y - cy
        let dist = hypot(dx, dy)
        guard dist > 0.01, cx > 0, cy > 0 else { return element.center }

        let scale: CGFloat
        if element.kind == .ellipse {
            let rx = cx + gap
            let ry = cy + gap
            let denom = hypot(dx / rx, dy / ry)
            scale = denom > 0 ? 1 / denom : 1
        } else {
            let rx = cx + gap
            let ry = cy + gap
            let sx = abs(dx) > 0.0001 ? rx / abs(dx) : .greatestFiniteMagnitude
            let sy = abs(dy) > 0.0001 ? ry / abs(dy) : .greatestFiniteMagnitude
            scale = min(sx, sy)
        }
        let localAnchor = CGPoint(x: cx + dx * min(scale, 1), y: cy + dy * min(scale, 1))
        return worldPoint(fromLocal: localAnchor, in: element)
    }

    // MARK: Selection handles

    static func handlePositions(
        for elements: [BoardElement],
        camera: Camera
    ) -> (corners: [(HandleCorner, CGPoint)], rotate: CGPoint?)? {
        guard !elements.isEmpty else { return nil }
        if elements.contains(where: \.isLocked) {
            return ([], nil)
        }
        if elements.count == 1, let element = elements.first {
            let size = element.frame.size
            let locals: [(HandleCorner, CGPoint)] = [
                (.topLeft, .zero),
                (.topRight, CGPoint(x: size.width, y: 0)),
                (.bottomRight, CGPoint(x: size.width, y: size.height)),
                (.bottomLeft, CGPoint(x: 0, y: size.height)),
            ]
            let corners = locals.map { corner -> (HandleCorner, CGPoint) in
                let world = worldPoint(fromLocal: corner.1, in: element)
                return (corner.0, camera.screenPoint(for: world))
            }
            let rotateOriginY = element.kind == .frame ? -(frameHeaderHeight + rotateHandleOffset / camera.zoom) : -rotateHandleOffset / camera.zoom
            let rotateLocal = CGPoint(x: size.width / 2, y: rotateOriginY)
            let rotateWorld = worldPoint(fromLocal: rotateLocal, in: element)
            return (corners, element.kind == .frame ? nil : camera.screenPoint(for: rotateWorld))
        }
        guard let box = boundingBox(of: elements) else { return nil }
        let corners: [(HandleCorner, CGPoint)] = [
            (.topLeft, camera.screenPoint(for: CGPoint(x: box.minX, y: box.minY))),
            (.topRight, camera.screenPoint(for: CGPoint(x: box.maxX, y: box.minY))),
            (.bottomRight, camera.screenPoint(for: CGPoint(x: box.maxX, y: box.maxY))),
            (.bottomLeft, camera.screenPoint(for: CGPoint(x: box.minX, y: box.maxY))),
        ]
        let rotateWorld = CGPoint(x: box.midX, y: box.minY - rotateHandleOffset / camera.zoom)
        return (corners, camera.screenPoint(for: rotateWorld))
    }

    static func hitTestHandle(
        elements: [BoardElement],
        camera: Camera,
        screenPoint: CGPoint,
        radius: CGFloat = 18
    ) -> SelectionHandle? {
        guard !elements.contains(where: \.isLocked),
              let handles = handlePositions(for: elements, camera: camera) else { return nil }
        if let rotate = handles.rotate, hypot(screenPoint.x - rotate.x, screenPoint.y - rotate.y) <= radius {
            return .rotate
        }
        guard elements.count == 1, let element = elements.first, element.supportsCornerResize else {
            return nil
        }
        var best: (handle: SelectionHandle, distance: CGFloat)?
        for (corner, point) in handles.corners {
            let distance = hypot(screenPoint.x - point.x, screenPoint.y - point.y)
            if distance <= radius, best == nil || distance < best!.distance {
                best = (.corner(corner), distance)
            }
        }
        return best?.handle
    }

    // MARK: Transforms

    static func moved(_ element: BoardElement, by delta: CGPoint) -> BoardElement {
        var updated = element
        updated.frame.origin = CGPoint(
            x: element.frame.origin.x + delta.x,
            y: element.frame.origin.y + delta.y
        )
        return updated
    }

    static func rotated(_ element: BoardElement, by delta: CGFloat, around pivot: CGPoint) -> BoardElement {
        var updated = element
        updated.rotation = element.rotation + delta
        let center = rotate(element.center, by: delta, around: pivot)
        updated.frame.origin = CGPoint(
            x: center.x - element.frame.width / 2,
            y: center.y - element.frame.height / 2
        )
        return updated
    }

    static func resized(
        _ element: BoardElement,
        corner: HandleCorner,
        to worldPoint: CGPoint,
        lockAspect: Bool
    ) -> BoardElement {
        let oldWidth = max(element.frame.width, 1)
        let oldHeight = max(element.frame.height, 1)
        let fixedLocal: CGPoint
        switch corner {
        case .topLeft: fixedLocal = CGPoint(x: oldWidth, y: oldHeight)
        case .topRight: fixedLocal = CGPoint(x: 0, y: oldHeight)
        case .bottomRight: fixedLocal = CGPoint(x: 0, y: 0)
        case .bottomLeft: fixedLocal = CGPoint(x: oldWidth, y: 0)
        }
        let draggedLocal = localPoint(fromWorld: worldPoint, in: element)

        var minX = min(fixedLocal.x, draggedLocal.x)
        var maxX = max(fixedLocal.x, draggedLocal.x)
        var minY = min(fixedLocal.y, draggedLocal.y)
        var maxY = max(fixedLocal.y, draggedLocal.y)
        var newWidth = max(maxX - minX, 1)
        var newHeight = max(maxY - minY, 1)

        if lockAspect {
            let scale = max(newWidth / oldWidth, newHeight / oldHeight)
            newWidth = max(oldWidth * scale, 1)
            newHeight = max(oldHeight * scale, 1)
            minX = draggedLocal.x < fixedLocal.x ? fixedLocal.x - newWidth : fixedLocal.x
            minY = draggedLocal.y < fixedLocal.y ? fixedLocal.y - newHeight : fixedLocal.y
            maxX = minX + newWidth
            maxY = minY + newHeight
        }

        var updated = element
        if element.kind == .text {
            let scale = max(min(max(newWidth / oldWidth, newHeight / oldHeight), 20), 0.1)
            let newFontSize = min(max(element.style.fontSize * scale, 8), 320)
            let fitted = TextLayout.size(of: element.text, fontSize: newFontSize, fontStyle: element.style.fontStyle)
            let anchorX = draggedLocal.x < fixedLocal.x ? fixedLocal.x - fitted.width * 0.5 : fixedLocal.x + fitted.width * 0.5
            let anchorY = draggedLocal.y < fixedLocal.y ? fixedLocal.y - fitted.height * 0.5 : fixedLocal.y + fitted.height * 0.5
            let localOffset = CGPoint(x: anchorX - oldWidth / 2, y: anchorY - oldHeight / 2)
            let worldOffset = rotate(localOffset, by: element.rotation)
            let center = CGPoint(x: element.center.x + worldOffset.x, y: element.center.y + worldOffset.y)
            updated.style.fontSize = newFontSize
            updated.frame = CGRect(
                x: center.x - fitted.width / 2,
                y: center.y - fitted.height / 2,
                width: fitted.width,
                height: fitted.height
            )
            return updated
        }

        let localCenter = CGPoint(x: minX + newWidth / 2, y: minY + newHeight / 2)
        let offset = CGPoint(x: localCenter.x - oldWidth / 2, y: localCenter.y - oldHeight / 2)
        let rotatedOffset = rotate(offset, by: element.rotation)
        let newCenter = CGPoint(x: element.center.x + rotatedOffset.x, y: element.center.y + rotatedOffset.y)

        updated.frame = CGRect(
            x: newCenter.x - newWidth / 2,
            y: newCenter.y - newHeight / 2,
            width: newWidth,
            height: newHeight
        )
        updated.points = element.points.map { point in
            InkPoint(x: point.x / oldWidth * newWidth, y: point.y / oldHeight * newHeight, pressure: point.pressure)
        }
        return updated
    }

    static func scaled(
        _ element: BoardElement,
        by factor: CGFloat,
        around anchor: CGPoint,
        keepsPenWidth: Bool = false
    ) -> BoardElement {
        guard factor.isFinite, factor > 0 else { return element }
        var updated = element
        let center = CGPoint(
            x: anchor.x + (element.center.x - anchor.x) * factor,
            y: anchor.y + (element.center.y - anchor.y) * factor
        )
        var size = CGSize(width: element.frame.width * factor, height: element.frame.height * factor)
        if element.kind == .text {
            updated.style.fontSize = max(element.style.fontSize * factor, 1)
            size = TextLayout.size(of: element.text, fontSize: updated.style.fontSize, fontStyle: updated.style.fontStyle)
        } else if element.kind == .stickyNote {
            updated.style.fontSize = max(element.style.fontSize * factor, 10)
        } else if !keepsPenWidth || element.style.isHighlighter {
            let floor = min(element.style.strokeWidth, 1.2)
            updated.style.strokeWidth = max(element.style.strokeWidth * factor, floor)
        }
        updated.frame = CGRect(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        )
        updated.points = element.points.map {
            InkPoint(x: $0.x * factor, y: $0.y * factor, pressure: $0.pressure)
        }
        if let zoom = element.naturalZoom {
            updated.naturalZoom = zoom / factor
        }
        return updated
    }

    // MARK: Snapping and creation

    static func snapped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: (point.x / gridSpacing).rounded() * gridSpacing,
            y: (point.y / gridSpacing).rounded() * gridSpacing
        )
    }

    static func normalizedRect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: max(abs(b.x - a.x), 1),
            height: max(abs(b.y - a.y), 1)
        )
    }

    static func makeElement(tool: BoardTool, from start: CGPoint, to current: CGPoint, style: ElementStyle) -> BoardElement {
        switch tool {
        case .rectangle:
            return BoardElement(kind: .rectangle, frame: normalizedRect(start, current), style: style)
        case .square:
            let side = max(abs(current.x - start.x), abs(current.y - start.y), 1)
            let end = CGPoint(
                x: start.x + (current.x >= start.x ? side : -side),
                y: start.y + (current.y >= start.y ? side : -side)
            )
            return BoardElement(kind: .rectangle, frame: normalizedRect(start, end), style: style)
        case .ellipse:
            let side = max(abs(current.x - start.x), abs(current.y - start.y), 1)
            let end = CGPoint(
                x: start.x + (current.x >= start.x ? side : -side),
                y: start.y + (current.y >= start.y ? side : -side)
            )
            return BoardElement(kind: .ellipse, frame: normalizedRect(start, end), style: style)
        case .triangle:
            return BoardElement(kind: .triangle, frame: normalizedRect(start, current), style: style)
        case .diamond:
            return BoardElement(kind: .diamond, frame: normalizedRect(start, current), style: style)
        case .studyTape:
            var rect = normalizedRect(start, current)
            rect.size.height = max(rect.height, 36)
            return BoardElement(
                kind: .studyTape,
                frame: rect,
                style: .shape(stroke: Palette.orange, fill: Palette.highlightYellow, width: 2),
                text: "Tap to reveal"
            )
        case .frame:
            return BoardElement(
                kind: .frame,
                frame: normalizedRect(start, current),
                style: .shape(stroke: Palette.blue, fill: nil, width: 2),
                text: "Section"
            )
        case .arrow, .line:
            let box = normalizedRect(start, current)
            let points = [
                InkPoint(x: start.x - box.minX, y: start.y - box.minY),
                InkPoint(x: current.x - box.minX, y: current.y - box.minY),
            ]
            return BoardElement(kind: tool == .arrow ? .arrow : .line, frame: box, style: style, points: points)
        default:
            return BoardElement(kind: .rectangle, frame: normalizedRect(start, current), style: style)
        }
    }

    static func defaultShape(tool: BoardTool, at point: CGPoint, style: ElementStyle) -> BoardElement {
        switch tool {
        case .rectangle:
            return BoardElement(kind: .rectangle, frame: CGRect(x: point.x, y: point.y, width: 160, height: 110), style: style)
        case .square:
            return BoardElement(kind: .rectangle, frame: CGRect(x: point.x, y: point.y, width: 120, height: 120), style: style)
        case .ellipse:
            return BoardElement(kind: .ellipse, frame: CGRect(x: point.x, y: point.y, width: 120, height: 120), style: style)
        case .triangle:
            return BoardElement(kind: .triangle, frame: CGRect(x: point.x, y: point.y, width: 130, height: 115), style: style)
        case .diamond:
            return BoardElement(kind: .diamond, frame: CGRect(x: point.x, y: point.y, width: 130, height: 115), style: style)
        case .studyTape:
            return BoardElement(
                kind: .studyTape,
                frame: CGRect(x: point.x - 110, y: point.y - 24, width: 220, height: 48),
                style: .shape(stroke: Palette.orange, fill: Palette.highlightYellow, width: 2),
                text: "Tap to reveal"
            )
        case .frame:
            return BoardElement(
                kind: .frame,
                frame: CGRect(x: point.x - 320, y: point.y - 220, width: 640, height: 440),
                style: .shape(stroke: Palette.blue, fill: nil, width: 2),
                text: "Section"
            )
        case .arrow, .line:
            let kind: ElementKind = tool == .arrow ? .arrow : .line
            let frame = CGRect(x: point.x, y: point.y, width: 160, height: 1)
            let points = [InkPoint(x: 0, y: 0), InkPoint(x: 160, y: 0)]
            return BoardElement(kind: kind, frame: frame, style: style, points: points)
        default:
            return BoardElement(kind: .rectangle, frame: CGRect(x: point.x, y: point.y, width: 160, height: 110), style: style)
        }
    }

    static func strokeElement(
        worldPoints: [(point: CGPoint, pressure: CGFloat)],
        style: ElementStyle
    ) -> BoardElement? {
        guard let first = worldPoints.first else { return nil }
        var minX = first.point.x
        var maxX = first.point.x
        var minY = first.point.y
        var maxY = first.point.y
        for item in worldPoints {
            minX = min(minX, item.point.x)
            maxX = max(maxX, item.point.x)
            minY = min(minY, item.point.y)
            maxY = max(maxY, item.point.y)
        }
        let frame = CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
        let local = worldPoints.map { item in
            InkPoint(
                x: item.point.x - frame.minX,
                y: item.point.y - frame.minY,
                pressure: style.isHighlighter ? 1 : item.pressure
            )
        }
        return BoardElement(kind: .stroke, frame: frame, style: style, points: local)
    }

    // MARK: Lasso Polygon & Sub-Stroke / Sub-Text Correction Capture

    /// Captures what lies inside a freehand `Correction Tool` lasso loop without modifying the board until `Apply`.
    struct LassoCorrectionCapture {
        enum Kind {
            /// Handwritten strokes (including optional sub-strokes sliced cleanly at the lasso border so neighboring connected words stay untouched).
            case handwriting(
                capturedStrokes: [BoardElement],
                completelyRemovedIDs: Set<UUID>,
                splitReplacements: [(originalID: UUID, outsidePieces: [BoardElement])]
            )
            /// Existing digital `.text` or `.stickyNote` element (either the entire text or just the circled word sub-range).
            case digitalText(
                elementID: UUID,
                subrange: NSRange,
                extractedText: String,
                isFullElement: Bool
            )
            case empty
        }

        let kind: Kind
        let targetWorldBox: CGRect
    }

    static func pointsBoundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
    }

    /// Even-odd ray-casting point-in-polygon test in 2D coordinates.
    static func isPointInPolygon(_ point: CGPoint, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i]
            let pj = polygon[j]
            if ((pi.y > point.y) != (pj.y > point.y)) {
                let intersectX = (pj.x - pi.x) * (point.y - pi.y) / (pj.y - pi.y) + pi.x
                if point.x < intersectX {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }

    /// Evaluates a freehand lasso polygon against `elements`, isolating ONLY the circled handwriting strokes
    /// (splitting long multi-word strokes at the lasso boundary if needed) OR the circled digital text word(s),
    /// while strictly ignoring neighboring words, locked elements, shapes, images, and highlighters.
    static func captureCorrectionTarget(
        inLasso rawPolygon: [CGPoint],
        elements: [BoardElement]
    ) -> LassoCorrectionCapture {
        guard rawPolygon.count >= 4 else {
            return LassoCorrectionCapture(kind: .empty, targetWorldBox: pointsBoundingBox(rawPolygon))
        }
        let lassoBox = pointsBoundingBox(rawPolygon)
        guard lassoBox.width >= 6, lassoBox.height >= 6 else {
            return LassoCorrectionCapture(kind: .empty, targetWorldBox: lassoBox)
        }

        // 1. Check pen strokes inside the lasso polygon.
        var capturedStrokes: [BoardElement] = []
        var fullIDs: Set<UUID> = []
        var splitRecords: [(originalID: UUID, outsidePieces: [BoardElement])] = []

        for element in elements where element.isPenStroke && !element.isLocked && !element.points.isEmpty {
            let strokeBox = boundingBox(of: element)
            guard strokeBox.insetBy(dx: -8, dy: -8).intersects(lassoBox) else { continue }

            // Dense world samples so a long cursive stroke spanning outside the lasso can be split cleanly.
            var denseSamples: [(point: CGPoint, pressure: CGFloat, inside: Bool)] = []
            denseSamples.reserveCapacity(element.points.count)
            let subdivideStep: CGFloat = 4.0
            for idx in element.points.indices {
                let currW = worldPoint(fromLocal: element.points[idx].point, in: element)
                if idx > 0, let prev = denseSamples.last {
                    let dist = hypot(currW.x - prev.point.x, currW.y - prev.point.y)
                    if dist > subdivideStep * 1.5 {
                        let steps = min(Int((dist / subdivideStep).rounded(.up)), 64)
                        let prevP = element.points[idx - 1].pressure
                        let currP = element.points[idx].pressure
                        if steps >= 2 {
                            for s in 1..<steps {
                                let t = CGFloat(s) / CGFloat(steps)
                                let interp = CGPoint(
                                    x: prev.point.x + (currW.x - prev.point.x) * t,
                                    y: prev.point.y + (currW.y - prev.point.y) * t
                                )
                                denseSamples.append((interp, prevP + (currP - prevP) * t, isPointInPolygon(interp, polygon: rawPolygon)))
                            }
                        }
                    }
                }
                denseSamples.append((currW, element.points[idx].pressure, isPointInPolygon(currW, polygon: rawPolygon)))
            }

            let insideCount = denseSamples.filter(\.inside).count
            if insideCount == 0 {
                // Rescue tiny diacritic dot right on the inner rim (`distance <= 5pt` to polygon interior when dot box is inside lassoBox).
                let isTinyDot = hypot(strokeBox.width, strokeBox.height) < 12 && element.points.count <= 6
                if isTinyDot && lassoBox.contains(element.center) && isPointNearPolygonInterior(element.center, polygon: rawPolygon, tolerance: 5) {
                    capturedStrokes.append(element)
                    fullIDs.insert(element.id)
                }
                continue
            }

            let insideShare = CGFloat(insideCount) / CGFloat(denseSamples.count)
            let outsideSpanWidth = max(lassoBox.minX - strokeBox.minX, 0) + max(strokeBox.maxX - lassoBox.maxX, 0)

            // Whole stroke belongs inside the circled target.
            if insideShare >= 0.72 || (insideShare >= 0.50 && outsideSpanWidth < 22) {
                capturedStrokes.append(element)
                fullIDs.insert(element.id)
                continue
            }

            // Partial multi-word stroke: slice inside chunks vs outside chunks so neighboring words stay untouched!
            if insideCount >= 2 && outsideSpanWidth >= 18 {
                var inChunks: [[(point: CGPoint, pressure: CGFloat)]] = []
                var outChunks: [[(point: CGPoint, pressure: CGFloat)]] = []
                var currentRun: [(point: CGPoint, pressure: CGFloat)] = []
                var currentIsInside = denseSamples[0].inside

                for s in denseSamples {
                    if s.inside != currentIsInside {
                        if !currentRun.isEmpty {
                            if currentIsInside { inChunks.append(currentRun) } else { outChunks.append(currentRun) }
                        }
                        currentRun = [(s.point, s.pressure)]
                        currentIsInside = s.inside
                    } else {
                        currentRun.append((s.point, s.pressure))
                    }
                }
                if !currentRun.isEmpty {
                    if currentIsInside { inChunks.append(currentRun) } else { outChunks.append(currentRun) }
                }

                let insideElements: [BoardElement] = inChunks.compactMap { chunk in
                    guard var piece = strokeElement(worldPoints: chunk, style: element.style) else { return nil }
                    piece.naturalZoom = element.naturalZoom
                    return piece
                }
                let outsideElements: [BoardElement] = outChunks.compactMap { chunk in
                    guard var piece = strokeElement(worldPoints: chunk, style: element.style) else { return nil }
                    piece.naturalZoom = element.naturalZoom
                    piece.groupID = element.groupID
                    return piece
                }
                if !insideElements.isEmpty {
                    capturedStrokes.append(contentsOf: insideElements)
                    splitRecords.append((element.id, outsideElements))
                }
            }
        }

        if !capturedStrokes.isEmpty {
            let box = boundingBox(of: capturedStrokes) ?? lassoBox
            return LassoCorrectionCapture(
                kind: .handwriting(
                    capturedStrokes: capturedStrokes,
                    completelyRemovedIDs: fullIDs,
                    splitReplacements: splitRecords
                ),
                targetWorldBox: box
            )
        }

        // 2. Otherwise check digital `.text` and `.stickyNote` elements inside the lasso!
        for element in elements.reversed() where (element.kind == .text || element.kind == .stickyNote) && !element.isLocked {
            let elemBox = boundingBox(of: element)
            guard elemBox.insetBy(dx: -8, dy: -8).intersects(lassoBox) else { continue }
            // A fully enclosed frame includes all text, even when RTL glyphs
            // are offset by the extra width of the text layout container.
            if corners(of: element).allSatisfy({ isPointInPolygon($0, polygon: rawPolygon) }) {
                return LassoCorrectionCapture(
                    kind: .digitalText(
                        elementID: element.id,
                        subrange: NSRange(location: 0, length: element.text.utf16.count),
                        extractedText: element.text,
                        isFullElement: true
                    ),
                    targetWorldBox: elemBox
                )
            }
            let localPoly = rawPolygon.map { localPoint(fromWorld: $0, in: element) }
            if let span = TextLayout.circledTextSpan(in: element, localPolygon: localPoly) {
                let topLeftWorld = worldPoint(fromLocal: span.localBox.origin, in: element)
                let bottomRightWorld = worldPoint(fromLocal: CGPoint(x: span.localBox.maxX, y: span.localBox.maxY), in: element)
                let worldSpanBox = span.isFullText ? elemBox : normalizedRect(topLeftWorld, bottomRightWorld)
                return LassoCorrectionCapture(
                    kind: .digitalText(
                        elementID: element.id,
                        subrange: span.range,
                        extractedText: span.substring,
                        isFullElement: span.isFullText
                    ),
                    targetWorldBox: worldSpanBox
                )
            }
        }

        return LassoCorrectionCapture(kind: .empty, targetWorldBox: lassoBox)
    }

    private static func isPointNearPolygonInterior(_ point: CGPoint, polygon: [CGPoint], tolerance: CGFloat) -> Bool {
        for offset in [
            CGPoint(x: tolerance, y: 0),
            CGPoint(x: -tolerance, y: 0),
            CGPoint(x: 0, y: tolerance),
            CGPoint(x: 0, y: -tolerance),
        ] {
            if isPointInPolygon(CGPoint(x: point.x + offset.x, y: point.y + offset.y), polygon: polygon) {
                return true
            }
        }
        return false
    }
}
