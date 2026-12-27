import CoreGraphics
import CoreText
import Foundation
import UIKit
import Vision
@testable import InfiniteCanvas

/// Deterministic synthetic handwriting stroke generator and CER/WER evaluator for empirical HTR benchmarking.
enum HandwritingBenchmarkSupport {
    struct DegradationProfile {
        var fontStyle: BoardFontStyle
        var baseFontSize: CGFloat = 54
        var penWidth: CGFloat = 3.6
        var color: RGBAColor = Palette.ink
        var slantDegrees: CGFloat = 0
        var jitter: CGFloat = 0.25
        var dotDrift: CGFloat = 0
        var scaleVariance: CGFloat = 0
        var shearX: CGFloat = 0
        var compressionX: CGFloat = 1.0
        var seed: UInt64 = 42

        static func cleanArabic(seed: UInt64 = 101) -> DegradationProfile {
            DegradationProfile(
                fontStyle: .arSubtitle,
                baseFontSize: 56,
                penWidth: 3.4,
                slantDegrees: 1.5,
                jitter: 0.22,
                dotDrift: 0.4,
                scaleVariance: 0.03,
                seed: seed
            )
        }

        static func cleanEnglish(seed: UInt64 = 202) -> DegradationProfile {
            DegradationProfile(
                fontStyle: .enNotes,
                baseFontSize: 62,
                penWidth: 3.4,
                slantDegrees: -1.5,
                jitter: 0.22,
                dotDrift: 0.3,
                scaleVariance: 0.03,
                seed: seed
            )
        }

        /// Simulates fast, sloppy, slanted, blotted Arabic/mixed handwriting (modeled after real user notes).
        static func messySlantedArabic(seed: UInt64 = 303) -> DegradationProfile {
            DegradationProfile(
                fontStyle: .arSubtitle,
                baseFontSize: 54,
                penWidth: 12.5,
                slantDegrees: -15.5,
                jitter: 0.72,
                dotDrift: 2.8,
                scaleVariance: 0.13,
                shearX: 0.16,
                compressionX: 0.92,
                seed: seed
            )
        }

        /// Idiosyncratic rapid personal shorthand style used for separated train vs held-out test adaptation benchmarks.
        static func personalRapidStyle(seed: UInt64) -> DegradationProfile {
            DegradationProfile(
                fontStyle: .arNotes,
                baseFontSize: 52,
                penWidth: 11.0,
                slantDegrees: -13.0 + CGFloat(Int(seed % 7) - 3) * 1.1,
                jitter: 0.85,
                dotDrift: 3.4,
                scaleVariance: 0.14,
                shearX: 0.24,
                compressionX: 0.82,
                seed: seed
            )
        }
    }

    private struct SeededRNG {
        var state: UInt64
        mutating func nextUnit() -> CGFloat {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let bits = (state >> 33) & 0xFFFF
            return CGFloat(bits) / CGFloat(0xFFFF)
        }
        mutating func nextSigned() -> CGFloat {
            nextUnit() * 2 - 1
        }
    }

    /// Converts `text` (including multi-line text) into authentic multi-stroke `[BoardElement]` pen strokes
    /// shaped with CoreText contextual Arabic ligatures and degraded with `profile`.
    static func synthesizeHandwriting(
        _ text: String,
        origin: CGPoint = CGPoint(x: 120, y: 180),
        profile: DegradationProfile
    ) -> [BoardElement] {
        BoardFontRegistry.registerBundledFonts()
        var rng = SeededRNG(state: max(profile.seed, 1))
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var allStrokes: [BoardElement] = []
        var cursorY = origin.y

        for lineText in lines {
            if lineText.trimmingCharacters(in: .whitespaces).isEmpty {
                cursorY += profile.baseFontSize * 1.35
                continue
            }
            let lineStrokes = synthesizeSingleLine(
                lineText,
                origin: CGPoint(x: origin.x, y: cursorY),
                profile: profile,
                rng: &rng
            )
            allStrokes.append(contentsOf: lineStrokes)
            cursorY += profile.baseFontSize * 1.55
        }
        return allStrokes
    }

