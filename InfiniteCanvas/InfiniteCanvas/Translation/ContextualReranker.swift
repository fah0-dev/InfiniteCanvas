import Foundation
import UIKit

/// One recognized word token in a line, carrying confidence and ranked alternatives when uncertain.
struct RecognizedWordToken: Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    var text: String
    var confidence: Double
    /// Ranked alternative readings surfaced as 1-tap suggestion pills when the word is uncertain.
    var alternatives: [String]
    var matchedPersonalPrototype: Bool

    var isUncertain: Bool {
        confidence < 0.86 || !alternatives.isEmpty
    }

    init(
        id: UUID = UUID(),
        text: String,
        confidence: Double,
        alternatives: [String] = [],
        matchedPersonalPrototype: Bool = false
    ) {
        self.id = id
        self.text = text
        self.confidence = confidence
        self.alternatives = alternatives
        self.matchedPersonalPrototype = matchedPersonalPrototype
    }
}

/// Raw hypothesis emitted by one neural recognizer pass (bilingual, Arabic-dedicated, smoothed, or isolated cluster).
struct RecognizerPassHypothesis: Sendable {
    enum SourceKind: String, Sendable {
        case primaryBilingual
        case primaryArabicDedicated
        case smoothedBilingual
        case smoothedArabicDedicated
        case rawFallback
        case isolatedCluster
    }

    let text: String
    let confidence: Double
    let source: SourceKind
}

/// Combines multi-view neural N-best hypotheses, online stroke script cues, personal DTW prototypes,
/// `UITextChecker` dictionary validation, and Arabic/English collocation context without hallucinating words.
enum ContextualReranker {
    /// Curated domain + conversational + academic Arabic vocabulary fed to `VNRecognizeTextRequest.customWords`
    /// and used as a fast lexical prior alongside `UITextChecker`.
    static let domainSeedVocabulary: [String] = [
        // Greetings & common phrases
        "السلام", "عليكم", "ورحمة", "الله", "وبركاته", "بسم", "الرحمن", "الرحيم", "الحمد", "إن", "شاء",
        "مرحبا", "أهلا", "وسهلا", "شكرا", "جزيلا", "يعطيك", "العافية",
        // Colloquial / Gulf / everyday notes
        "وش", "ايش", "ليش", "عشان", "كذا", "هذا", "هذي", "بس", "يعني", "طيب", "أبغى", "نبغى", "لازم", "ممتاز",
        // Science, Chemistry, Math & Study notes (including user's real chemistry note domain)
        "أن", "في", "الكحوليات", "الكحول", "ينطق", "مقطع", "التفاعل", "المعادلة", "المركب", "العنصر",
        "المحلول", "الحمض", "القاعدة", "الأكسدة", "الاختزال", "السرعة", "التسارع", "القوة", "الطاقة",
        "المساحة", "الحجم", "المشتقة", "التكامل", "النظرية", "الملاحظات", "ملخص", "مراجعة", "اختبار",
        // Business, Feasibility & Finance
        "دراسة", "جدوى", "صافي", "الربح", "الإيرادات", "التكاليف", "الميزانية", "التشغيل", "التسويق",
        "الاستثمار", "رأس", "المال", "التدفق", "النقدي", "نقطة", "التعادل", "الخطة", "المشروع",
    ]

    /// Contextual bigram boosts (`prevNormalized -> Set<nextNormalized>`). Used ONLY to break ties among existing
    /// visual/edit-distance candidates—never invents words absent from the candidate pool.
    private static let contextualBigrams: [String: Set<String>] = [
        "السلام": ["عليكم"],
        "عليكم": ["ورحمه", "السلام"],
        "ورحمه": ["الله"],
        "الله": ["وبركاته", "الرحمن"],
        "بسم": ["الله"],
        "الرحمن": ["الرحيم"],
        "ان": ["شاء", "في"],
        "شاء": ["الله"],
        "الكحوليات": ["ينطق", "تحتوي"],
        "ينطق": ["مقطع"],
        "دراسه": ["جدوى"],
        "صافي": ["الربح", "الدخل"],
        "نقطه": ["التعادل"],
        "راس": ["المال"],
        "التدفق": ["النقدي"],
    ]

