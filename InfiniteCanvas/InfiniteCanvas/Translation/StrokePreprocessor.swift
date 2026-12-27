import CoreGraphics
import Foundation
import UIKit

/// Scale- and translation-invariant online trajectory descriptor for a handwritten word or token.
/// Combines resampled stroke order/coordinates, tangent direction distribution, and Arabic diacritic topology.
struct StrokeSignature: Codable, Equatable, Hashable, Sendable {
    static let trajectoryPointCount = 32
    static let directionBinCount = 8

    /// Flattened `(x0, y0, x1, y1, ...)` normalized to `[0, 1] × [0, 1]` in chronological drawing order.
    var trajectory: [Float]
    /// 8-bin 45° tangent direction histogram, L1-normalized.
    var directionHistogram: [Float]
    /// Number of primary letter-body strokes.
    var mainStrokeCount: Int
    /// Number of diacritic / dot strokes (`نقاط`, hamza, taa/kaf bars, i/j dots).
    var diacriticCount: Int
    /// Balance of diacritics above (`+1`) vs below (`-1`) the main body's vertical center, in `[-1, 1]`.
    var diacriticVerticalBalance: Float
    /// Width divided by height of the deskewed token bounding box.
    var aspectRatio: Float
    /// Net horizontal pen movement divided by total path length (`< 0` indicates RTL Arabic stroke flow, `> 0` LTR).
    var netHorizontalFlow: Float

    /// Computes a combined visual + online-kinematic distance against `other` (`0` = identical, `< 0.24` = strong match).
    func distance(to other: StrokeSignature) -> Double {
        let dtw = Self.bandedDTW(trajectory, other.trajectory, band: 4)
        var histDiff: Float = 0
        let bins = min(directionHistogram.count, other.directionHistogram.count)
        for i in 0..<bins {
            histDiff += abs(directionHistogram[i] - other.directionHistogram[i])
        }
        let mainDiff = Double(abs(mainStrokeCount - other.mainStrokeCount)) / Double(max(mainStrokeCount, other.mainStrokeCount, 1))
        let dotDiff = Double(abs(diacriticCount - other.diacriticCount)) / Double(max(diacriticCount, other.diacriticCount, 2))
        let balanceDiff = Double(abs(diacriticVerticalBalance - other.diacriticVerticalBalance)) * 0.5
        let logAspectDiff = abs(log(Double(max(aspectRatio, 0.15))) - log(Double(max(other.aspectRatio, 0.15))))
        let flowDiff = Double(abs(netHorizontalFlow - other.netHorizontalFlow)) * 0.5

        return dtw * 0.44
            + Double(histDiff) * 0.16
            + mainDiff * 0.10
            + dotDiff * 0.12
            + balanceDiff * 0.06
            + min(logAspectDiff, 1.5) * 0.07
            + flowDiff * 0.05
    }

    /// Sakoe-Chiba banded Dynamic Time Warping distance normalized by path length.
    private static func bandedDTW(_ a: [Float], _ b: [Float], band: Int) -> Double {
        let n = a.count / 2
        let m = b.count / 2
        guard n > 0, m > 0 else { return 1.0 }
        let radius = max(band, abs(n - m))
        let inf = Float.greatestFiniteMagnitude * 0.25
        var prev = [Float](repeating: inf, count: m + 1)
        var curr = [Float](repeating: inf, count: m + 1)
        prev[0] = 0

        for i in 1...n {
            curr[0] = inf
            let ax = a[(i - 1) * 2]
            let ay = a[(i - 1) * 2 + 1]
            let jStart = max(1, i - radius)
            let jEnd = min(m, i + radius)
            if jStart > 1 { curr[jStart - 1] = inf }
            for j in jStart...jEnd {
                let dx = ax - b[(j - 1) * 2]
                let dy = ay - b[(j - 1) * 2 + 1]
                let cost = sqrt(dx * dx + dy * dy)
                let bestPrev = min(prev[j], min(curr[j - 1], prev[j - 1]))
                curr[j] = cost + bestPrev
            }
            if jEnd < m { curr[jEnd + 1] = inf }
            swap(&prev, &curr)
        }
        return Double(prev[m]) / Double(max(n, m))
    }
}

/// Preprocessed geometric analysis and normalized multi-view images of handwritten strokes.
struct PreprocessedHandwriting: Sendable {
    struct WordCluster: Sendable {
        let index: Int
        let box: CGRect
        let signature: StrokeSignature
        let likelyArabicFlow: Bool
        let likelySymbolOrLatin: Bool
        let strokeIndices: [Int]
    }

    struct LineGroup: Sendable {
        let box: CGRect
        let slantRadians: CGFloat
        let clusters: [WordCluster]
        let hasMixedScriptClusters: Bool
    }