    private static func synthesizeSingleLine(
        _ lineText: String,
        origin: CGPoint,
        profile: DegradationProfile,
        rng: inout SeededRNG
    ) -> [BoardElement] {
        // Use an Arabic-capable bundled font if the requested profile font lacks glyphs for mixed text.
        let effectiveStyle: BoardFontStyle
        if BoardFontRegistry.verifyGlyphSupport(for: lineText, style: profile.fontStyle).isFullySupported {
            effectiveStyle = profile.fontStyle
        } else {
            effectiveStyle = .arSubtitle
        }
        let uiFont = BoardFontRegistry.uiFont(for: effectiveStyle, size: profile.baseFontSize)
        let ctFont = uiFont as CTFont

        let paragraph = NSMutableParagraphStyle()
        let isRTL = TextLayout.isRightToLeft(lineText)
        paragraph.baseWritingDirection = isRTL ? .rightToLeft : .leftToRight

        let attrString = NSAttributedString(
            string: lineText,
            attributes: [.font: uiFont, .paragraphStyle: paragraph]
        )
        let ctLine = CTLineCreateWithAttributedString(attrString)
        guard let runs = CTLineGetGlyphRuns(ctLine) as? [CTRun] else { return [] }

        var rawSubpaths: [(points: [CGPoint], box: CGRect, isDot: Bool)] = []

        for run in runs {
            let glyphCount = CTRunGetGlyphCount(run)
            guard glyphCount > 0 else { continue }
            let runAttrs = CTRunGetAttributes(run) as NSDictionary
            let runUIFont = runAttrs[NSAttributedString.Key.font] as? UIFont
            let runFont: CTFont = runUIFont.map { $0 as CTFont } ?? ctFont

            var glyphs = [CGGlyph](repeating: 0, count: glyphCount)
            var positions = [CGPoint](repeating: .zero, count: glyphCount)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)

            for idx in 0..<glyphCount {
                let glyph = glyphs[idx]
                guard glyph != 0, let glyphPath = CTFontCreatePathForGlyph(runFont, glyph, nil) else { continue }
                let glyphPos = positions[idx]
                let localScaleY = 1.0 + rng.nextSigned() * profile.scaleVariance
                let localScaleX = profile.compressionX * (1.0 + rng.nextSigned() * (profile.scaleVariance * 0.5))

                let contours = flattenSubpaths(of: glyphPath)
                for contour in contours where contour.count >= 2 {
                    let transformed: [CGPoint] = contour.map { pt in
                        // Flip CoreText +Y-up into board +Y-down coordinates and apply shear/jitter.
                        let gx = pt.x * localScaleX + pt.y * profile.shearX
                        let gy = -pt.y * localScaleY
                        let wx = origin.x + glyphPos.x * profile.compressionX + gx + rng.nextSigned() * profile.jitter
                        let wy = origin.y + glyphPos.y + gy + rng.nextSigned() * profile.jitter
                        return CGPoint(x: wx, y: wy)
                    }
                    let box = CanvasGeometry.pointsBoundingBox(transformed)
                    let isSmallDot = hypot(box.width, box.height) < profile.baseFontSize * 0.24
                    var finalPts = transformed
                    if isSmallDot && profile.dotDrift > 0 {
                        let dx = rng.nextSigned() * profile.dotDrift
                        let dy = rng.nextSigned() * profile.dotDrift
                        finalPts = finalPts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                    }
                    rawSubpaths.append((finalPts, CanvasGeometry.pointsBoundingBox(finalPts), isSmallDot))
                }
            }
        }

        guard !rawSubpaths.isEmpty else { return [] }

        // Order strokes chronologically like a real writer:
        // RTL Arabic: right-to-left main bodies first, with each body's nearby diacritic dots written after it!
        let orderedSubpaths: [(points: [CGPoint], box: CGRect, isDot: Bool)]
        if isRTL {
            let bodies = rawSubpaths.filter { !$0.isDot }.sorted { $0.box.maxX > $1.box.maxX }
            let dots = rawSubpaths.filter(\.isDot).sorted { $0.box.maxX > $1.box.maxX }
            var combined: [(points: [CGPoint], box: CGRect, isDot: Bool)] = []
            var usedDots = Set<Int>()
            for var body in bodies {
                if let first = body.points.first, let last = body.points.last, last.x > first.x {
                    body.points.reverse()
                }
                combined.append(body)
                for (dIdx, dot) in dots.enumerated() where !usedDots.contains(dIdx) {
                    if abs(dot.box.midX - body.box.midX) <= max(body.box.width * 0.75, 18) {
                        usedDots.insert(dIdx)
                        combined.append(dot)
                    }
                }
            }
            for (dIdx, dot) in dots.enumerated() where !usedDots.contains(dIdx) {
                combined.append(dot)
            }
            orderedSubpaths = combined
        } else {
            orderedSubpaths = rawSubpaths.sorted { $0.box.minX < $1.box.minX }
        }

        // Apply line baseline slant rotation if configured.
        let allPoints = orderedSubpaths.flatMap(\.points)
        let lineCenterBox = CanvasGeometry.pointsBoundingBox(allPoints)
        let pivot = CGPoint(x: lineCenterBox.midX, y: lineCenterBox.midY)
        let slantRad = profile.slantDegrees * .pi / 180

