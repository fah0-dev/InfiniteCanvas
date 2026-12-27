import Foundation
import Observation

/// Lightweight full-text and handwriting search index across all boards in the library.
///
/// Typed text, sticky notes, financial tables, KPI cards and section frames are indexed immediately,
/// while pen strokes are read asynchronously in the background via `HandwritingReader` (`Vision`) when
/// a board is saved so searching in `FileExplorerView` never stalls the interface.
@Observable
final class SearchIndexStore: @unchecked Sendable {
    static let shared = SearchIndexStore()

    private var entries: [UUID: String] = [:]
    @ObservationIgnored private let queue = DispatchQueue(label: "com.infinitecanvas.searchindex", qos: .utility)
    @ObservationIgnored private let indexURL: URL

    private init() {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let root = base.appendingPathComponent("InfiniteCanvas", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        indexURL = root.appendingPathComponent("SearchIndex.json")
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            var loaded: [UUID: String] = [:]
            for (k, v) in decoded {
                if let id = UUID(uuidString: k) { loaded[id] = v }
            }
            entries = loaded
        }
    }

    func matches(boardID: UUID, title: String, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return true }
        if title.lowercased().contains(trimmed) { return true }
        if let indexed = entries[boardID], indexed.contains(trimmed) { return true }
        return false
    }

    func snippet(for boardID: UUID, query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, let indexed = entries[boardID],
              let range = indexed.range(of: trimmed) else { return nil }
        let start = indexed.index(range.lowerBound, offsetBy: -24, limitedBy: indexed.startIndex) ?? indexed.startIndex
        let end = indexed.index(range.upperBound, offsetBy: 36, limitedBy: indexed.endIndex) ?? indexed.endIndex
        return "…" + String(indexed[start..<end]).replacingOccurrences(of: "\n", with: " ") + "…"
    }

    /// Indexes typed elements immediately and schedules background handwriting OCR when pen ink exists.
    func updateIndex(for boardID: UUID, elements: [BoardElement], recognizeHandwriting: Bool = true) {
        let typed = elements
            .map(\.searchableText)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .lowercased()

        Task { @MainActor in
            self.entries[boardID] = typed
            self.saveSnapshot(self.entries)
        }

        let ink = elements.filter(\.isPenStroke)
        guard recognizeHandwriting, !ink.isEmpty, ink.count <= 450 else { return }
        Task.detached(priority: .utility) {
            let recognized = (try? await HandwritingReader.text(in: ink))?.lowercased() ?? ""
            guard !recognized.isEmpty else { return }
            let combined = typed.isEmpty ? recognized : "\(typed)\n\(recognized)"
            await MainActor.run {
                self.entries[boardID] = combined
                self.saveSnapshot(self.entries)
            }
        }
    }

    func remove(boardID: UUID) {
        entries.removeValue(forKey: boardID)
        saveSnapshot(entries)
    }

    private func saveSnapshot(_ snapshot: [UUID: String]) {
        let url = indexURL
        let stringKeyed = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.key.uuidString, $0.value) })
        queue.async {
            if let data = try? JSONEncoder().encode(stringKeyed) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
