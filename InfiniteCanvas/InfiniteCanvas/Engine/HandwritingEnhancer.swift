import CoreGraphics
import Foundation

/// Tidies handwriting without recognizing it, so it works the same for Arabic and English: it removes
/// hand jitter, evens out the line weight and can straighten a slanted line of writing.
enum HandwritingEnhancer {
    private static let maxResampledPoints: CGFloat = 1500

    /// Smooths one pen stroke. `unit` is the world length of one screen point at the zoom the stroke
    /// was written at, which keeps the strength the same whatever the zoom was.
    static func smoothed(_ element: BoardElement, unit: CGFloat) -> BoardElement {
        guard element.isPenStroke, element.points.count > 3, unit.isFinite, unit > 0 else { return element }
        var source: [InkPoint] = []
        source.reserveCapacity(element.points.count)
        for point in element.points {
            let world = CanvasGeometry.worldPoint(fromLocal: point.point, in: element)
            guard world.x.isFinite, world.y.isFinite, point.pressure.isFinite else { return element }
            source.append(InkPoint(world, pressure: point.pressure))
        }
        let length = zip(source, source.dropFirst()).reduce(CGFloat(0)) { total, pair in
            total + hypot(pair.1.x - pair.0.x, pair.1.y - pair.0.y)
        }
        // Dots (nuqat, the dot of an "i") are left alone.
        guard length.isFinite, length > 6 * unit else { return element }

        // The sample spacing sets the smoothing strength: it follows the height of the writing so the
        // small teeth of letters like seen survive in small writing.
        let letterSize = min(element.frame.width, element.frame.height) / unit
        let spacing = max(min(max(letterSize * 0.03, 0.9), 2.6) * unit, length / Self.maxResampledPoints)
        var points = resampled(source, spacing: spacing, length: length)
        guard points.count > 4 else { return element }

        // Taubin smoothing using a single reusable scratch buffer instead of 20 array allocations.
        var scratch = points
        for _ in 0..<10 {
            relax(from: points, into: &scratch, by: 0.5)
            relax(from: scratch, into: &points, by: -0.53)
        }
        evenPressure(&points, scratch: &scratch)

        guard var result = CanvasGeometry.strokeElement(
            worldPoints: points.map { (point: $0.point, pressure: $0.pressure) },
            style: element.style
        ) else { return element }
        result.id = element.id
        result.groupID = element.groupID
        result.naturalZoom = element.naturalZoom
        return result
    }

    /// Smooths several strokes and, when together they form one slightly slanted line of writing,
    /// turns them level as a block so dots and letters keep their relative places.
    static func enhancedLine(_ elements: [BoardElement]) -> [BoardElement] {
        let smooth = elements.map { smoothed($0, unit: 1 / max($0.naturalZoom ?? 1, 0.01)) }
        guard let angle = slant(of: smooth), let box = CanvasGeometry.boundingBox(of: smooth) else { return smooth }
        let pivot = CGPoint(x: box.midX, y: box.midY)
        return smooth.map { element in
            let world = element.points.map { point in
                (
                    point: CanvasGeometry.rotate(
                        CanvasGeometry.worldPoint(fromLocal: point.point, in: element), by: -angle, around: pivot
                    ),
                    pressure: point.pressure
                )
            }
            guard var level = CanvasGeometry.strokeElement(worldPoints: world, style: element.style) else { return element }
            level.id = element.id
            level.groupID = element.groupID
            level.naturalZoom = element.naturalZoom
            return level
        }
    }

    /// Slant of a line of writing in radians, or `nil` when it is not clearly one slanted line.
    static func slant(of elements: [BoardElement]) -> CGFloat? {
        let points = elements.filter(\.isPenStroke).flatMap { element in
            element.points.map { CanvasGeometry.worldPoint(fromLocal: $0.point, in: element) }
        }
        guard elements.count > 1, points.count > 8,
              let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max(),
              maxX - minX > 2.5 * (maxY - minY) else { return nil }
        let count = CGFloat(points.count)
        let meanX = points.reduce(0) { $0 + $1.x } / count
        let meanY = points.reduce(0) { $0 + $1.y } / count
        var covariance: CGFloat = 0
        var variance: CGFloat = 0
        for point in points {
            covariance += (point.x - meanX) * (point.y - meanY)
            variance += (point.x - meanX) * (point.x - meanX)
        }
        guard variance > 0 else { return nil }
        let angle = atan(covariance / variance)
        let degree = CGFloat.pi / 180
        return abs(angle) > degree && abs(angle) < 18 * degree ? angle : nil
    }

    // MARK: Steps

    private static func resampled(_ points: [InkPoint], spacing: CGFloat, length: CGFloat) -> [InkPoint] {
        guard let first = points.first, let last = points.last,
              spacing.isFinite, spacing > 0, length.isFinite, length > 0 else { return points }
        let countEstimate = min(max((length / spacing).rounded(), 1), Self.maxResampledPoints)
        let step = length / countEstimate
        guard step.isFinite, step > 0.0001 else { return points }

        let hardLimit = Int(Self.maxResampledPoints) + 8
        var result = [first]
        result.reserveCapacity(min(Int(countEstimate) + 2, hardLimit))
        var previous = first
        var untilNext = step
        for point in points.dropFirst() {
            var gap = hypot(point.x - previous.x, point.y - previous.y)
            guard gap.isFinite else { continue }
            while gap >= untilNext, gap > 0, result.count < hardLimit {
                let t = untilNext / gap
                previous = InkPoint(
                    x: previous.x + (point.x - previous.x) * t,
                    y: previous.y + (point.y - previous.y) * t,
                    pressure: previous.pressure + (point.pressure - previous.pressure) * t
                )
                result.append(previous)
                gap -= untilNext
                untilNext = step
            }
            if result.count >= hardLimit { break }
            untilNext -= gap
            previous = point
        }
        if let tail = result.last, hypot(tail.x - last.x, tail.y - last.y) < step / 2, result.count > 1 {
            result[result.count - 1] = last
        } else {
            result.append(last)
        }
        return result
    }

    private static func relax(from source: [InkPoint], into destination: inout [InkPoint], by weight: CGFloat) {
        destination[0] = source[0]
        let lastIndex = source.count - 1
        destination[lastIndex] = source[lastIndex]
        if lastIndex >= 2 {
            for index in 1..<lastIndex {
                let middleX = (source[index - 1].x + source[index + 1].x) * 0.5
                let middleY = (source[index - 1].y + source[index + 1].y) * 0.5
                destination[index].x = source[index].x + (middleX - source[index].x) * weight
                destination[index].y = source[index].y + (middleY - source[index].y) * weight
                destination[index].pressure = source[index].pressure
            }
        }
    }

    private static func evenPressure(_ points: inout [InkPoint], scratch: inout [InkPoint]) {
        for index in points.indices { scratch[index].pressure = points[index].pressure }
        var total: CGFloat = 0
        for item in scratch { total += item.pressure }
        let mean = total / CGFloat(scratch.count)
        let last = scratch.count - 1
        for index in points.indices {
            let lo = max(index - 4, 0)
            let hi = min(index + 4, last)
            var sum: CGFloat = 0
            for k in lo...hi { sum += scratch[k].pressure }
            let local = sum / CGFloat(hi - lo + 1)
            points[index].pressure = mean + (local - mean) * 0.6
        }
    }
}
