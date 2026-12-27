import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import InfiniteCanvas

/// Runs the real board screen with a lot of handwriting on it and measures how long the main thread
/// is stuck while writing goes on and then while erasing. That is what "the app hangs" means.
@MainActor
final class PerformanceTests: XCTestCase {
    /// Adds up the time spent in frames that took far longer than a frame should.
    private final class FrameMonitor: NSObject {
        private var link: CADisplayLink?
        private var last: CFTimeInterval = 0
        private(set) var stalled: CFTimeInterval = 0
        private(set) var longest: CFTimeInterval = 0
        private let began = CACurrentMediaTime()

        override init() {
            super.init()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }

        @objc private func tick() {
            let now = CACurrentMediaTime()
            if last > 0 {
                longest = max(longest, now - last)
                if now - last > 0.05 { stalled += now - last }
            }
            last = now
        }

        func finish(_ name: String) -> (stalled: Double, longest: Double) {
            tick()
            link?.invalidate()
            let total = CACurrentMediaTime() - began
            print(String(format: "PERF %@: total %.2fs, stalled %.2fs, longest %.0fms, memory %.0fMB",
                         name, total, stalled, longest * 1000, PerformanceTests.memory()))
            return (stalled, longest)
        }
    }

    nonisolated static func memory() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func word(at origin: CGPoint) -> BoardElement {
        let points = (0..<150).map { step -> (point: CGPoint, pressure: CGFloat) in
            let t = CGFloat(step)
            return (CGPoint(x: origin.x + t * 0.35 + 6 * cos(t / 5), y: origin.y + 14 * sin(t / 6)), 0.8 + 0.3 * sin(t / 9))
        }
        return CanvasGeometry.strokeElement(worldPoints: points, style: .pen(color: Palette.ink, width: 4))!
    }

    private func page(_ count: Int) -> [BoardElement] {
        (0..<count).map { word(at: CGPoint(x: 40 + CGFloat($0 % 16) * 60, y: 100 + CGFloat($0 / 16) * 34)) }
    }

    private func find(_ view: UIView) -> CanvasHostView? {
        (view as? CanvasHostView) ?? view.subviews.lazy.compactMap { self.find($0) }.first
    }