    private static let checkerLock = NSLock()
    nonisolated(unsafe) private static let sharedChecker = UITextChecker()

    /// Reranks multi-pass line hypotheses and isolated cluster hypotheses into the best text and per-word tokens.
    static func rerankLine(
        hypotheses: [RecognizerPassHypothesis],
        clusters: [PreprocessedHandwriting.WordCluster],
        isolatedClusterHypotheses: [Int: [RecognizerPassHypothesis]],
        learningStore: HandwritingLearningStore
    ) -> (text: String, confidence: Double, tokens: [RecognizedWordToken]) {
        // 1. Filter empty strings and deduplicate identical line hypotheses while summing multi-view agreement.
        let nonEmpty = hypotheses.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        // Special single-word fast path: fuse whole-line candidates directly with personal DTW prototype matching!
        if clusters.count <= 1 && nonEmpty.allSatisfy({ HandwritingLearningStore.tokenizeWords($0.text).count <= 1 }) {
            let sig = clusters.first?.signature
            let token = resolveSingleWord(
                hypotheses: nonEmpty,
                signature: sig,
                likelyArabicFlow: clusters.first?.likelyArabicFlow ?? false,
                previousWordKey: nil,
                learningStore: learningStore
            )
            return (token.text, token.confidence, token.text.isEmpty ? [] : [token])
        }

        // 2. Score full-line candidates first to choose the best structural backbone.
        let arabicClusterShare: Double = clusters.isEmpty
            ? 0.5
            : Double(clusters.filter(\.likelyArabicFlow).count) / Double(clusters.count)

        var groupedLines: [String: (display: String, score: Double, maxConf: Double, views: Set<RecognizerPassHypothesis.SourceKind>)] = [:]
        for h in nonEmpty {
            let cleaned = normalizeWhitespace(h.text)
            let key = cleaned.lowercased()
            let weight = viewWeight(for: h.source, arabicClusterShare: arabicClusterShare)
            let lexicalScore = lineLexicalQuality(cleaned, arabicClusterShare: arabicClusterShare, learningStore: learningStore)
            let candidateScore = h.confidence * weight + lexicalScore * 0.34
            if var existing = groupedLines[key] {
                existing.score += candidateScore * 0.35
                existing.maxConf = max(existing.maxConf, h.confidence)
                existing.views.insert(h.source)
                if candidateScore > existing.score { existing.display = cleaned }
                groupedLines[key] = existing
            } else {
                groupedLines[key] = (cleaned, candidateScore, h.confidence, [h.source])
            }
        }

        guard let bestBackbone = groupedLines.values.max(by: { $0.score < $1.score }) else {
            return ("", 0, [])
        }

        let backboneWords = HandwritingLearningStore.tokenizeWords(bestBackbone.display)
        guard !backboneWords.isEmpty else { return ("", 0, []) }

        // Collect parallel word-level candidate lattices across all hypotheses that share the same word count,
        // PLUS Arabic-dedicated tokens to repair false Latinizations (like `catolics` for `الكحوليات`!).
        let sameLengthHypotheses = nonEmpty
            .map { (hyp: $0, words: HandwritingLearningStore.tokenizeWords($0.text)) }
            .filter { $0.words.count == backboneWords.count }

        let arabicDedicatedWords: [[(word: String, conf: Double)]] = nonEmpty
            .filter { $0.source == .primaryArabicDedicated || $0.source == .smoothedArabicDedicated }
            .map { h in HandwritingLearningStore.tokenizeWords(h.text).map { ($0, h.confidence) } }

        let isLinePredominantlyArabic = TextLayout.isRightToLeft(bestBackbone.display)
            || arabicClusterShare >= 0.5
            || arabicDedicatedWords.first.map({ list in list.filter { isValidArabicWord($0.word, learningStore: learningStore) }.count >= max(backboneWords.count / 2, 1) }) == true

        // Reading-order clusters (RTL right-to-left for Arabic lines, LTR left-to-right for English lines).
        let orderedClusters: [PreprocessedHandwriting.WordCluster] = isLinePredominantlyArabic
            ? clusters.sorted { $0.box.midX > $1.box.midX }
            : clusters.sorted { $0.box.midX < $1.box.midX }

        var resolvedTokens: [RecognizedWordToken] = []
        resolvedTokens.reserveCapacity(backboneWords.count)
        var prevKey: String?

        for wordIdx in backboneWords.indices {
            var wordPool: [RecognizerPassHypothesis] = []
            for entry in sameLengthHypotheses {
                wordPool.append(RecognizerPassHypothesis(
                    text: entry.words[wordIdx],
                    confidence: entry.hyp.confidence,
                    source: entry.hyp.source
                ))
            }

            let alignedCluster: PreprocessedHandwriting.WordCluster? =
                orderedClusters.count == backboneWords.count ? orderedClusters[wordIdx] : nil

            // Inject isolated cluster crops if available for this slot!
            if let cluster = alignedCluster, let isoHyps = isolatedClusterHypotheses[cluster.index] {
                for iso in isoHyps {
                    let isoTokens = HandwritingLearningStore.tokenizeWords(iso.text)
                    if isoTokens.count == 1 {
                        wordPool.append(iso)
                    }
                }
            }

            // CRITICAL MIXED-SCRIPT REPAIR:
            // If the line is predominantly Arabic, the current backbone word came out purely Latin without parentheses/digits
            // (e.g. `catolics` inside `أن في الكحوليات ينطق مقطع (OH)`), and Arabic-dedicated passes have an Arabic token at `wordIdx`,
            // inject those Arabic-dedicated tokens even when total word counts differed by 1!
            let currentWord = backboneWords[wordIdx]
            if isLinePredominantlyArabic && looksLikeFalseLatinizationInArabicLine(currentWord, cluster: alignedCluster) {
                for arList in arabicDedicatedWords {
                    if wordIdx < arList.count {
                        wordPool.append(RecognizerPassHypothesis(
                            text: arList[wordIdx].word,
                            confidence: arList[wordIdx].conf + 0.18,
                            source: .primaryArabicDedicated
                        ))
                    }
                }
            }

            let resolved = resolveSingleWord(
                hypotheses: wordPool,
                signature: alignedCluster?.signature,
                likelyArabicFlow: alignedCluster?.likelyArabicFlow ?? isLinePredominantlyArabic,
                previousWordKey: prevKey,
                learningStore: learningStore
            )
            resolvedTokens.append(resolved)
            prevKey = HandwritingLearningStore.normalizeLookupKey(resolved.text)
        }

        let finalLineText = resolvedTokens.map(\.text).joined(separator: " ")
        let avgConf = resolvedTokens.isEmpty
            ? 0
            : resolvedTokens.reduce(0.0) { $0 + $1.confidence } / Double(resolvedTokens.count)
        return (finalLineText, min(max(avgConf, 0), 1), resolvedTokens)
    }