        let style = ElementStyle.pen(color: profile.color, width: profile.penWidth)
        return orderedSubpaths.compactMap { sub in
            let pts: [(point: CGPoint, pressure: CGFloat)] = sub.points.map { p in
                let rotated = abs(slantRad) > 0.001 ? CanvasGeometry.rotate(p, by: slantRad, around: pivot) : p
                return (rotated, 0.92)
            }
            return CanvasGeometry.strokeElement(worldPoints: pts, style: style)
        }
    }

    private static func flattenSubpaths(of path: CGPath) -> [[CGPoint]] {
        var subpaths: [[CGPoint]] = []
        var current: [CGPoint] = []
        var lastPt: CGPoint = .zero
        var subpathStart: CGPoint = .zero

        path.applyWithBlock { elementPtr in
            let el = elementPtr.pointee
            switch el.type {
            case .moveToPoint:
                if current.count >= 2 { subpaths.append(current) }
                let p = el.points[0]
                current = [p]
                lastPt = p
                subpathStart = p

            case .addLineToPoint:
                let p = el.points[0]
                current.append(p)
                lastPt = p

            case .addQuadCurveToPoint:
                let c = el.points[0]
                let end = el.points[1]
                let steps = 5
                for s in 1...steps {
                    let t = CGFloat(s) / CGFloat(steps)
                    let mt = 1 - t
                    let x = mt * mt * lastPt.x + 2 * mt * t * c.x + t * t * end.x
                    let y = mt * mt * lastPt.y + 2 * mt * t * c.y + t * t * end.y
                    current.append(CGPoint(x: x, y: y))
                }
                lastPt = end

            case .addCurveToPoint:
                let c1 = el.points[0]
                let c2 = el.points[1]
                let end = el.points[2]
                let steps = 6
                for s in 1...steps {
                    let t = CGFloat(s) / CGFloat(steps)
                    let mt = 1 - t
                    let x = mt * mt * mt * lastPt.x
                        + 3 * mt * mt * t * c1.x
                        + 3 * mt * t * t * c2.x
                        + t * t * t * end.x
                    let y = mt * mt * mt * lastPt.y
                        + 3 * mt * mt * t * c1.y
                        + 3 * mt * t * t * c2.y
                        + t * t * t * end.y
                    current.append(CGPoint(x: x, y: y))
                }
                lastPt = end

            case .closeSubpath:
                if hypot(lastPt.x - subpathStart.x, lastPt.y - subpathStart.y) > 0.5 {
                    current.append(subpathStart)
                }
                if current.count >= 2 { subpaths.append(current) }
                current = []
                lastPt = subpathStart

            @unknown default:
                break
            }
        }
        if current.count >= 2 { subpaths.append(current) }
        return subpaths
    }

    // MARK: Naive Legacy Baseline OCR (Pre-Upgrade Reference for Empirical Comparison)

    /// Reproduces the original un-deskewed, single-pass `BoardRenderer` + `VNRecognizeTextRequest` (`topCandidates(1)`)
    /// baseline so benchmarks measure real improvement on slanted, blotted, and mixed-script Arabic handwriting.
    static func naiveBaselineRecognize(_ elements: [BoardElement]) throws -> String {
        let ink = elements.filter(\.isPenStroke).map { item -> BoardElement in
            var copy = item
            copy.style.stroke = RGBAColor(red: 0, green: 0, blue: 0)
            copy.style.opacity = 1
            return copy
        }
        guard let box = CanvasGeometry.boundingBox(of: ink) else { return "" }
        let scale = min(max(1200 / max(box.width, box.height, 1), 0.5), 12)
        guard let cgImage = BoardRenderer.renderImage(elements: ink, scale: scale, isDark: false).cgImage else {
            return ""
        }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        req.recognitionLanguages = ["ar-SA", "en-US"]
        try VNImageRequestHandler(cgImage: cgImage).perform([req])
        return (req.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }

    // MARK: CER & WER Metrics

    static func characterErrorRate(hypothesis: String, reference: String) -> Double {
        let hyp = Array(normalizeEvalText(hypothesis))
        let ref = Array(normalizeEvalText(reference))
        guard !ref.isEmpty else { return hyp.isEmpty ? 0 : 1 }
        return Double(levenshtein(hyp, ref)) / Double(ref.count)
    }

    static func wordErrorRate(hypothesis: String, reference: String) -> Double {
        let hyp = normalizeEvalText(hypothesis).split(separator: " ").map(String.init)
        let ref = normalizeEvalText(reference).split(separator: " ").map(String.init)
        guard !ref.isEmpty else { return hyp.isEmpty ? 0 : 1 }
        return Double(levenshtein(hyp, ref)) / Double(ref.count)
    }

    private static func normalizeEvalText(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    private static func levenshtein<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var curr = [Int](repeating: 0, count: b.count + 1)
        for (i, ca) in a.enumerated() {
            curr[0] = i + 1
            for (j, cb) in b.enumerated() {
                let cost = (ca == cb) ? 0 : 1
                curr[j + 1] = min(prev[j + 1] + 1, min(curr[j] + 1, prev[j] + cost))
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}