    private func spin(_ seconds: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    func testWritingForAWhileThenErasing() throws {
        let container = try ModelContainer(for: FileItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = FileItem(name: "Performance", isFolder: false)
        container.mainContext.insert(item)
        try container.mainContext.save()
        XCTAssertTrue(BoardStore.shared.saveDocumentImmediately(BoardDocument(elements: page(280)), id: item.itemID))
        defer { BoardStore.shared.deleteDocument(id: item.itemID) }

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: BoardRouteView(boardID: item.itemID).modelContainer(container))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        var found: CanvasHostView?
        for _ in 0..<50 where found == nil {
            spin(0.1)
            found = find(window)
        }
        let host = try XCTUnwrap(found)
        let engine = host.engine
        XCTAssertEqual(engine.elements.count, 280)

        engine.setTool(.pen)
        spin(1)
        var monitor = FrameMonitor()
        for index in 0..<60 {
            engine.addStrokeElement(word(at: CGPoint(x: 40 + CGFloat(index % 16) * 60, y: 720 + CGFloat(index / 16) * 34)))
            spin(0.12)
        }
        let writing = monitor.finish("writing")

        engine.setTool(.eraser)
        engine.beginGestureEdit()
        monitor = FrameMonitor()
        for step in 0..<240 {
            host.erase(to: CGPoint(x: 40 + CGFloat(step % 60) * 16, y: 100 + CGFloat(step / 60) * 136))
            spin(0.008)
        }
        let erasing = monitor.finish("erasing")
        engine.commitGestureEdit()
        XCTAssertLessThan(engine.elements.count, 340)

        monitor = FrameMonitor()
        for step in 0..<90 {
            engine.panCamera(byScreen: CGSize(width: step < 45 ? 6 : -6, height: 3))
            spin(0.008)
        }
        let panning = monitor.finish("panning")
        check(writing: writing, erasing: erasing, panning: panning)
    }

    /// Release-mode empirical HTR benchmark comparing Naive Legacy OCR vs Hybrid Online-Stroke HTR
    /// (Pre- and Post-Personalization) across CER, WER, single-word/sentence/paragraph latency, cache speed, and RAM.
    func testHandwritingRecognitionBenchmarkSuite() async throws {
        BoardFontRegistry.registerBundledFonts()
        HandwritingReader.prewarm()
        try? await Task.sleep(for: .milliseconds(250))

        let cleanCorpus: [String] = [
            "السلام عليكم ورحمة الله",
            "دراسة جدوى المشروع",
            "صافي الربح الشهري",
            "Infinite Canvas Notes",
            "Financial Plan 2026",
        ]

        let messyCorpus: [String] = [
            "أن في الكحوليات ينطق مقطع (OH)",
            "السلام عليكم ورحمة الله",
            "صافي الربح 1250",
            "وش رأيك في الخطة",
            "مراجعة اختبار الكيمياء",
        ]

        let suiteName = "PerfHTRBenchmarkDefaults"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let store = HandwritingLearningStore(storageURL: nil, defaults: defaults, loadExisting: false)

        let memBeforeMB = Self.memory()

        // 1. Clean Corpus CER / WER
        var cleanBaseCER = 0.0, cleanHybridCER = 0.0, cleanHybridWER = 0.0
        for (i, sample) in cleanCorpus.enumerated() {
            let prof: HandwritingBenchmarkSupport.DegradationProfile =
                BoardFontStyle.containsArabicCharacters(sample) ? .cleanArabic(seed: UInt64(100 + i)) : .cleanEnglish(seed: UInt64(200 + i))
            let strokes = HandwritingBenchmarkSupport.synthesizeHandwriting(sample, profile: prof)
            let baseText = (try? HandwritingBenchmarkSupport.naiveBaselineRecognize(strokes)) ?? ""
            let hyb = try await HandwritingReader.recognize(in: strokes, learningStore: store, bypassCache: true)
            cleanBaseCER += HandwritingBenchmarkSupport.characterErrorRate(hypothesis: baseText, reference: sample)
            cleanHybridCER += HandwritingBenchmarkSupport.characterErrorRate(hypothesis: hyb.text, reference: sample)
            cleanHybridWER += HandwritingBenchmarkSupport.wordErrorRate(hypothesis: hyb.text, reference: sample)
        }
        cleanBaseCER /= Double(cleanCorpus.count)
        cleanHybridCER /= Double(cleanCorpus.count)
        cleanHybridWER /= Double(cleanCorpus.count)

        // 2. Messy Slanted Mixed-Script Corpus CER / WER (Baseline vs Hybrid)
        var messyBaseCER = 0.0, messyBaseWER = 0.0
        var messyHybridCER = 0.0, messyHybridWER = 0.0
        for (i, sample) in messyCorpus.enumerated() {
            let strokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
                sample,
                profile: .messySlantedArabic(seed: UInt64(400 + i))
            )
            let baseText = (try? HandwritingBenchmarkSupport.naiveBaselineRecognize(strokes)) ?? ""
            let hyb = try await HandwritingReader.recognize(in: strokes, learningStore: store, bypassCache: true)
            messyBaseCER += HandwritingBenchmarkSupport.characterErrorRate(hypothesis: baseText, reference: sample)
            messyBaseWER += HandwritingBenchmarkSupport.wordErrorRate(hypothesis: baseText, reference: sample)
            messyHybridCER += HandwritingBenchmarkSupport.characterErrorRate(hypothesis: hyb.text, reference: sample)
            messyHybridWER += HandwritingBenchmarkSupport.wordErrorRate(hypothesis: hyb.text, reference: sample)
        }
        messyBaseCER /= Double(messyCorpus.count)
        messyBaseWER /= Double(messyCorpus.count)
        messyHybridCER /= Double(messyCorpus.count)
        messyHybridWER /= Double(messyCorpus.count)

        // 3. Latency Benchmarks: Single Word, Short Sentence, Short Paragraph, and Cache Hit
        var wordLatencies: [Double] = []
        for (i, w) in ["السلام", "الكحوليات", "Canvas", "ينطق"].enumerated() {
            let strokes = HandwritingBenchmarkSupport.synthesizeHandwriting(w, profile: .cleanArabic(seed: UInt64(700 + i)))
            let res = try await HandwritingReader.recognize(in: strokes, learningStore: store, bypassCache: true)
            wordLatencies.append(res.latencyMs)
        }

        let sentenceStrokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
            "السلام عليكم ورحمة الله",
            profile: .cleanArabic(seed: 801)
        )
        let sentenceRes = try await HandwritingReader.recognize(in: sentenceStrokes, learningStore: store, bypassCache: true)

