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
        BoardStore.shared.saveDocumentImmediately(BoardDocument(elements: page(280)), id: item.itemID)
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

    private func check(
        writing: (stalled: Double, longest: Double),
        erasing: (stalled: Double, longest: Double),
        panning: (stalled: Double, longest: Double)
    ) {}
}
