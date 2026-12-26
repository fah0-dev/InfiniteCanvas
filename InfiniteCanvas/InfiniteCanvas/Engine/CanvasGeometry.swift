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
/// drives drawing, hit testing, gestures and export.
enum CanvasGeometry {
    static let gridSpacing: CGFloat = 24
    static let rotateHandleOffset: CGFloat = 30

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
        if element.rotation == 0 { return element.frame }
        let points = corners(of: element)
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        let minX = xs.min() ?? 0
        let maxX = xs.max() ?? 0
        let minY = ys.min() ?? 0
        let maxY = ys.max() ?? 0
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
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

    /// Shortest squared distance between two line segments `p1-p2` and `q1-q2`.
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

    /// Whether a point is within `distance` of a line through `points`.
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
            // Nearly every stroke on a full board is ruled out here without looking at its points.
            guard box.insetBy(dx: -threshold, dy: -threshold).contains(local) else { return false }
            return isPoint(local, within: threshold, of: element.points)
        case .line, .arrow:
            guard element.points.count >= 2 else { return false }
            let threshold = element.style.strokeWidth * 0.5 + tolerance
            return distanceToSegment(local, element.points[0].point, element.points[1].point) <= threshold
        case .text, .image:
            return box.insetBy(dx: -tolerance, dy: -tolerance).contains(local)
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
        case .rectangle:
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
    static func hitTest(_ point: CGPoint, elements: [BoardElement], tolerance: CGFloat) -> BoardElement? {
        for element in elements.reversed() where hitTest(point, element: element, tolerance: tolerance) {
            return element
        }
        return nil
    }

    /// Every element touched by a pointer moving from `start` to `end`, evaluated in a single pass
    /// with segment-to-segment distance instead of stepped point sampling.
    static func elementsTouched(
        from start: CGPoint,
        to end: CGPoint,
        elements: [BoardElement],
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
        for element in elements.reversed() {
            let margin = element.style.strokeWidth * 0.5
            guard boundingBox(of: element).insetBy(dx: -margin, dy: -margin).intersects(sweep) else {
                continue
            }
            if segmentTouchesElement(from: start, to: end, element: element, tolerance: tolerance) {
                touched.append(element)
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

        case .text, .image:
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

    // MARK: Selection handles

    static func handlePositions(
        for elements: [BoardElement],
        camera: Camera
    ) -> (corners: [(HandleCorner, CGPoint)], rotate: CGPoint?)? {
        guard !elements.isEmpty else { return nil }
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
            let rotateLocal = CGPoint(x: size.width / 2, y: -rotateHandleOffset / camera.zoom)
            let rotateWorld = worldPoint(fromLocal: rotateLocal, in: element)
            return (corners, camera.screenPoint(for: rotateWorld))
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
        guard let handles = handlePositions(for: elements, camera: camera) else { return nil }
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

    /// Resizes a single element from one corner. The opposite corner stays anchored in world space,
    /// which keeps rotated shapes visually stable while dragging.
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

        let localCenter = CGPoint(x: minX + newWidth / 2, y: minY + newHeight / 2)
        let offset = CGPoint(x: localCenter.x - oldWidth / 2, y: localCenter.y - oldHeight / 2)
        let rotatedOffset = rotate(offset, by: element.rotation)
        let newCenter = CGPoint(x: element.center.x + rotatedOffset.x, y: element.center.y + rotatedOffset.y)

        var updated = element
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

    /// Uniformly scales an element around a world-space anchor: geometry, stroke width and font size.
    /// With `keepsPenWidth`, pen and shape outlines keep their thickness; highlighters always scale
    /// so they keep covering the ink underneath them.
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
            size = TextLayout.size(of: element.text, fontSize: updated.style.fontSize)
        } else if !keepsPenWidth || element.style.isHighlighter {
            // Shrinking never makes a line thinner than a hairline that is still readable.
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
}