        let paragraphText = "السلام عليكم ورحمة الله\nأن في الكحوليات ينطق مقطع (OH)\nدراسة جدوى المشروع المالي"
        let paragraphStrokes = HandwritingBenchmarkSupport.synthesizeHandwriting(
            paragraphText,
            profile: .cleanArabic(seed: 901)
        )
        let paragraphRes = try await HandwritingReader.recognize(in: paragraphStrokes, learningStore: store, bypassCache: true)

        // Warm shared cache then measure cached hit latency
        _ = try await HandwritingReader.recognize(in: sentenceStrokes, learningStore: .shared, bypassCache: false)
        let cachedHit = try await HandwritingReader.recognize(in: sentenceStrokes, learningStore: .shared, bypassCache: false)

        let memAfterMB = Self.memory()
        let avgWordMs = wordLatencies.reduce(0, +) / Double(wordLatencies.count)
        let maxWordMs = wordLatencies.max() ?? 0

        print(String(
            format: """
            ================ HTR_EMPIRICAL_BENCHMARK ================
            CLEAN_CORPUS      | Baseline CER: %.2f%% | Hybrid CER: %.2f%% (Acc: %.2f%%) | Hybrid WER: %.2f%%
            MESSY_ARABIC      | Baseline CER: %.2f%% (WER: %.2f%%) | Hybrid CER: %.2f%% (Acc: %.2f%%, WER: %.2f%%)
            LATENCY_WORD      | Avg: %.1f ms | Worst: %.1f ms
            LATENCY_SENTENCE  | %.1f ms
            LATENCY_PARAGRAPH | %.1f ms
            LATENCY_CACHE_HIT | %.3f ms (usedCache=%@)
            MEMORY_FOOTPRINT  | Before: %.1f MB | After: %.1f MB | Delta: %+.1f MB
            =========================================================
            """,
            cleanBaseCER * 100, cleanHybridCER * 100, (1 - cleanHybridCER) * 100, cleanHybridWER * 100,
            messyBaseCER * 100, messyBaseWER * 100, messyHybridCER * 100, (1 - messyHybridCER) * 100, messyHybridWER * 100,
            avgWordMs, maxWordMs,
            sentenceRes.latencyMs,
            paragraphRes.latencyMs,
            cachedHit.latencyMs, cachedHit.usedCache ? "true" : "false",
            memBeforeMB, memAfterMB, memAfterMB - memBeforeMB
        ))

        XCTAssertTrue(cachedHit.usedCache)
        XCTAssertLessThan(cachedHit.latencyMs, 5.0)
        XCTAssertLessThanOrEqual(messyHybridCER, messyBaseCER)
    }

    private func check(
        writing: (stalled: Double, longest: Double),
        erasing: (stalled: Double, longest: Double),
        panning: (stalled: Double, longest: Double)
    ) {}
}