    let originalBox: CGRect
    let dominantColor: RGBAColor
    let averageSlantRadians: CGFloat
    let lines: [LineGroup]
    let fullSignature: StrokeSignature
    /// Primary deskewed, loop-preserving normalized render.
    let primaryImage: CGImage
    /// Jitter-smoothed thin-stroke render that separates cramped Arabic teeth (`س/ش/ينطق`).
    let smoothedImage: CGImage?
    /// Un-deskewed normalized render kept when slant is non-trivial so vertical notations never regress.
    let rawImage: CGImage?
    /// Isolated per-cluster crops generated only when a line mixes RTL Arabic with LTR formulas/English or extreme size shifts.
    let isolatedClusterImages: [(lineIndex: Int, clusterIndex: Int, image: CGImage, cluster: WordCluster)]
}

/// Online stroke preprocessor: associates delayed Arabic diacritics (`نقاط`) with letter bodies, estimates
/// baseline slant via main-body regression, segments lines and mixed-script word clusters, extracts online
/// DTW signatures, and renders loop-preserving normalized images.
enum StrokePreprocessor {
    private struct WorldStroke {
        let originalIndex: Int
        var points: [CGPoint]
        var pressures: [CGFloat]
        var box: CGRect
        let pathLength: CGFloat
        let dxSum: CGFloat
        let color: RGBAColor
        var isDiacritic: Bool = false
        var attachedToMainIndex: Int?
    }

    /// Computes a fast 64-bit FNV-1a digest identifying a set of pen strokes and their current geometry.
    static func digest(of elements: [BoardElement], learningRevision: UInt64) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211

        func mix(_ value: UInt64) {
            hash ^= value
            hash &*= prime
        }
        func mixFloat(_ value: CGFloat) {
            mix(UInt64(bitPattern: Int64((value * 100).rounded())))
        }

