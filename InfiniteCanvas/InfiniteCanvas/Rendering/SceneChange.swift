import CoreGraphics

/// What has to be repainted to get from one list of elements to another. Writing or erasing a letter
/// touches a small area, and only that area is painted again.
enum SceneChange: Equatable {
    case nothing
    case areas([CGRect])
    case everything

    static func between(_ old: [BoardElement], _ new: [BoardElement]) -> SceneChange {
        // Skip what is the same at both ends. Unchanged elements share their storage, so comparing
        // them is cheap no matter how long the strokes are.
        var start = 0
        while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
        var oldEnd = old.count
        var newEnd = new.count
        while oldEnd > start, newEnd > start, old[oldEnd - 1] == new[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        if start == oldEnd, start == newEnd { return .nothing }

        let removed = old[start..<oldEnd]
        let added = new[start..<newEnd]
        if removed.count == added.count {
            return edited(from: removed, to: added)
        }
        // A pure removal (erasing) or a pure insertion (writing, pasting, undoing an erase).
        let isRemoval = removed.count > added.count
        guard let extra = isRemoval ? extras(in: removed, comparedTo: added) : extras(in: added, comparedTo: removed) else {
            return .everything
        }
        let longer = isRemoval ? old : new
        if separatesMarkerPasses(extra, in: longer) { return .everything }
        return .areas(extra.map { BoardRenderer.paintedBounds(of: longer[$0]) })
    }

    private static func edited(from old: ArraySlice<BoardElement>, to new: ArraySlice<BoardElement>) -> SceneChange {
        var areas: [CGRect] = []
        for (before, after) in zip(old, new) where before != after {
            guard before.id == after.id else { return .everything }
            if (before.isHighlighterStroke || after.isHighlighterStroke), !isSameMarker(before, after) {
                return .everything
            }
            areas.append(BoardRenderer.paintedBounds(of: before))
            areas.append(BoardRenderer.paintedBounds(of: after))
        }
        return .areas(areas)
    }

    /// Indices of the elements `long` has on top of `short`, or `nil` when more than that changed.
    private static func extras(in long: ArraySlice<BoardElement>, comparedTo short: ArraySlice<BoardElement>) -> [Int]? {
        var result: [Int] = []
        var other = short.startIndex
        for index in long.indices {
            if other < short.endIndex, long[index] == short[other] {
                other += 1
            } else {
                result.append(index)
            }
        }
        return other == short.endIndex ? result : nil
    }

    /// Passes of one marker that follow each other are blended as one sheet, so something appearing
    /// or disappearing between two of them changes how they look along their whole length.
    private static func separatesMarkerPasses(_ indices: [Int], in elements: [BoardElement]) -> Bool {
        var position = 0
        while position < indices.count {
            let first = indices[position]
            var last = first
            while position + 1 < indices.count, indices[position + 1] == last + 1 {
                position += 1
                last = indices[position]
            }
            position += 1
            guard first > 0, last + 1 < elements.count else { continue }
            let before = elements[first - 1]
            if isSameMarker(before, elements[last + 1]),
               !elements[first...last].allSatisfy({ isSameMarker(before, $0) }) {
                return true
            }
        }
        return false
    }

    static func isSameMarker(_ a: BoardElement, _ b: BoardElement) -> Bool {
        a.isHighlighterStroke && b.isHighlighterStroke
            && a.style.stroke == b.style.stroke && a.style.opacity == b.style.opacity
    }
}
