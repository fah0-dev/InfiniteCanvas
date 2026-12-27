import CoreGraphics
import Foundation

/// Uniform 2D spatial hash grid (`512 × 512` world units per cell) that accelerates hit-testing,
/// erasing and viewport queries on dense boards with thousands of strokes.
struct SpatialIndex {
    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }

    static let cellSize: CGFloat = 512
    private var buckets: [Cell: [Int]] = [:]

    init(elements: [BoardElement]) {
        buckets.reserveCapacity(max(elements.count / 4, 16))
        for (index, element) in elements.enumerated() {
            let margin = element.style.strokeWidth * 0.75 + 8
            let box = CanvasGeometry.boundingBox(of: element).insetBy(dx: -margin, dy: -margin)
            guard let range = Self.cellRange(for: box) else { continue }
            for cx in range.minX...range.maxX {
                for cy in range.minY...range.maxY {
                    buckets[Cell(x: cx, y: cy), default: []].append(index)
                }
            }
        }
    }

    /// Candidate element indices whose cell overlaps `worldRect`, sorted in ascending z-order.
    func candidateIndices(in worldRect: CGRect) -> [Int] {
        guard let range = Self.cellRange(for: worldRect) else { return [] }
        if range.minX == range.maxX, range.minY == range.maxY {
            return buckets[Cell(x: range.minX, y: range.minY)] ?? []
        }
        var seen = Set<Int>()
        for cx in range.minX...range.maxX {
            for cy in range.minY...range.maxY {
                if let list = buckets[Cell(x: cx, y: cy)] {
                    seen.formUnion(list)
                }
            }
        }
        return seen.sorted()
    }

    private static func cellRange(for rect: CGRect) -> (minX: Int, maxX: Int, minY: Int, maxY: Int)? {
        guard !rect.isNull, !rect.isEmpty,
              rect.minX.isFinite, rect.minY.isFinite,
              rect.maxX.isFinite, rect.maxY.isFinite else { return nil }
        let minX = Int(floor(rect.minX / cellSize))
        let maxX = Int(floor(rect.maxX / cellSize))
        let minY = Int(floor(rect.minY / cellSize))
        let maxY = Int(floor(rect.maxY / cellSize))
        // Cap huge elements so a giant background frame never floods thousands of cells.
        guard (maxX - minX) <= 64, (maxY - minY) <= 64 else {
            return (minX, min(maxX, minX + 64), minY, min(maxY, minY + 64))
        }
        return (minX, maxX, minY, maxY)
    }
}
