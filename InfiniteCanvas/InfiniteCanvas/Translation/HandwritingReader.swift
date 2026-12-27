import CoreGraphics
import Foundation
import UIKit
import Vision

/// Complete result of recognizing handwritten strokes on the canvas.
struct HandwritingRecognitionResult: Equatable, Sendable {
    var text: String
    var isRightToLeft: Bool
    var confidence: Double
    var tokens: [RecognizedWordToken]
    var dominantColor: RGBAColor
    var boundingBox: CGRect
    var slantRadians: CGFloat
    var latencyMs: Double
    var usedCache: Bool

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var uncertainTokens: [RecognizedWordToken] {
        tokens.filter { !$0.alternatives.isEmpty }
    }
}

/// Hybrid On-Device Arabic & English Handwriting Recognition (HTR) Engine.
///
/// Combines:
/// 1. Online stroke kinematics (`StrokePreprocessor`: delayed Arabic `نقاط` attachment, main-body baseline deskewing,
///    word/script clustering, and loop-preserving multi-view normalized rasterization).
/// 2. Multi-hypothesis neural decoding (`VNRecognizeTextRequest` N-best candidates across bilingual + Arabic-dedicated
///    + jitter-smoothed + isolated mixed-script cluster passes, enriched with `customWords`).
/// 3. Personalized few-shot user adaptation (`HandwritingLearningStore`: banded-DTW online stroke prototypes,
///    visual-gated confusion memory, and personal lexicon).
/// 4. Non-hallucinating contextual & lexical reranking (`ContextualReranker`) with uncertain-word alternatives.
/// 5. Pre-warmed pipeline & LRU stroke-digest caching (`< 1 ms` cache hits, non-blocking background execution).
enum HandwritingReader {
    private final class ResultCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [UInt64: HandwritingRecognitionResult] = [:]
        private var order: [UInt64] = []
        private let capacity = 48

        func get(_ key: UInt64) -> HandwritingRecognitionResult? {
            lock.lock()
            defer { lock.unlock() }
            return entries[key]
        }

        func set(_ key: UInt64, value: HandwritingRecognitionResult) {
            lock.lock()
            if entries[key] == nil {
                order.append(key)
                if order.count > capacity {
                    let evicted = order.removeFirst()
                    entries.removeValue(forKey: evicted)
                }
            }
            entries[key] = value
            lock.unlock()
        }