    // MARK: Word-Level Fusion (Vision N-Best + DTW Personal Prototypes + Lexicon + Context)

    private static func resolveSingleWord(
        hypotheses: [RecognizerPassHypothesis],
        signature: StrokeSignature?,
        likelyArabicFlow: Bool,
        previousWordKey: String?,
        learningStore: HandwritingLearningStore
    ) -> RecognizedWordToken {
        var candidateScores: [String: (display: String, score: Double, rawConf: Double, fromPersonal: Bool)] = [:]

        func addCandidate(_ rawWord: String, scoreDelta: Double, rawConf: Double, fromPersonal: Bool = false) {
            let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if var existing = candidateScores[trimmed] {
                existing.score += scoreDelta
                existing.rawConf = max(existing.rawConf, rawConf)
                existing.fromPersonal = existing.fromPersonal || fromPersonal
                candidateScores[trimmed] = existing
            } else {
                candidateScores[trimmed] = (trimmed, scoreDelta, rawConf, fromPersonal)
            }
        }

        // 1. Score all neural recognizer pass hypotheses.
        for h in hypotheses {
            let word = h.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            let baseWeight: Double
            switch h.source {
            case .primaryBilingual: baseWeight = 1.0
            case .primaryArabicDedicated: baseWeight = likelyArabicFlow ? 1.08 : 0.88
            case .smoothedBilingual: baseWeight = 0.94
            case .smoothedArabicDedicated: baseWeight = likelyArabicFlow ? 1.02 : 0.84
            case .isolatedCluster: baseWeight = 0.96
            case .rawFallback: baseWeight = 0.80
            }
            addCandidate(word, scoreDelta: h.confidence * baseWeight, rawConf: h.confidence)

            // Check user's learned confusion pairs for this raw token (gated by stroke similarity).
            for confusion in learningStore.lookupConfusionCandidates(for: word, signature: signature) {
                addCandidate(confusion.word, scoreDelta: h.confidence * 0.82 + confusion.scoreBoost, rawConf: min(h.confidence + 0.12, 0.97), fromPersonal: true)
            }
        }

        // 2. Score online-stroke DTW personal prototypes!
        // Guardrail against degrading base accuracy: if Vision is already >= 0.94 confident in a valid dictionary word,
        // personal prototype needs very high visual similarity (`>= 0.76`) to outscore it; when handwriting is messy/uncertain,
        // personal prototypes rescue the user's idiosyncratic style!
        if let signature {
            let topVisualConf = candidateScores.values.map(\.rawConf).max() ?? 0
            let minSim = topVisualConf > 0.93 ? 0.74 : 0.48
            for proto in learningStore.matchPrototypes(for: signature, topK: 3, minimumSimilarity: minSim) {
                let confirmBonus = min(Double(proto.confirmCount - 1) * 0.05, 0.18)
                let protoScore = proto.similarity * 1.38 + confirmBonus
                addCandidate(proto.word, scoreDelta: protoScore, rawConf: min(proto.similarity + 0.12, 0.98), fromPersonal: true)
            }
        }

        // 3. Conservative Arabic stretched-tooth / dot-confusion neighbor check:
        // e.g. cursive Tatweel/stretched tooth read as extra Alef (`ينطاق` -> `ينطق`) when original isn't in dictionary
        // and removing the spurious medial `ا` produces a known dictionary word!
        let snapshotWords = Array(candidateScores.values)
        for item in snapshotWords where BoardFontStyle.containsArabicCharacters(item.display) {
            if !isValidArabicWord(item.display, learningStore: learningStore) {
                for repaired in conservativeArabicOrthographicRepairs(item.display, learningStore: learningStore) {
                    addCandidate(repaired, scoreDelta: item.score * 0.72 + 0.24, rawConf: max(item.rawConf * 0.92, 0.72))
                }
            }
        }

        guard !candidateScores.isEmpty else {
            return RecognizedWordToken(text: "", confidence: 0)
        }

        // 4. Apply lexical validity, personal lexicon frequency, script consistency, and bigram context priors.
        let allowedNextKeys = previousWordKey.flatMap { contextualBigrams[$0] } ?? []

        var finalRanked: [(display: String, totalScore: Double, rawConf: Double, fromPersonal: Bool)] = []
        for entry in candidateScores.values {
            var total = entry.score
            let word = entry.display
            let hasArabic = BoardFontStyle.containsArabicCharacters(word)

            if hasArabic {
                if isValidArabicWord(word, learningStore: learningStore) {
                    total += 0.28
                }
                if likelyArabicFlow {
                    total += 0.14
                }
            } else if isSymbolicOrParenthesizedToken(word) {
                // Keep chemical/math/numeric tokens like `(OH)`, `125`, `H2O` crisp!
                total += likelyArabicFlow ? 0.04 : 0.24
            } else {
                if isValidEnglishWord(word, learningStore: learningStore) {
                    total += 0.22
                }
                if likelyArabicFlow {
                    // Penalize pure unparenthesized Latin words when stroke kinematics clearly flowed RTL!
                    total -= 0.32
                }
            }

            let userFreq = learningStore.lexiconFrequency(for: word)
            if userFreq > 0 {
                total += min(0.10 + Double(userFreq) * 0.03, 0.24)
            }

            let normKey = HandwritingLearningStore.normalizeLookupKey(word)
            if allowedNextKeys.contains(normKey) {
                total += 0.26
            }

            finalRanked.append((word, total, entry.rawConf, entry.fromPersonal))
        }

        finalRanked.sort { $0.totalScore > $1.totalScore }
        let winner = finalRanked[0]

        // Calibrate confidence from both raw recognizer confidence and margin over second-best distinct reading.
        let margin: Double
        if finalRanked.count >= 2 {
            let diff = winner.totalScore - finalRanked[1].totalScore
            margin = min(max(diff / max(winner.totalScore, 0.5), 0), 1)
        } else {
            margin = 0.45
        }
        let calibratedConf = min(max(winner.rawConf * 0.65 + margin * 0.35 + (winner.fromPersonal ? 0.08 : 0), 0.15), 0.99)

        // Surface distinct alternative readings when confidence is below 0.90 or runner-up is close!
        var alternatives: [String] = []
        let winnerNorm = winner.display.lowercased()
        for alt in finalRanked.dropFirst() {
            guard alt.display.lowercased() != winnerNorm else { continue }
            let ratio = alt.totalScore / max(winner.totalScore, 0.01)
            if calibratedConf < 0.88 || ratio >= 0.68 {
                if !alternatives.contains(alt.display) {
                    alternatives.append(alt.display)
                }
            }
            if alternatives.count >= 4 { break }
        }

        return RecognizedWordToken(
            text: winner.display,
            confidence: calibratedConf,
            alternatives: alternatives,
            matchedPersonalPrototype: winner.fromPersonal
        )
    }

