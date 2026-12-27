import CoreGraphics
import Foundation

/// Recognizes freehand lines, circles/ellipses, rectangles, triangles and diamonds when the user
/// holds the Apple Pencil or finger still at the end of a stroke (Hold-to-Snap).
enum ShapeRecognizer {
    static func recognize(
        worldPoints: [(point: CGPoint, pressure: CGFloat)],
        style: ElementStyle,
        minimumWorldLength: CGFloat
    ) -> BoardElement? {
        guard worldPoints.count >= 6 else { return nil }
        let pts = worldPoints.map(\.point)
        guard let first = pts.first, let last = pts.last else { return nil }

        var pathLength: CGFloat = 0
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for index in 1..<pts.count {
            pathLength += hypot(pts[index].x - pts[index - 1].x, pts[index].y - pts[index - 1].y)
            minX = min(minX, pts[index].x)
            maxX = max(maxX, pts[index].x)
            minY = min(minY, pts[index].y)
            maxY = max(maxY, pts[index].y)
        }
        guard pathLength >= minimumWorldLength else { return nil }

        let shapeStyle = ElementStyle.shape(stroke: style.stroke, fill: nil, width: style.strokeWidth)
        let directDistance = hypot(last.x - first.x, last.y - first.y)

        // 1. Straight line: nearly all path length goes directly from start to end.
        if directDistance / pathLength > 0.91 {
            let maxDeviation = pts.map { CanvasGeometry.distanceToSegment($0, first, last) }.max() ?? 0
            if maxDeviation <= max(directDistance * 0.06, 6) {
                return CanvasGeometry.makeElement(tool: .line, from: first, to: last, style: shapeStyle)
            }
        }

        // 2. Closed shapes: start and end meet within 24% of total perimeter.
        let box = CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
        let diagonal = hypot(box.width, box.height)
        guard diagonal >= minimumWorldLength * 0.35,
              directDistance <= max(pathLength * 0.24, diagonal * 0.32),
              min(box.width, box.height) >= diagonal * 0.16 else {
            return nil
        }

        // Check ellipse/circle fit via normalized radial deviation around bounding-box center.
        let cx = box.midX
        let cy = box.midY
        let rx = max(box.width * 0.5, 1)
        let ry = max(box.height * 0.5, 1)
        let radii = pts.map { hypot(($0.x - cx) / rx, ($0.y - cy) / ry) }
        let meanR = radii.reduce(0, +) / CGFloat(radii.count)
        let radialDeviation = radii.reduce(0) { $0 + abs($1 - meanR) } / CGFloat(radii.count)

        // Simplify polygon corners with Ramer-Douglas-Peucker to distinguish polygons from circles.
        var closed = pts
        closed.append(first)
        let simplified = simplifyRDP(closed, epsilon: diagonal * 0.075)
        // `simplified` includes both endpoints (which coincide); corner count is `simplified.count - 1`.
        let corners = mergeCloseCorners(Array(simplified.dropLast()), threshold: diagonal * 0.14)

        if radialDeviation < 0.085 && corners.count >= 5 {
            // Nearly circular aspect ratios snap to a true circle for neat diagrams.
            let aspect = box.width / box.height
            let frame: CGRect
            if (0.82...1.22).contains(aspect) {
                let side = (box.width + box.height) * 0.5
                frame = CGRect(x: cx - side * 0.5, y: cy - side * 0.5, width: side, height: side)
            } else {
                frame = box
            }
            return BoardElement(kind: .ellipse, frame: frame, style: shapeStyle)
        }

        if corners.count == 3 {
            return BoardElement(kind: .triangle, frame: box, style: shapeStyle)
        }

        if corners.count == 4 {
            // Distinguish axis-aligned rectangle from diamond (corners near midpoints of box edges).
            let midDistances = corners.map { pt -> CGFloat in
                let dTop = hypot(pt.x - box.midX, pt.y - box.minY)
                let dBottom = hypot(pt.x - box.midX, pt.y - box.maxY)
                let dLeft = hypot(pt.x - box.minX, pt.y - box.midY)
                let dRight = hypot(pt.x - box.maxX, pt.y - box.midY)
                return min(min(dTop, dBottom), min(dLeft, dRight))
            }
            let avgMidDist = midDistances.reduce(0, +) / 4
            if avgMidDist < diagonal * 0.14 {
                return BoardElement(kind: .diamond, frame: box, style: shapeStyle)
            }
            return BoardElement(kind: .rectangle, frame: box, style: shapeStyle)
        }

        if radialDeviation < 0.13 {
            return BoardElement(kind: .ellipse, frame: box, style: shapeStyle)
        }

        return nil
    }

    private static func simplifyRDP(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        var maxDist: CGFloat = 0
        var splitIndex = 0
        for index in 1..<(points.count - 1) {
            let d = CanvasGeometry.distanceToSegment(points[index], first, last)
            if d > maxDist {
                maxDist = d
                splitIndex = index
            }
        }
        if maxDist > epsilon {
            let left = simplifyRDP(Array(points[0...splitIndex]), epsilon: epsilon)
            let right = simplifyRDP(Array(points[splitIndex...]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        }
        return [first, last]
    }

    private static func mergeCloseCorners(_ corners: [CGPoint], threshold: CGFloat) -> [CGPoint] {
        guard !corners.isEmpty else { return [] }
        var out: [CGPoint] = []
        for pt in corners {
            if let last = out.last, hypot(pt.x - last.x, pt.y - last.y) < threshold {
                continue
            }
            out.append(pt)
        }
        if out.count > 1, let first = out.first, let last = out.last,
           hypot(first.x - last.x, first.y - last.y) < threshold {
            out.removeLast()
        }
        return out
    }
}