        mix(learningRevision)
        for element in elements where element.isPenStroke {
            let uuidBytes = withUnsafeBytes(of: element.id.uuid) { Array($0) }
            for b in uuidBytes { mix(UInt64(b)) }
            mixFloat(element.frame.origin.x)
            mixFloat(element.frame.origin.y)
            mixFloat(element.frame.size.width)
            mixFloat(element.frame.size.height)
            mixFloat(element.rotation)
            mix(UInt64(element.points.count))
            if let first = element.points.first {
                mixFloat(first.x)
                mixFloat(first.y)
            }
            if let last = element.points.last {
                mixFloat(last.x)
                mixFloat(last.y)
            }
        }
        return hash
    }

    /// Builds a `StrokeSignature` directly from raw `BoardElement` pen strokes.
    static func signature(of elements: [BoardElement]) -> StrokeSignature? {
        let strokes = extractWorldStrokes(from: elements)
        guard !strokes.isEmpty else { return nil }
        var classified = strokes
        classifyAndAttachDiacritics(&classified)
        let angle = estimateSlant(of: classified)
        let deskewed = rotateStrokes(classified, by: -angle)
        return buildSignature(for: deskewed)
    }

    /// Runs the full online stroke analysis and multi-view normalized rasterization pipeline.
    static func process(_ elements: [BoardElement]) -> PreprocessedHandwriting? {
        var worldStrokes = extractWorldStrokes(from: elements)
        guard !worldStrokes.isEmpty else { return nil }

        let origBox = unionBox(of: worldStrokes)
        let dominantColor = computeDominantColor(of: worldStrokes)

        // 1. Separate primary letter bodies from diacritics (`نقاط`, hamzas, taa/kaf bars) and link them.
        classifyAndAttachDiacritics(&worldStrokes)

        // 2. Global slant check & coarse line splitting.
        let globalSlant = estimateSlant(of: worldStrokes)
        let roughlyLevel = abs(globalSlant) > 0.02 ? rotateStrokes(worldStrokes, by: -globalSlant) : worldStrokes
        let lineStrokeIndices = splitIntoLines(roughlyLevel)

        // 3. Per-line refined baseline deskewing, orphan-dot clamping, and word/script clustering.
        var normalizedAllStrokes: [WorldStroke] = []
        var lineGroups: [PreprocessedHandwriting.LineGroup] = []
        var currentYCursor: CGFloat = 0
        var totalSlantWeight: CGFloat = 0
        var weightedSlantSum: CGFloat = 0

        var perLineNormalizedStrokes: [[WorldStroke]] = []

        for indices in lineStrokeIndices {
            let rawLineStrokes = indices.map { worldStrokes[$0] }
            let lineSlant = estimateSlant(of: rawLineStrokes)
            var deskewedLine = abs(lineSlant) > 0.018 ? rotateStrokes(rawLineStrokes, by: -lineSlant) : rawLineStrokes
            reattachAndClampDriftedDiacritics(&deskewedLine)

            let bodyHeights = deskewedLine.filter { !$0.isDiacritic }.map { max($0.box.height, 4) }.sorted()
            let medianBodyH = bodyHeights.isEmpty ? max(unionBox(of: deskewedLine).height, 18) : bodyHeights[bodyHeights.count / 2]

            // Normalize each line to a canonical world height of ~96 units so multi-line notes with varying scale read uniformly.
            let targetBodyH: CGFloat = 64
            let scale = min(max(targetBodyH / max(medianBodyH, 4), 0.2), 14)
            let lineBoxBeforeScale = unionBox(of: deskewedLine)
            var scaledLine = deskewedLine.map { stroke -> WorldStroke in
                var s = stroke
                s.points = stroke.points.map {
                    CGPoint(
                        x: ($0.x - lineBoxBeforeScale.minX) * scale,
                        y: ($0.y - lineBoxBeforeScale.minY) * scale + currentYCursor
                    )
                }
                s.box = pointsBox(s.points)
                return s
            }
            classifyAndAttachDiacritics(&scaledLine)

            let scaledLineBox = unionBox(of: scaledLine)
            currentYCursor = scaledLineBox.maxY + targetBodyH * 0.85

            let clusters = clusterWords(in: scaledLine)
            let arabicClusters = clusters.filter(\.likelyArabicFlow).count
            let latinClusters = clusters.filter(\.likelySymbolOrLatin).count
            let hasMixed = (arabicClusters > 0 && latinClusters > 0) || clusters.count >= 2 && hasLargeHeightVariance(clusters)

            let weight = CGFloat(rawLineStrokes.count)
            weightedSlantSum += lineSlant * weight
            totalSlantWeight += weight

            lineGroups.append(PreprocessedHandwriting.LineGroup(
                box: scaledLineBox,
                slantRadians: lineSlant,
                clusters: clusters,
                hasMixedScriptClusters: hasMixed
            ))
            perLineNormalizedStrokes.append(scaledLine)
            normalizedAllStrokes.append(contentsOf: scaledLine)
        }

        let avgSlant = totalSlantWeight > 0 ? (weightedSlantSum / totalSlantWeight) : globalSlant
        let fullSig = buildSignature(for: normalizedAllStrokes)

        // 4. Render crisp normalized multi-view images.
        guard let primaryImage = renderNormalizedImage(
            strokes: normalizedAllStrokes,
            strokeWidthRatio: 0.070,
            smoothPasses: 2
        ) else {
            return nil
        }

        let smoothedImage = renderNormalizedImage(
            strokes: normalizedAllStrokes,
            strokeWidthRatio: 0.054,
            smoothPasses: 7
        )

        let rawImage: CGImage? = abs(avgSlant) > 0.045
            ? renderNormalizedImage(strokes: worldStrokes, strokeWidthRatio: 0.068, smoothPasses: 1)
            : nil

        // 5. Render isolated word-cluster crops ONLY when mixed RTL/LTR script or extreme size variation is detected.
        var isolated: [(lineIndex: Int, clusterIndex: Int, image: CGImage, cluster: PreprocessedHandwriting.WordCluster)] = []
        for (lIdx, group) in lineGroups.enumerated() where group.hasMixedScriptClusters && group.clusters.count <= 14 {
            let lineStrokes = perLineNormalizedStrokes[lIdx]
            for cluster in group.clusters {
                let subStrokes = cluster.strokeIndices.compactMap { idx in
                    idx < lineStrokes.count ? lineStrokes[idx] : nil
                }
                guard !subStrokes.isEmpty,
                      let crop = renderNormalizedImage(strokes: subStrokes, strokeWidthRatio: 0.072, smoothPasses: 3) else {
                    continue
                }
                isolated.append((lIdx, cluster.index, crop, cluster))
            }
        }

        return PreprocessedHandwriting(
            originalBox: origBox,
            dominantColor: dominantColor,
            averageSlantRadians: avgSlant,
            lines: lineGroups,
            fullSignature: fullSig,
            primaryImage: primaryImage,
            smoothedImage: smoothedImage,
            rawImage: rawImage,
            isolatedClusterImages: isolated
        )
    }

    // MARK: Step 1 — Extraction & Diacritic Attachment

    private static func extractWorldStrokes(from elements: [BoardElement]) -> [WorldStroke] {
        var result: [WorldStroke] = []
        result.reserveCapacity(elements.count)
        for (idx, element) in elements.enumerated() where element.isPenStroke && !element.points.isEmpty {
            var pts: [CGPoint] = []
            var prs: [CGFloat] = []
            pts.reserveCapacity(element.points.count)
            prs.reserveCapacity(element.points.count)
            for p in element.points {
                let w = CanvasGeometry.worldPoint(fromLocal: p.point, in: element)
                guard w.x.isFinite, w.y.isFinite else { continue }
                pts.append(w)
                prs.append(p.pressure.isFinite ? min(max(p.pressure, 0.35), 1.5) : 1.0)
            }
            guard !pts.isEmpty else { continue }
            var length: CGFloat = 0
            var dxSum: CGFloat = 0
            if pts.count > 1 {
                for i in 1..<pts.count {
                    length += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
                    dxSum += (pts[i].x - pts[i - 1].x)
                }
            }
            result.append(WorldStroke(
                originalIndex: idx,
                points: pts,
                pressures: prs,
                box: pointsBox(pts),
                pathLength: length,
                dxSum: dxSum,
                color: element.style.stroke
            ))
        }
        return result
    }

    private static func computeDominantColor(of strokes: [WorldStroke]) -> RGBAColor {
        guard let first = strokes.first else { return Palette.ink }
        var weights: [RGBAColor: CGFloat] = [:]
        for s in strokes {
            weights[s.color, default: 0] += max(s.pathLength, 6)
        }
        return weights.max(by: { $0.value < $1.value })?.key ?? first.color
    }

    private static func classifyAndAttachDiacritics(_ strokes: inout [WorldStroke]) {
        guard strokes.count >= 2 else { return }
        let diagonals = strokes.map { hypot($0.box.width, $0.box.height) }.sorted()
        let lengths = strokes.map(\.pathLength).sorted()
        // Use the 65th percentile so multi-dot strokes don't pull the median down to dot size!
        let refIndex = min(Int(Double(strokes.count - 1) * 0.68), strokes.count - 1)
        let refDiag = max(diagonals[refIndex], 8)
        let refLen = max(lengths[refIndex], 10)

        for i in strokes.indices {
            let diag = hypot(strokes[i].box.width, strokes[i].box.height)
            let isSmallDot = strokes[i].points.count <= 4 && diag < refDiag * 0.36
            let isShortMark = diag < refDiag * 0.42 && strokes[i].pathLength < refLen * 0.40
            strokes[i].isDiacritic = isSmallDot || isShortMark
            strokes[i].attachedToMainIndex = nil
        }

        // Guarantee at least one non-diacritic anchor stroke.
        if strokes.allSatisfy(\.isDiacritic), let largestIdx = strokes.indices.max(by: { strokes[$0].pathLength < strokes[$1].pathLength }) {
            strokes[largestIdx].isDiacritic = false
        }

        let mainIndices = strokes.indices.filter { !strokes[$0].isDiacritic }
        guard !mainIndices.isEmpty else { return }

        for i in strokes.indices where strokes[i].isDiacritic {
            let dotCenter = CGPoint(x: strokes[i].box.midX, y: strokes[i].box.midY)
            var bestMain: Int?
            var bestCost = CGFloat.greatestFiniteMagnitude
            for m in mainIndices {
                let mBox = strokes[m].box
                let dx: CGFloat
                if dotCenter.x < mBox.minX {
                    dx = mBox.minX - dotCenter.x
                } else if dotCenter.x > mBox.maxX {
                    dx = dotCenter.x - mBox.maxX
                } else {
                    dx = 0
                }
                let dy: CGFloat
                if dotCenter.y < mBox.minY {
                    dy = mBox.minY - dotCenter.y
                } else if dotCenter.y > mBox.maxY {
                    dy = dotCenter.y - mBox.maxY
                } else {
                    dy = 0
                }
                // Horizontal alignment matters 2.4x more than vertical distance for Arabic dots (`نقاط` sit above/below the letter body).
                // Chronological proximity (written right after the body) gets a slight bonus.
                let orderGap = CGFloat(min(abs(i - m), 8)) * 1.2
                let cost = dx * 2.4 + dy * 0.85 + orderGap
                if cost < bestCost {
                    bestCost = cost
                    bestMain = m
                }
            }
            strokes[i].attachedToMainIndex = bestMain
        }
    }

    /// Gently pulls severely misplaced/floating diacritic dots toward their parent body's vertical band so OCR line boxes include them.
    private static func reattachAndClampDriftedDiacritics(_ strokes: inout [WorldStroke]) {
        classifyAndAttachDiacritics(&strokes)
        let bodyHeights = strokes.filter { !$0.isDiacritic }.map { max($0.box.height, 6) }.sorted()
        guard !bodyHeights.isEmpty else { return }
        let refH = bodyHeights[bodyHeights.count / 2]
        let maxVerticalDrift = refH * 1.15

        for i in strokes.indices where strokes[i].isDiacritic {
            guard let parentIdx = strokes[i].attachedToMainIndex, parentIdx < strokes.count else { continue }
            let pBox = strokes[parentIdx].box
            let dotMid = CGPoint(x: strokes[i].box.midX, y: strokes[i].box.midY)
            var shiftY: CGFloat = 0
            if dotMid.y < pBox.minY - maxVerticalDrift {
                shiftY = (pBox.minY - maxVerticalDrift - dotMid.y) * 0.65
            } else if dotMid.y > pBox.maxY + maxVerticalDrift {
                shiftY = (pBox.maxY + maxVerticalDrift - dotMid.y) * 0.65
            }
            var shiftX: CGFloat = 0
            let maxHorizDrift = refH * 0.75
            if dotMid.x < pBox.minX - maxHorizDrift {
                shiftX = (pBox.minX - maxHorizDrift - dotMid.x) * 0.55
            } else if dotMid.x > pBox.maxX + maxHorizDrift {
                shiftX = (pBox.maxX + maxHorizDrift - dotMid.x) * 0.55
            }
            if abs(shiftX) > 0.5 || abs(shiftY) > 0.5 {
                strokes[i].points = strokes[i].points.map { CGPoint(x: $0.x + shiftX, y: $0.y + shiftY) }
                strokes[i].box = pointsBox(strokes[i].points)
            }
        }
    }

    // MARK: Step 2 — Robust Baseline Slant Estimation & Deskewing

    /// Estimates baseline tilt in radians (`[-0.48, +0.48]`, up to ~27.5°) using main-body lower-mid centroids
    /// so floating Arabic dots above/below words never bias the baseline slope.
    static func estimateSlant(of elements: [BoardElement]) -> CGFloat {
        var world = extractWorldStrokes(from: elements)
        classifyAndAttachDiacritics(&world)
        return estimateSlant(of: world)
    }

    private static func estimateSlant(of strokes: [WorldStroke]) -> CGFloat {
        let bodies = strokes.filter { !$0.isDiacritic }
        guard bodies.count >= 2 else {
            // Single long cursive stroke: check internal horizontal baseline regression if wide enough.
            if let single = bodies.first, single.points.count >= 16, single.box.width > single.box.height * 2.4 {
                return singleStrokeSlant(single)
            }
            return 0
        }

        let box = unionBox(of: bodies)
        guard box.width > box.height * 1.15 else { return 0 }

        // Anchor each body near its baseline (`minY + 0.68 * height`), weighted by stroke width/length.
        let anchors: [(x: CGFloat, y: CGFloat, w: CGFloat)] = bodies.map { s in
            (s.box.midX, s.box.minY + s.box.height * 0.68, max(s.box.width, sqrt(s.pathLength)))
        }.sorted { $0.x < $1.x }

        // Guard against multi-line blocks masquerading as a steep slant: check vertical spread relative to body height.
        let medH = bodies.map { max($0.box.height, 4) }.sorted()[bodies.count / 2]
        let totalW = anchors.reduce(0) { $0 + $1.w }
        guard totalW > 0 else { return 0 }
        let meanX = anchors.reduce(0) { $0 + $1.x * $1.w } / totalW
        let meanY = anchors.reduce(0) { $0 + $1.y * $1.w } / totalW

        var cov: CGFloat = 0
        var varX: CGFloat = 0
        for a in anchors {
            let dx = a.x - meanX
            let dy = a.y - meanY
            cov += a.w * dx * dy
            varX += a.w * dx * dx
        }
        guard varX > 1 else { return 0 }
        let slope = cov / varX

        // Compute residual MAD around the fitted line; if residuals exceed 1.65 * medianBodyHeight, this is multi-line, not a single slanted line.
        let residuals = anchors.map { abs(($0.y - meanY) - slope * ($0.x - meanX)) }.sorted()
        let medianResidual = residuals[residuals.count / 2]
        if medianResidual > medH * 1.45 {
            return 0
        }

        let angle = atan(slope)
        let maxAngle = 27.5 * CGFloat.pi / 180
        let minAngle = 1.2 * CGFloat.pi / 180
        guard abs(angle) >= minAngle, abs(angle) <= maxAngle else { return 0 }
        return angle
    }

    private static func singleStrokeSlant(_ stroke: WorldStroke) -> CGFloat {
        let pts = stroke.points
        let n = CGFloat(pts.count)
        let mx = pts.reduce(0) { $0 + $1.x } / n
        let my = pts.reduce(0) { $0 + $1.y } / n
        var cov: CGFloat = 0
        var vx: CGFloat = 0
        for p in pts {
            cov += (p.x - mx) * (p.y - my)
            vx += (p.x - mx) * (p.x - mx)
        }
        guard vx > 1 else { return 0 }
        let angle = atan(cov / vx)
        let maxAngle = 24 * CGFloat.pi / 180
        return abs(angle) > (1.5 * .pi / 180) && abs(angle) <= maxAngle ? angle : 0
    }

    private static func rotateStrokes(_ strokes: [WorldStroke], by angle: CGFloat) -> [WorldStroke] {
        guard abs(angle) > 0.001, !strokes.isEmpty else { return strokes }
        let box = unionBox(of: strokes)
        let pivot = CGPoint(x: box.midX, y: box.midY)
        return strokes.map { s in
            var copy = s
            copy.points = s.points.map { CanvasGeometry.rotate($0, by: angle, around: pivot) }
            copy.box = pointsBox(copy.points)
            return copy
        }
    }

    // MARK: Step 3 — Line & Word/Script Segmentation

    private static func splitIntoLines(_ strokes: [WorldStroke]) -> [[Int]] {
        let mainIndices = strokes.indices.filter { !strokes[$0].isDiacritic }
        guard mainIndices.count >= 2 else {
            return [Array(strokes.indices)]
        }

        let sortedMains = mainIndices.sorted { strokes[$0].box.midY < strokes[$1].box.midY }
        let heights = sortedMains.map { max(strokes[$0].box.height, 6) }.sorted()
        let medianH = heights[heights.count / 2]

        var lineMainGroups: [[Int]] = [[sortedMains[0]]]
        var lineVerticalSpans: [ClosedRange<CGFloat>] = [
            strokes[sortedMains[0]].box.minY...strokes[sortedMains[0]].box.maxY
        ]

        for idx in sortedMains.dropFirst() {
            let box = strokes[idx].box
            let currentSpan = lineVerticalSpans[lineVerticalSpans.count - 1]
            let overlap = min(currentSpan.upperBound, box.maxY) - max(currentSpan.lowerBound, box.minY)
            let centerGap = box.midY - (currentSpan.lowerBound + currentSpan.upperBound) * 0.5
            if overlap > -medianH * 0.25 && centerGap < medianH * 1.15 {
                lineMainGroups[lineMainGroups.count - 1].append(idx)
                lineVerticalSpans[lineVerticalSpans.count - 1] =
                    min(currentSpan.lowerBound, box.minY)...max(currentSpan.upperBound, box.maxY)
            } else {
                lineMainGroups.append([idx])
                lineVerticalSpans.append(box.minY...box.maxY)
            }
        }

        guard lineMainGroups.count > 1 else {
            return [Array(strokes.indices)]
        }

        var mainToLine: [Int: Int] = [:]
        for (lineIdx, group) in lineMainGroups.enumerated() {
            for m in group { mainToLine[m] = lineIdx }
        }

        var fullLines = Array(repeating: [Int](), count: lineMainGroups.count)
        for i in strokes.indices {
            if let lineIdx = mainToLine[i] {
                fullLines[lineIdx].append(i)
            } else if let attached = strokes[i].attachedToMainIndex, let lineIdx = mainToLine[attached] {
                fullLines[lineIdx].append(i)
            } else {
                // Fallback: assign to closest line center vertically.
                let midY = strokes[i].box.midY
                let bestLine = lineVerticalSpans.indices.min { a, b in
                    let ca = (lineVerticalSpans[a].lowerBound + lineVerticalSpans[a].upperBound) * 0.5
                    let cb = (lineVerticalSpans[b].lowerBound + lineVerticalSpans[b].upperBound) * 0.5
                    return abs(midY - ca) < abs(midY - cb)
                } ?? 0
                fullLines[bestLine].append(i)
            }
        }
        // Preserve chronological order within each line.
        return fullLines.filter { !$0.isEmpty }.map { $0.sorted() }
    }

    private static func clusterWords(in lineStrokes: [WorldStroke]) -> [PreprocessedHandwriting.WordCluster] {
        guard !lineStrokes.isEmpty else { return [] }
        // Group each main stroke with its attached diacritics into an atomic glyph unit first.
        var units: [(indices: [Int], box: CGRect)] = []
        let mainIndices = lineStrokes.indices.filter { !lineStrokes[$0].isDiacritic }
        if mainIndices.isEmpty {
            let sig = buildSignature(for: lineStrokes)
            return [PreprocessedHandwriting.WordCluster(
                index: 0,
                box: unionBox(of: lineStrokes),
                signature: sig,
                likelyArabicFlow: sig.netHorizontalFlow < -0.05,
                likelySymbolOrLatin: sig.netHorizontalFlow > 0.08,
                strokeIndices: Array(lineStrokes.indices)
            )]
        }

        var mainMap: [Int: Int] = [:]
        for m in mainIndices {
            mainMap[m] = units.count
            units.append(([m], lineStrokes[m].box))
        }
        for i in lineStrokes.indices where lineStrokes[i].isDiacritic {
            if let parent = lineStrokes[i].attachedToMainIndex, let uIdx = mainMap[parent] {
                units[uIdx].indices.append(i)
                units[uIdx].box = units[uIdx].box.union(lineStrokes[i].box)
            } else {
                units.append(([i], lineStrokes[i].box))
            }
        }

        units.sort { $0.box.minX < $1.box.minX }
        let bodyHeights = mainIndices.map { max(lineStrokes[$0].box.height, 6) }.sorted()
        let refH = bodyHeights[bodyHeights.count / 2]
        let wordGapThreshold = max(refH * 0.36, 14)

        var mergedUnits: [(indices: [Int], box: CGRect)] = [units[0]]
        for unit in units.dropFirst() {
            let current = mergedUnits[mergedUnits.count - 1]
            let gap = unit.box.minX - current.box.maxX
            if gap <= wordGapThreshold {
                mergedUnits[mergedUnits.count - 1].indices.append(contentsOf: unit.indices)
                mergedUnits[mergedUnits.count - 1].box = current.box.union(unit.box)
            } else {
                mergedUnits.append(unit)
            }
        }

        return mergedUnits.enumerated().map { idx, item in
            let orderedIndices = item.indices.sorted()
            let subStrokes = orderedIndices.map { lineStrokes[$0] }
            let sig = buildSignature(for: subStrokes)
            // Arabic cursive words either flow net RTL (`netHorizontalFlow < -0.06`) or carry diacritic dots (`diacriticCount >= 1` with curved connected bodies).
            let likelyArabic = sig.netHorizontalFlow < -0.06 || (sig.diacriticCount >= 2 && sig.netHorizontalFlow < 0.12)
            let likelyLatinOrSymbol = !likelyArabic && (sig.netHorizontalFlow > 0.08 || (sig.diacriticCount == 0 && sig.mainStrokeCount >= 2))
            return PreprocessedHandwriting.WordCluster(
                index: idx,
                box: item.box,
                signature: sig,
                likelyArabicFlow: likelyArabic,
                likelySymbolOrLatin: likelyLatinOrSymbol,
                strokeIndices: orderedIndices
            )
        }
    }

    private static func hasLargeHeightVariance(_ clusters: [PreprocessedHandwriting.WordCluster]) -> Bool {
        let heights = clusters.map(\.box.height).filter { $0 > 4 }
        guard let minH = heights.min(), let maxH = heights.max(), minH > 0 else { return false }
        return (maxH / minH) > 1.85
    }

    // MARK: Step 4 — Online Trajectory Signature Builder

    private static func buildSignature(for strokes: [WorldStroke]) -> StrokeSignature {
        let box = unionBox(of: strokes)
        let w = max(box.width, 1)
        let h = max(box.height, 1)

        let mains = strokes.filter { !$0.isDiacritic }
        let dots = strokes.filter(\.isDiacritic)
        let trajectorySources = mains.isEmpty ? strokes : mains

        var poly: [CGPoint] = []
        var histogram = [Float](repeating: 0, count: StrokeSignature.directionBinCount)
        var totalLen: CGFloat = 0
        var netDX: CGFloat = 0

        for s in trajectorySources {
            for i in s.points.indices {
                let normPt = CGPoint(x: (s.points[i].x - box.minX) / w, y: (s.points[i].y - box.minY) / h)
                poly.append(normPt)
                if i > 0 {
                    let dx = s.points[i].x - s.points[i - 1].x
                    let dy = s.points[i].y - s.points[i - 1].y
                    let segLen = hypot(dx, dy)
                    if segLen > 0.001 {
                        totalLen += segLen
                        netDX += dx
                        var angle = atan2(dy, dx)
                        if angle < 0 { angle += 2 * .pi }
                        let bin = min(
                            Int((angle / (2 * .pi)) * CGFloat(StrokeSignature.directionBinCount)),
                            StrokeSignature.directionBinCount - 1
                        )
                        histogram[bin] += Float(segLen)
                    }
                }
            }
        }

        let histSum = histogram.reduce(0, +)
        if histSum > 0 {
            for i in histogram.indices { histogram[i] /= histSum }
        }

        let resampled = resampleNormalizedPolyline(poly, targetCount: StrokeSignature.trajectoryPointCount)
        var flat: [Float] = []
        flat.reserveCapacity(StrokeSignature.trajectoryPointCount * 2)
        for pt in resampled {
            flat.append(Float(min(max(pt.x, 0), 1)))
            flat.append(Float(min(max(pt.y, 0), 1)))
        }

        let bodyMidY: CGFloat
        if mains.isEmpty {
            bodyMidY = box.midY
        } else {
            let mBox = unionBox(of: mains)
            bodyMidY = mBox.midY
        }
        var dotBalanceAcc: Float = 0
        for d in dots {
            dotBalanceAcc += d.box.midY < bodyMidY ? 1.0 : -1.0
        }
        let dotBalance = dots.isEmpty ? 0 : (dotBalanceAcc / Float(dots.count))
        let flow = totalLen > 0 ? Float(min(max(netDX / totalLen, -1), 1)) : 0

        return StrokeSignature(
            trajectory: flat,
            directionHistogram: histogram,
            mainStrokeCount: mains.count,
            diacriticCount: dots.count,
            diacriticVerticalBalance: dotBalance,
            aspectRatio: Float(w / h),
            netHorizontalFlow: flow
        )
    }

    private static func resampleNormalizedPolyline(_ points: [CGPoint], targetCount: Int) -> [CGPoint] {
        guard let first = points.first else {
            return Array(repeating: CGPoint(x: 0.5, y: 0.5), count: targetCount)
        }
        if points.count == 1 {
            return Array(repeating: first, count: targetCount)
        }
        var cumulative: [CGFloat] = [0]
        cumulative.reserveCapacity(points.count)
        for i in 1..<points.count {
            let seg = hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
            cumulative.append(cumulative[i - 1] + seg)
        }
        let total = cumulative.last ?? 0
        guard total > 0.0001 else {
            return Array(repeating: first, count: targetCount)
        }

        var output: [CGPoint] = []
        output.reserveCapacity(targetCount)
        var cursor = 1
        for step in 0..<targetCount {
            let targetDist = total * CGFloat(step) / CGFloat(max(targetCount - 1, 1))
            while cursor < cumulative.count - 1 && cumulative[cursor] < targetDist {
                cursor += 1
            }
            let d0 = cumulative[cursor - 1]
            let d1 = cumulative[cursor]
            let span = d1 - d0
            let t = span > 0.00001 ? min(max((targetDist - d0) / span, 0), 1) : 0
            let p0 = points[cursor - 1]
            let p1 = points[cursor]
            output.append(CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
        }
        return output
    }

    // MARK: Step 5 — Loop-Preserving High-Contrast Rasterizer

    private static func renderNormalizedImage(
        strokes: [WorldStroke],
        strokeWidthRatio: CGFloat,
        smoothPasses: Int
    ) -> CGImage? {
        guard !strokes.isEmpty else { return nil }
        let box = unionBox(of: strokes)
        guard box.width.isFinite, box.height.isFinite else { return nil }

        let bodies = strokes.filter { !$0.isDiacritic }
        let heights = (bodies.isEmpty ? strokes : bodies).map { max($0.box.height, 6) }.sorted()
        let medianBodyHeight = heights[heights.count / 2]

        // Scale so median letter body height is ~84 px (sweet spot for Apple Vision CTC neural recognizer),
        // capped at 2048 px max dimension so sentence/paragraph latency stays well below 200–500 ms.
        let desiredScale = 84 / max(medianBodyHeight, 4)
        let maxDimensionScale = 1920 / max(box.width, box.height, 1)
        let minDimensionScale = 96 / max(min(max(box.height, 12), max(box.width, 12)), 1)
        let scale = min(max(min(desiredScale, maxDimensionScale), min(minDimensionScale, 0.45)), 14)

        let bodyPx = medianBodyHeight * scale
        let baseLineWidth = min(max(bodyPx * strokeWidthRatio, 2.3), 6.2)
        let marginPx = ceil(max(bodyPx * 0.55, 28))

        let pixelW = min(max(Int(ceil(box.width * scale + marginPx * 2)), 64), 2200)
        let pixelH = min(max(Int(ceil(box.height * scale + marginPx * 2)), 64), 2200)

        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        // CoreGraphics bitmap origin is bottom-left; flip Y so board coordinates render top-down!
        context.setFillColor(gray: 1.0, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

        context.translateBy(x: 0, y: CGFloat(pixelH))
        context.scaleBy(x: 1, y: -1)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(gray: 0.0, alpha: 1.0)
        context.setFillColor(gray: 0.0, alpha: 1.0)

        for stroke in strokes {
            var pts = stroke.points.map {
                CGPoint(
                    x: ($0.x - box.minX) * scale + marginPx,
                    y: ($0.y - box.minY) * scale + marginPx
                )
            }
            if !stroke.isDiacritic && smoothPasses > 0 && pts.count >= 5 {
                pts = taubinSmooth(pts, iterations: smoothPasses)
            }

            if pts.count == 1 || (stroke.isDiacritic && hypot(stroke.box.width, stroke.box.height) * scale < baseLineWidth * 1.45) {
                // Render dots crisply so Vision never loses faint or rapid single-tap `نقاط`.
                let mid = CGPoint(
                    x: (stroke.box.midX - box.minX) * scale + marginPx,
                    y: (stroke.box.midY - box.minY) * scale + marginPx
                )
                let dotRadius = max(baseLineWidth * 0.74, 2.2)
                context.fillEllipse(in: CGRect(
                    x: mid.x - dotRadius,
                    y: mid.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                ))
                continue
            }

            let path = CGMutablePath()
            path.move(to: pts[0])
            if pts.count == 2 {
                path.addLine(to: pts[1])
            } else {
                for i in 1..<pts.count {
                    let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) * 0.5, y: (pts[i - 1].y + pts[i].y) * 0.5)
                    path.addQuadCurve(to: mid, control: pts[i - 1])
                }
                if let last = pts.last {
                    path.addLine(to: last)
                }
            }
            // Damp extreme pressure spikes so loops in `م/و/ف/ق/ع/ه` never blot shut!
            let avgPressure = stroke.pressures.reduce(0, +) / CGFloat(max(stroke.pressures.count, 1))
            let dampedFactor = 0.85 + 0.25 * min(max(avgPressure, 0.5), 1.25)
            context.setLineWidth(stroke.isDiacritic ? max(baseLineWidth * 1.08, 2.5) : baseLineWidth * dampedFactor)
            context.addPath(path)
            context.strokePath()
        }

        return context.makeImage()
    }

    private static func taubinSmooth(_ points: [CGPoint], iterations: Int) -> [CGPoint] {
        guard points.count >= 4 else { return points }
        var current = points
        var scratch = points
        let last = points.count - 1
        for _ in 0..<iterations {
            for weight in [CGFloat(0.46), CGFloat(-0.48)] {
                scratch[0] = current[0]
                scratch[last] = current[last]
                for i in 1..<last {
                    let mx = (current[i - 1].x + current[i + 1].x) * 0.5
                    let my = (current[i - 1].y + current[i + 1].y) * 0.5
                    scratch[i] = CGPoint(
                        x: current[i].x + (mx - current[i].x) * weight,
                        y: current[i].y + (my - current[i].y) * weight
                    )
                }
                swap(&current, &scratch)
            }
        }
        return current
    }

    // MARK: Geometry Helpers

    private static func pointsBox(_ points: [CGPoint]) -> CGRect {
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

    private static func unionBox(of strokes: [WorldStroke]) -> CGRect {
        guard let first = strokes.first else { return .zero }
        var box = first.box
        for s in strokes.dropFirst() {
            box = box.union(s.box)
        }
        return box
    }
}