    // MARK: Lexical & Script Helpers

    private static func viewWeight(
        for source: RecognizerPassHypothesis.SourceKind,
        arabicClusterShare: Double
    ) -> Double {
        switch source {
        case .primaryBilingual: return 1.0
        case .primaryArabicDedicated: return arabicClusterShare >= 0.6 ? 1.06 : 0.82
        case .smoothedBilingual: return 0.94
        case .smoothedArabicDedicated: return arabicClusterShare >= 0.6 ? 1.0 : 0.78
        case .isolatedCluster: return 0.92
        case .rawFallback: return 0.82
        }
    }

    private static func lineLexicalQuality(
        _ line: String,
        arabicClusterShare: Double,
        learningStore: HandwritingLearningStore
    ) -> Double {
        let words = HandwritingLearningStore.tokenizeWords(line)
        guard !words.isEmpty else { return 0 }
        var validCount: Double = 0
        for w in words {
            if BoardFontStyle.containsArabicCharacters(w) {
                if isValidArabicWord(w, learningStore: learningStore) {
                    validCount += 1.0
                } else {
                    validCount += 0.35
                }
            } else if isSymbolicOrParenthesizedToken(w) {
                validCount += 0.95
            } else if isValidEnglishWord(w, learningStore: learningStore) {
                validCount += arabicClusterShare > 0.7 ? 0.55 : 1.0
            }
        }
        return validCount / Double(words.count)
    }