        func clear() {
            lock.lock()
            entries.removeAll()
            order.removeAll()
            lock.unlock()
        }
    }

    private final class WarmupState: @unchecked Sendable {
        private let lock = NSLock()
        private var started = false
        private var cachedBilingualLangs: [String]?
        private var cachedArabicLangs: [String]?

        func markStarted() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if started { return false }
            started = true
            return true
        }

        func languages() -> (bilingual: [String], arabicOnly: [String]) {
            lock.lock()
            if let bi = cachedBilingualLangs, let ar = cachedArabicLangs {
                lock.unlock()
                return (bi, ar)
            }
            lock.unlock()

            let probe = VNRecognizeTextRequest()
            probe.recognitionLevel = .accurate
            let supported = (try? probe.supportedRecognitionLanguages()) ?? ["ar-SA", "en-US"]
            let wanted: Set<String> = ["ar", "ars", "en"]
            let filtered = supported.filter { id in
                wanted.contains(id.split(separator: "-").first.map(String.init) ?? "")
            }
            let bi = filtered.isEmpty
                ? ["ar-SA", "en-US"]
                : filtered.sorted { $0.hasPrefix("ar") && !$1.hasPrefix("ar") }
            let ar = bi.filter { $0.hasPrefix("ar") }
            let resolvedAr = ar.isEmpty ? bi : ar

            lock.lock()
            cachedBilingualLangs = bi
            cachedArabicLangs = resolvedAr
            lock.unlock()
            return (bi, resolvedAr)
        }
    }

    private static let cache = ResultCache()
    private static let warmup = WarmupState()

    /// Pre-warms Vision neural text recognition models on a low-priority background thread so the first
    /// user interaction runs at hot steady-state speed without blocking the UI.
    static func prewarm() {
        guard warmup.markStarted() else { return }
        Task.detached(priority: .utility) {
            let langs = warmup.languages()
            let colorSpace = CGColorSpaceCreateDeviceGray()
            guard let ctx = CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            ctx.setStrokeColor(gray: 0, alpha: 1)
            ctx.setLineWidth(3)
            ctx.move(to: CGPoint(x: 16, y: 32))
            ctx.addLine(to: CGPoint(x: 48, y: 32))
            ctx.strokePath()
            guard let img = ctx.makeImage() else { return }

            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.recognitionLanguages = langs.bilingual
            try? VNImageRequestHandler(cgImage: img).perform([req])
        }
    }

    static func clearCache() {
        cache.clear()
    }

    /// Backwards-compatible string reader used by `TranslatorSheet` and `Magic Math`.
    static func text(in elements: [BoardElement]) async throws -> String {
        let result = try await recognize(in: elements)
        return result.text
    }

    /// Runs the full hybrid HTR pipeline off the main thread, utilizing cache when stroke geometry & personal profile haven't changed.
    static func recognize(
        in elements: [BoardElement],
        learningStore: HandwritingLearningStore = .shared,
        bypassCache: Bool = false
    ) async throws -> HandwritingRecognitionResult {
        let startedAt = CFAbsoluteTimeGetCurrent()
        let penStrokes = elements.filter(\.isPenStroke)
        guard !penStrokes.isEmpty else {
            return HandwritingRecognitionResult(
                text: "",
                isRightToLeft: false,
                confidence: 0,
                tokens: [],
                dominantColor: Palette.ink,
                boundingBox: .zero,
                slantRadians: 0,
                latencyMs: 0,
                usedCache: false
            )
        }

        let digestKey = StrokePreprocessor.digest(of: penStrokes, learningRevision: learningStore.revision)
        if !bypassCache, learningStore === HandwritingLearningStore.shared, let cached = cache.get(digestKey) {
            var hit = cached
            hit.latencyMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000
            hit.usedCache = true
            return hit
        }

        let computed = try await Task.detached(priority: .userInitiated) {
            try recognizeSync(penStrokes: penStrokes, learningStore: learningStore, startedAt: startedAt)
        }.value

        if learningStore === HandwritingLearningStore.shared, !computed.isEmpty {
            cache.set(digestKey, value: computed)
        }
        return computed
    }

    private static func recognizeSync(
        penStrokes: [BoardElement],
        learningStore: HandwritingLearningStore,
        startedAt: CFAbsoluteTime
    ) throws -> HandwritingRecognitionResult {
        guard let prep = StrokePreprocessor.process(penStrokes) else {
            return HandwritingRecognitionResult(
                text: "",
                isRightToLeft: false,
                confidence: 0,
                tokens: [],
                dominantColor: Palette.ink,
                boundingBox: .zero,
                slantRadians: 0,
                latencyMs: (CFAbsoluteTimeGetCurrent() - startedAt) * 1000,
                usedCache: false
            )
        }

        let langs = warmup.languages()
        let customVocab = Array(Set(learningStore.topCustomWords(limit: 180) + ContextualReranker.domainSeedVocabulary))
        let lineCount = max(prep.lines.count, 1)
        let hasArabicKinematics = prep.lines.contains { line in
            line.clusters.contains(where: \.likelyArabicFlow)
        }

        // 1. Primary deskewed bilingual pass (always executed, topCandidates(8)).
        var perLineHypotheses = Array(repeating: [RecognizerPassHypothesis](), count: lineCount)
        let primaryObs = try runVisionPass(
            on: prep.primaryImage,
            languages: langs.bilingual,
            autoDetect: true,
            customWords: customVocab
        )
        let primaryTopConf = distributeObservations(
            primaryObs,
            source: .primaryBilingual,
            lineCount: lineCount,
            into: &perLineHypotheses
        )

        // 2. Adaptive second/third passes:
        //    - Run Arabic-dedicated pass whenever strokes show RTL Arabic kinematics, any Latin/Arabic ambiguity,
        //      or primary confidence < 0.90 (fixes false Latinizations like `الكحوليات -> catolics`!).
        let primaryStrings = primaryObs.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        let hasArabicChars = BoardFontStyle.containsArabicCharacters(primaryStrings)
        let hasLatinChars = primaryStrings.unicodeScalars.contains {
            (0x41...0x5A).contains($0.value) || (0x61...0x7A).contains($0.value)
        }
        let needsArabicDedicated = hasArabicKinematics || (hasArabicChars && hasLatinChars) || primaryTopConf < 0.90 || primaryStrings.isEmpty

        if needsArabicDedicated {
            let arObs = try runVisionPass(
                on: prep.primaryImage,
                languages: langs.arabicOnly,
                autoDetect: false,
                customWords: customVocab
            )
            _ = distributeObservations(arObs, source: .primaryArabicDedicated, lineCount: lineCount, into: &perLineHypotheses)
        }

        // 3. Smoothed thin-stroke pass only when primary pass is uncertain (`< 0.88`) or returned empty (keeps clear words < 120ms!).
        if (primaryTopConf < 0.88 || primaryStrings.isEmpty), let smoothedImg = prep.smoothedImage {
            let smoothObs = try runVisionPass(
                on: smoothedImg,
                languages: needsArabicDedicated ? langs.arabicOnly : langs.bilingual,
                autoDetect: !needsArabicDedicated,
                customWords: customVocab
            )
            _ = distributeObservations(
                smoothObs,
                source: needsArabicDedicated ? .smoothedArabicDedicated : .smoothedBilingual,
                lineCount: lineCount,
                into: &perLineHypotheses
            )
        }

        // 4. Raw un-deskewed fallback only if deskewed passes found nothing or very low confidence (< 0.55).
        if (primaryTopConf < 0.55 || primaryStrings.isEmpty), let rawImg = prep.rawImage {
            let rawObs = try runVisionPass(
                on: rawImg,
                languages: langs.bilingual,
                autoDetect: true,
                customWords: customVocab
            )
            _ = distributeObservations(rawObs, source: .rawFallback, lineCount: lineCount, into: &perLineHypotheses)
        }

        // 5. Isolated cluster pass ONLY when a line mixes RTL Arabic with LTR formulas/English (e.g. `(OH)`) and confidence < 0.91.
        var isolatedMap = Array(repeating: [Int: [RecognizerPassHypothesis]](), count: lineCount)
        if primaryTopConf < 0.91 || (hasArabicChars && hasLatinChars) {
            for item in prep.isolatedClusterImages where item.lineIndex < lineCount {
                let clusterLangs = item.cluster.likelyArabicFlow ? langs.arabicOnly : langs.bilingual
                if let obs = try? runVisionPass(
                    on: item.image,
                    languages: clusterLangs,
                    autoDetect: !item.cluster.likelyArabicFlow,
                    customWords: customVocab
                ) {
                    var hyps: [RecognizerPassHypothesis] = []
                    for o in obs {
                        for cand in o.topCandidates(5) {
                            hyps.append(RecognizerPassHypothesis(
                                text: cand.string,
                                confidence: Double(cand.confidence),
                                source: .isolatedCluster
                            ))
                        }
                    }
                    if !hyps.isEmpty {
                        isolatedMap[item.lineIndex][item.clusterIndex, default: []].append(contentsOf: hyps)
                    }
                }
            }
        }

        // 6. Fuse per-line hypotheses with personal DTW prototypes & contextual reranking.
        var finalLines: [String] = []
        var allTokens: [RecognizedWordToken] = []
        var confSum: Double = 0
        var nonEmptyLineCount = 0

        for lineIdx in 0..<lineCount {
            let clusters = lineIdx < prep.lines.count ? prep.lines[lineIdx].clusters : []
            let reranked = ContextualReranker.rerankLine(
                hypotheses: perLineHypotheses[lineIdx],
                clusters: clusters,
                isolatedClusterHypotheses: isolatedMap[lineIdx],
                learningStore: learningStore
            )
            if !reranked.text.isEmpty {
                finalLines.append(reranked.text)
                allTokens.append(contentsOf: reranked.tokens)
                confSum += reranked.confidence
                nonEmptyLineCount += 1
            } else if clusters.count == 1, let sig = clusters.first?.signature {
                // Pure online-prototype rescue when Vision returned 0 observations on very messy personal shorthand!
                let rescues = learningStore.matchPrototypes(for: sig, topK: 3, minimumSimilarity: 0.54)
                if let best = rescues.first {
                    let alts = Array(rescues.dropFirst().map(\.word))
                    let token = RecognizedWordToken(
                        text: best.word,
                        confidence: min(best.similarity, 0.92),
                        alternatives: alts,
                        matchedPersonalPrototype: true
                    )
                    finalLines.append(best.word)
                    allTokens.append(token)
                    confSum += token.confidence
                    nonEmptyLineCount += 1
                }
            }
        }

        let composedText = finalLines.joined(separator: "\n")
        let overallConf = nonEmptyLineCount > 0 ? (confSum / Double(nonEmptyLineCount)) : 0
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000

        return HandwritingRecognitionResult(
            text: composedText,
            isRightToLeft: TextLayout.isRightToLeft(composedText),
            confidence: overallConf,
            tokens: allTokens,
            dominantColor: prep.dominantColor,
            boundingBox: prep.originalBox,
            slantRadians: prep.averageSlantRadians,
            latencyMs: elapsedMs,
            usedCache: false
        )
    }

    private static func runVisionPass(
        on image: CGImage,
        languages: [String],
        autoDetect: Bool,
        customWords: [String]
    ) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = autoDetect
        request.recognitionLanguages = languages
        request.customWords = customWords
        try VNImageRequestHandler(cgImage: image).perform([request])
        // Vision boundingBox origin is bottom-left (`minY = 1` is top of image); sort top-to-bottom.
        return (request.results ?? []).sorted { a, b in
            let ay = a.boundingBox.midY
            let by = b.boundingBox.midY
            if abs(ay - by) > 0.08 {
                return ay > by
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }
    }

    @discardableResult
    private static func distributeObservations(
        _ observations: [VNRecognizedTextObservation],
        source: RecognizerPassHypothesis.SourceKind,
        lineCount: Int,
        into perLine: inout [[RecognizerPassHypothesis]]
    ) -> Double {
        guard !observations.isEmpty else { return 0 }

        // Group observations that belong to the same horizontal visual row (Vision sometimes splits `(OH)` into a separate box on the same Y!).
        var rows: [[VNRecognizedTextObservation]] = []
        for obs in observations {
            if let rowIdx = rows.firstIndex(where: { row in
                let rowMidY = row.reduce(CGFloat(0)) { $0 + $1.boundingBox.midY } / CGFloat(row.count)
                let avgH = row.reduce(CGFloat(0)) { $0 + $1.boundingBox.height } / CGFloat(row.count)
                return abs(obs.boundingBox.midY - rowMidY) < max(avgH * 0.65, 0.07)
            }) {
                rows[rowIdx].append(obs)
            } else {
                rows.append([obs])
            }
        }
        rows.sort { a, b in
            let ay = a.reduce(CGFloat(0)) { $0 + $1.boundingBox.midY } / CGFloat(a.count)
            let by = b.reduce(CGFloat(0)) { $0 + $1.boundingBox.midY } / CGFloat(b.count)
            return ay > by
        }

        var maxTopConf: Double = 0

        if lineCount == 1 {
            // Merge all row fragments into single-line hypotheses ordered by script reading direction!
            let combinedCandidates = combineFragmentObservations(rows.flatMap { $0 }, maxCandidates: 8)
            for cand in combinedCandidates {
                maxTopConf = max(maxTopConf, cand.conf)
                perLine[0].append(RecognizerPassHypothesis(text: cand.text, confidence: cand.conf, source: source))
            }
            return maxTopConf
        }

        for (rIdx, row) in rows.enumerated() {
            let targetLine = min(rIdx, lineCount - 1)
            let combined = combineFragmentObservations(row, maxCandidates: 6)
            for cand in combined {
                maxTopConf = max(maxTopConf, cand.conf)
                perLine[targetLine].append(RecognizerPassHypothesis(text: cand.text, confidence: cand.conf, source: source))
            }
        }
        return maxTopConf
    }

    /// Combines horizontally adjacent observations on the same line in proper reading order (RTL when any fragment is Arabic, LTR otherwise).
    private static func combineFragmentObservations(
        _ fragments: [VNRecognizedTextObservation],
        maxCandidates: Int
    ) -> [(text: String, conf: Double)] {
        guard !fragments.isEmpty else { return [] }
        if fragments.count == 1 {
            return fragments[0].topCandidates(maxCandidates).map { ($0.string, Double($0.confidence)) }
        }

        let topStrings = fragments.compactMap { $0.topCandidates(1).first?.string }
        let isRTLRow = topStrings.contains { BoardFontStyle.containsArabicCharacters($0) }
        let ordered = fragments.sorted { a, b in
            isRTLRow ? (a.boundingBox.midX > b.boundingBox.midX) : (a.boundingBox.midX < b.boundingBox.midX)
        }

        // Compose top-1 backbone + single-fragment N-best variations so multi-box lines preserve rich alternatives without combinatorial explosion.
        let topOnePerFrag: [(str: String, conf: Double)] = ordered.map {
            if let c = $0.topCandidates(1).first {
                return (c.string, Double(c.confidence))
            }
            return ("", 0)
        }
        let baseConf = topOnePerFrag.reduce(0.0) { $0 + $1.conf } / Double(topOnePerFrag.count)
        var results: [(text: String, conf: Double)] = [
            (topOnePerFrag.map(\.str).filter { !$0.isEmpty }.joined(separator: " "), baseConf)
        ]

        for fragIdx in ordered.indices {
            for alt in ordered[fragIdx].topCandidates(4).dropFirst() {
                var words = topOnePerFrag.map(\.str)
                words[fragIdx] = alt.string
                let joined = words.filter { !$0.isEmpty }.joined(separator: " ")
                let altConf = (baseConf * Double(topOnePerFrag.count) - topOnePerFrag[fragIdx].conf + Double(alt.confidence)) / Double(topOnePerFrag.count)
                if !results.contains(where: { $0.text == joined }) {
                    results.append((joined, altConf))
                }
                if results.count >= maxCandidates { return results }
            }
        }
        return results
    }
}
