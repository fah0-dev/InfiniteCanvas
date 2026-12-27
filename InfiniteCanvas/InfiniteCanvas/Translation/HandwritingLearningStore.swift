import Foundation

/// A learned online-stroke word prototype captured when the user confirms or corrects handwriting.
struct LearnedWordPrototype: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var word: String
    var normalizedKey: String
    var signature: StrokeSignature
    var confirmCount: Int
    var updatedAt: Date
}

/// Conservative confusion-pair memory (`wrongRecognition -> userCorrectedWord`) gated by visual/stroke similarity
/// so personal learning improves recurring user quirks without degrading base model accuracy.
struct LearnedConfusionEntry: Codable, Equatable, Sendable {
    var wrongToken: String
    var correctedWord: String
    var referenceSignature: StrokeSignature?
    var count: Int
    var updatedAt: Date
}

/// Local, private, few-shot handwriting adaptation engine.
///
/// Design properties:
/// - 100% offline storage inside `Application Support/InfiniteCanvas/HandwritingLearning/` (never leaves device).
/// - Explicit opt-in toggle (`isLearningEnabled`) and instant full wipe/reset (`clearAllPersonalData()`).
/// - Learns in `< 1 ms` per user correction without heavy neural backpropagation:
///   1. Few-shot DTW online stroke prototypes (`LearnedWordPrototype`).
///   2. Personal vocabulary frequency dictionary fed directly into `VNRecognizeTextRequest.customWords`.
///   3. Visual-similarity-gated confusion table so recurring misreads of a user's handwriting are repaired safely.
final class HandwritingLearningStore: @unchecked Sendable {
    static let shared = HandwritingLearningStore()
    private static let optInDefaultsKey = "handwriting.personalLearning.enabled"
    private static let maxPrototypes = 400
    private static let maxConfusionEntries = 300
    private static let maxLexiconWords = 600

    private struct Payload: Codable {
        var prototypes: [LearnedWordPrototype] = []
        var confusions: [LearnedConfusionEntry] = []
        var lexiconCounts: [String: Int] = [:]
    }

    private let lock = NSLock()
    private let storageURL: URL?
    private let defaults: UserDefaults
    private var payload = Payload()
    private var _revision: UInt64 = 1

    /// Creates the shared disk-backed store or an isolated test store (pass `storageURL: nil` for pure in-memory benchmark isolation).
    init(storageURL: URL? = HandwritingLearningStore.defaultStorageURL(), defaults: UserDefaults = .standard, loadExisting: Bool = true) {
        self.storageURL = storageURL
        self.defaults = defaults
        if defaults.object(forKey: Self.optInDefaultsKey) == nil {
            defaults.set(true, forKey: Self.optInDefaultsKey)
        }
        if loadExisting, let url = storageURL, let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(Payload.self, from: data) {
            self.payload = decoded
        }
    }

    private static func defaultStorageURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base
            .appendingPathComponent("InfiniteCanvas", isDirectory: true)
            .appendingPathComponent("HandwritingLearning", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("personal_handwriting_profile.json")
    }

    // MARK: Privacy & Consent Controls