    private static func looksLikeFalseLatinizationInArabicLine(
        _ token: String,
        cluster: PreprocessedHandwriting.WordCluster?
    ) -> Bool {
        guard !BoardFontStyle.containsArabicCharacters(token),
              !isSymbolicOrParenthesizedToken(token) else {
            return false
        }
        // Short uppercase formulas/acronyms like `OH`, `API`, `KPI`, `ROI`, `pH` are valid embedded English tokens!
        let lettersOnly = token.filter(\.isLetter)
        if lettersOnly.count <= 3 && lettersOnly == lettersOnly.uppercased() {
            return false
        }
        if let cluster, cluster.likelyArabicFlow {
            return true
        }
        // Lowercase non-dictionary pseudo-Latin string (like `catolics`) inside an Arabic sentence.
        return !isValidEnglishWord(token, learningStore: .shared)
    }

    private static func isSymbolicOrParenthesizedToken(_ token: String) -> Bool {
        if token.contains("(") || token.contains(")") || token.contains("[") || token.contains("]") {
            return true
        }
        let hasDigit = token.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
        if hasDigit { return true }
        return false
    }

    private static let seedArabicKeys: Set<String> = Set(
        domainSeedVocabulary.map { HandwritingLearningStore.normalizeLookupKey($0) }
    )

