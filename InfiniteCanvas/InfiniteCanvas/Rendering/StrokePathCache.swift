import CoreGraphics
import Foundation

/// Ready-to-stroke paths for ink, so a stroke is turned into paths once instead of on every repaint.
///
/// Paths are kept per level of detail: when the board is zoomed out, points that would land closer
/// together than half a screen point are left out.
final class StrokePathCache: @unchecked Sendable {
    static let shared = StrokePathCache()

    final class Ink {
        struct Part {
            /// Share of the stroke's width this part is drawn with.
            let width: CGFloat
            let path: CGPath
        }

        fileprivate let points: [InkPoint]
        let parts: [Part]

        fileprivate init(points: [InkPoint], parts: [Part]) {
            self.points = points
            self.parts = parts
        }
    }

    private final class Key: NSObject {
        let id: UUID
        let level: Int

        init(id: UUID, level: Int) {
            self.id = id
            self.level = level
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(id)
            hasher.combine(level)
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return id == other.id && level == other.level
        }
    }

    /// `NSCache` is thread-safe and empties itself when the system runs low on memory.
    private let cache = NSCache<Key, Ink>()

    private init() {
        // Counted in points; roughly 30 MB of paths.
        cache.totalCostLimit = 1_000_000
    }

    /// `detail` is the number of screen points per world unit the ink is about to be painted at.
    func ink(for element: BoardElement, detail: CGFloat) -> Ink {
        let level = Int(floor(log2(min(max(detail, 1 / 64), 8))))
        let key = Key(id: element.id, level: level)
        // Comparing arrays that share storage, which is the normal case, takes constant time.
        if let cached = cache.object(forKey: key), cached.points == element.points {
            return cached
        }
        let points = Self.thinned(element.points, minimumDistance: 0.5 / pow(2, CGFloat(level + 1)))
        let parts = element.style.isHighlighter
            ? [Ink.Part(width: 1, path: Self.markerPath(points))]
            : Self.penParts(points, steps: level < -1 ? 4 : 16)
        let ink = Ink(points: element.points, parts: parts)
        cache.setObject(ink, forKey: key, cost: points.count)
        return ink
    }

    static func thinned(_ points: [InkPoint], minimumDistance: CGFloat) -> [InkPoint] {
        guard points.count > 2 else { return points }
        let limit = minimumDistance * minimumDistance
        var result = [points[0]]
        result.reserveCapacity(points.count)
        var last = points[0]
        for point in points[1..<(points.count - 1)] {
            let dx = point.x - last.x
            let dy = point.y - last.y
            if dx * dx + dy * dy >= limit {
                result.append(point)
                last = point
            }
        }
        result.append(points[points.count - 1])
        return result
    }

    /// Splits a pen stroke into parts of equal width. `steps` is the number of widths per unit of
    /// pressure. Neighbouring segments of one width form one continuous line, which is far cheaper
    /// to stroke than separate segments with a round cap at each end.
    private static func penParts(_ points: [InkPoint], steps: CGFloat) -> [Ink.Part] {
        guard points.count > 1 else { return [] }
        var paths: [Int: CGMutablePath] = [:]
        var current = -1
        for index in 1..<points.count {
            let a = points[index - 1]
            let b = points[index]
            let exact = (a.pressure + b.pressure) / 2 * steps
            var level = max(Int(exact.rounded()), 1)
            // Stay on the current width until the pressure has clearly left it.
            if current > 0, abs(exact - CGFloat(current)) < 0.75 { level = current }
            let path: CGMutablePath
            if let existing = paths[level] {
                path = existing
            } else {
                path = CGMutablePath()
                paths[level] = path
            }
            if level != current { path.move(to: a.point) }
            path.addLine(to: b.point)
            current = level
        }
        return paths.sorted { $0.key < $1.key }.map { Ink.Part(width: CGFloat($0.key) / steps, path: $0.value) }
    }

    private static func markerPath(_ points: [InkPoint]) -> CGPath {
        let path = CGMutablePath()
        guard points.count > 1 else { return path }
        path.move(to: points[0].point)
        for index in 1..<points.count {
            let previous = points[index - 1]
            let current = points[index]
            let middle = CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)
            path.addQuadCurve(to: middle, control: previous.point)
        }
        path.addLine(to: points[points.count - 1].point)
        return path
    }
}