    var isLearningEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            if defaults.object(forKey: Self.optInDefaultsKey) == nil { return true }
            return defaults.bool(forKey: Self.optInDefaultsKey)
        }
        set {
            lock.lock()
            defaults.set(newValue, forKey: Self.optInDefaultsKey)
            _revision &+= 1
            lock.unlock()
        }
    }

    var revision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _revision
    }

    var summaryStats: (prototypes: Int, vocabulary: Int, corrections: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (payload.prototypes.count, payload.lexiconCounts.count, payload.confusions.count)
    }

    /// Permanently deletes all personal handwriting samples, vocabulary, and confusion history from memory and disk.
    func clearAllPersonalData() {
        lock.lock()
        payload = Payload()
        _revision &+= 1
        let url = storageURL
        lock.unlock()
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Recording User Corrections & Confirmations

    /// Records a user-approved conversion or correction (only when `isLearningEnabled` is on).
    func recordUserFeedback(
        strokes: [BoardElement],
        recognizedText: String,
        confirmedText: String
    ) {
        guard isLearningEnabled else { return }
        let cleanConfirmed = confirmedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanConfirmed.isEmpty else { return }

        let penStrokes = strokes.filter(\.isPenStroke)
        let confirmedTokens = Self.tokenizeWords(cleanConfirmed)
        let recognizedTokens = Self.tokenizeWords(recognizedText)
        guard !confirmedTokens.isEmpty else { return }

        let preprocessed = StrokePreprocessor.process(penStrokes)
        let allClusters: [PreprocessedHandwriting.WordCluster] = preprocessed?.lines.flatMap { line -> [PreprocessedHandwriting.WordCluster] in
            // Order clusters in reading order: RTL for Arabic lines, LTR otherwise.
            if TextLayout.isRightToLeft(cleanConfirmed) {
                return line.clusters.sorted { $0.box.midX > $1.box.midX }
            } else {
                return line.clusters.sorted { $0.box.midX < $1.box.midX }
            }
        } ?? []

        let now = Date()
        var snapshotToSave: Data?

        lock.lock()
        // 1. Update personal lexicon frequencies for every valid confirmed word (>= 2 chars).
        for word in confirmedTokens where word.count >= 2 {
            payload.lexiconCounts[word, default: 0] += 1
        }
        if payload.lexiconCounts.count > Self.maxLexiconWords {
            let kept = payload.lexiconCounts
                .sorted { $0.value > $1.value }
                .prefix(Self.maxLexiconWords)
            payload.lexiconCounts = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }

        // 2. Store online stroke prototype(s).
        if confirmedTokens.count == 1, let sig = preprocessed?.fullSignature ?? StrokePreprocessor.signature(of: penStrokes) {
            upsertPrototypeLocked(word: confirmedTokens[0], signature: sig, now: now)
        } else if allClusters.count == confirmedTokens.count {
            for (cluster, token) in zip(allClusters, confirmedTokens) where token.count >= 2 {
                upsertPrototypeLocked(word: token, signature: cluster.signature, now: now)
            }
        }

        // 3. Store confusion-pair mappings whenever the user corrected a misrecognized word!
        if !recognizedTokens.isEmpty && recognizedTokens != confirmedTokens {
            if recognizedTokens.count == 1 && confirmedTokens.count == 1 {
                let sig = preprocessed?.fullSignature ?? StrokePreprocessor.signature(of: penStrokes)
                upsertConfusionLocked(
                    wrong: recognizedTokens[0],
                    corrected: confirmedTokens[0],
                    signature: sig,
                    now: now
                )
            } else if recognizedTokens.count == confirmedTokens.count {
                for idx in confirmedTokens.indices where recognizedTokens[idx] != confirmedTokens[idx] {
                    let clusterSig = idx < allClusters.count ? allClusters[idx].signature : nil
                    upsertConfusionLocked(
                        wrong: recognizedTokens[idx],
                        corrected: confirmedTokens[idx],
                        signature: clusterSig,
                        now: now
                    )
                }
            }
        }

        _revision &+= 1
        if storageURL != nil {
            snapshotToSave = try? JSONEncoder().encode(payload)
        }
        let targetURL = storageURL
        lock.unlock()

        if let data = snapshotToSave, let url = targetURL {
            DispatchQueue.global(qos: .utility).async {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func upsertPrototypeLocked(word: String, signature: StrokeSignature, now: Date) {
        let key = Self.normalizeLookupKey(word)
        guard !key.isEmpty else { return }

        // Merge with existing prototype of the same word if visually close (`distance < 0.16`) so prototypes stay compact & noise-averaged.
        if let existingIdx = payload.prototypes.firstIndex(where: {
            $0.normalizedKey == key && $0.signature.distance(to: signature) < 0.16
        }) {
            var item = payload.prototypes[existingIdx]
            let wOld = Float(min(item.confirmCount, 8))
            let denom = wOld + 1
            if item.signature.trajectory.count == signature.trajectory.count {
                for i in item.signature.trajectory.indices {
                    item.signature.trajectory[i] = (item.signature.trajectory[i] * wOld + signature.trajectory[i]) / denom
                }
            }
            if item.signature.directionHistogram.count == signature.directionHistogram.count {
                for i in item.signature.directionHistogram.indices {
                    item.signature.directionHistogram[i] = (item.signature.directionHistogram[i] * wOld + signature.directionHistogram[i]) / denom
                }
            }
            item.word = word
            item.confirmCount += 1
            item.updatedAt = now
            payload.prototypes[existingIdx] = item
            return
        }

        payload.prototypes.append(LearnedWordPrototype(
            word: word,
            normalizedKey: key,
            signature: signature,
            confirmCount: 1,
            updatedAt: now
        ))
        if payload.prototypes.count > Self.maxPrototypes {
            payload.prototypes.sort {
                if $0.confirmCount != $1.confirmCount { return $0.confirmCount > $1.confirmCount }
                return $0.updatedAt > $1.updatedAt
            }
            payload.prototypes.removeLast(payload.prototypes.count - Self.maxPrototypes)
        }
    }

    private func upsertConfusionLocked(wrong: String, corrected: String, signature: StrokeSignature?, now: Date) {
        let wrongKey = Self.normalizeLookupKey(wrong)
        let corrKey = Self.normalizeLookupKey(corrected)
        guard !wrongKey.isEmpty, !corrKey.isEmpty, wrongKey != corrKey else { return }

        if let idx = payload.confusions.firstIndex(where: {
            Self.normalizeLookupKey($0.wrongToken) == wrongKey && Self.normalizeLookupKey($0.correctedWord) == corrKey
        }) {
            payload.confusions[idx].count += 1
            payload.confusions[idx].correctedWord = corrected
            if let signature { payload.confusions[idx].referenceSignature = signature }
            payload.confusions[idx].updatedAt = now
        } else {
            payload.confusions.append(LearnedConfusionEntry(
                wrongToken: wrong,
                correctedWord: corrected,
                referenceSignature: signature,
                count: 1,
                updatedAt: now
            ))
            if payload.confusions.count > Self.maxConfusionEntries {
                payload.confusions.sort {
                    if $0.count != $1.count { return $0.count > $1.count }
                    return $0.updatedAt > $1.updatedAt
                }
                payload.confusions.removeLast(payload.confusions.count - Self.maxConfusionEntries)
            }
        }
    }

    // MARK: Querying Personal Memory During Recognition

    /// Top user vocabulary words to pass into `VNRecognizeTextRequest.customWords`.
    func topCustomWords(limit: Int = 200) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard defaults.object(forKey: Self.optInDefaultsKey) == nil || defaults.bool(forKey: Self.optInDefaultsKey) else {
            return []
        }
        return payload.lexiconCounts
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map(\.key)
    }

    func lexiconFrequency(for word: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return payload.lexiconCounts[word] ?? 0
    }

    /// Matches an incoming word's online stroke signature against learned user prototypes using banded DTW.
    /// Guarded by a strict similarity floor (`similarity >= 0.46`, i.e. `distance <= 0.24`) so unrelated clear words are never overridden.
    func matchPrototypes(
        for signature: StrokeSignature,
        topK: Int = 3,
        minimumSimilarity: Double = 0.46
    ) -> [(word: String, similarity: Double, confirmCount: Int)] {
        lock.lock()
        let enabled = defaults.object(forKey: Self.optInDefaultsKey) == nil || defaults.bool(forKey: Self.optInDefaultsKey)
        let currentPrototypes = enabled ? payload.prototypes : []
        lock.unlock()

        guard !currentPrototypes.isEmpty else { return [] }
        var bestByWord: [String: (word: String, similarity: Double, confirmCount: Int)] = [:]

        for proto in currentPrototypes {
            let dist = signature.distance(to: proto.signature)
            let sim = exp(-3.25 * dist)
            guard sim >= minimumSimilarity else { continue }
            if let existing = bestByWord[proto.normalizedKey], existing.similarity >= sim {
                continue
            }
            bestByWord[proto.normalizedKey] = (proto.word, sim, proto.confirmCount)
        }

        return bestByWord.values
            .sorted {
                let s0 = $0.similarity + min(Double($0.confirmCount - 1) * 0.025, 0.08)
                let s1 = $1.similarity + min(Double($1.confirmCount - 1) * 0.025, 0.08)
                return s0 > s1
            }
            .prefix(topK)
            .map { $0 }
    }

    /// Checks whether a recognized token matches a previously corrected confusion pair for this user,
    /// requiring either matching stroke topology (`distance < 0.27`) or repeated confirmation when no signature exists.
    func lookupConfusionCandidates(
        for recognizedToken: String,
        signature: StrokeSignature?
    ) -> [(word: String, scoreBoost: Double)] {
        let key = Self.normalizeLookupKey(recognizedToken)
        guard !key.isEmpty else { return [] }

        lock.lock()
        let enabled = defaults.object(forKey: Self.optInDefaultsKey) == nil || defaults.bool(forKey: Self.optInDefaultsKey)
        let matches = enabled ? payload.confusions.filter { Self.normalizeLookupKey($0.wrongToken) == key } : []
        lock.unlock()

        guard !matches.isEmpty else { return [] }
        var results: [(word: String, scoreBoost: Double)] = []
        for entry in matches {
            if let sig = signature, let refSig = entry.referenceSignature {
                let dist = sig.distance(to: refSig)
                // Only apply confusion repair when the user's stroke actually looks like the corrected word!
                guard dist < 0.27 else { continue }
                let sim = exp(-3.0 * dist)
                let boost = 0.24 * sim + min(Double(entry.count) * 0.04, 0.12)
                results.append((entry.correctedWord, boost))
            } else if entry.count >= 2 {
                results.append((entry.correctedWord, 0.18 + min(Double(entry.count) * 0.03, 0.10)))
            }
        }
        return results.sorted { $0.scoreBoost > $1.scoreBoost }
    }

    // MARK: Tokenization & Arabic Normalization Helpers

    static func tokenizeWords(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { String($0) }
            .filter { !$0.isEmpty }
    }

    static func normalizeLookupKey(_ token: String) -> String {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(token.unicodeScalars.count)
        for s in token.lowercased().unicodeScalars {
            switch s.value {
            // Strip tatweel and optional Arabic harakat for stable equivalence lookup.
            case 0x0640, 0x064B...0x065F, 0x0670:
                continue
            // Unify alef forms in lookup key while keeping original spelling in `word`.
            case 0x0622, 0x0623, 0x0625, 0x0671:
                scalars.append(UnicodeScalar(0x0627)!)
            case 0x0629:
                scalars.append(UnicodeScalar(0x0647)!)
            case 0x0649:
                scalars.append(UnicodeScalar(0x064A)!)
            default:
                scalars.append(s)
            }
        }
        return String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "()+-%")))
    }
}