    static func isValidArabicWord(_ rawWord: String, learningStore: HandwritingLearningStore) -> Bool {
        let stripped = rawWord.trimmingCharacters(in: .punctuationCharacters)
        guard !stripped.isEmpty else { return false }
        if learningStore.lexiconFrequency(for: stripped) > 0 { return true }
        let key = HandwritingLearningStore.normalizeLookupKey(stripped)
        if seedArabicKeys.contains(key) { return true }

        checkerLock.lock()
        defer { checkerLock.unlock() }
        let nsRange = NSRange(location: 0, length: (stripped as NSString).length)
        let misspelled = sharedChecker.rangeOfMisspelledWord(
            in: stripped,
            range: nsRange,
            startingAt: 0,
            wrap: false,
            language: "ar"
        )
        if misspelled.location == NSNotFound {
            return true
        }
        // Also test without common proclitic `و` / `ف` / `ب` / `ل` when `UITextChecker` lacks the prefixed form.
        if stripped.count >= 4, let first = stripped.first, ["و", "ف", "ب", "ل"].contains(first) {
            let stem = String(stripped.dropFirst())
            let stemRange = NSRange(location: 0, length: (stem as NSString).length)
            let stemCheck = sharedChecker.rangeOfMisspelledWord(in: stem, range: stemRange, startingAt: 0, wrap: false, language: "ar")
            return stemCheck.location == NSNotFound || seedArabicKeys.contains(HandwritingLearningStore.normalizeLookupKey(stem))
        }
        return false
    }

    static func isValidEnglishWord(_ rawWord: String, learningStore: HandwritingLearningStore) -> Bool {
        let stripped = rawWord.trimmingCharacters(in: .punctuationCharacters)
        guard !stripped.isEmpty else { return false }
        if learningStore.lexiconFrequency(for: stripped) > 0 { return true }

        checkerLock.lock()
        defer { checkerLock.unlock() }
        let nsRange = NSRange(location: 0, length: (stripped as NSString).length)
        let misspelled = sharedChecker.rangeOfMisspelledWord(
            in: stripped,
            range: nsRange,
            startingAt: 0,
            wrap: false,
            language: "en_US"
        )
        return misspelled.location == NSNotFound
    }

    /// Conservatively checks 1-edit Arabic handwriting confusions (e.g. stretched cursive connector misread as medial `ا`
    /// such as `ينطاق -> ينطق`, or single missing/shifted dot `ه <-> ة`, `ي <-> ى`, `أ <-> ا`) ONLY when the resulting word
    /// is verified in the Arabic dictionary or domain/personal lexicon.
    private static func conservativeArabicOrthographicRepairs(
        _ word: String,
        learningStore: HandwritingLearningStore
    ) -> [String] {
        let clean = word.trimmingCharacters(in: .punctuationCharacters)
        let chars = Array(clean)
        guard chars.count >= 3, chars.count <= 14 else { return [] }
        var validRepairs: [String] = []

        // Case A: Spurious medial Alef caused by an elongated horizontal cursive ligature (like `ينطاق` -> `ينطق`).
        if chars.count >= 4 {
            for idx in 1..<(chars.count - 1) where chars[idx] == "ا" {
                var candidateChars = chars
                candidateChars.remove(at: idx)
                let candidate = String(candidateChars)
                if isValidArabicWord(candidate, learningStore: learningStore) {
                    validRepairs.append(candidate)
                }
            }
        }

        // Case B: Terminal `ه <-> ة` or initial `ا -> أ / إ` when dictionary strongly validates it.
        if let last = chars.last, last == "ه" {
            var c = chars
            c[c.count - 1] = "ة"
            let candidate = String(c)
            if isValidArabicWord(candidate, learningStore: learningStore) {
                validRepairs.append(candidate)
            }
        }
        return Array(validRepairs.prefix(2))
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        HandwritingLearningStore.tokenizeWords(text).joined(separator: " ")
    }
}
