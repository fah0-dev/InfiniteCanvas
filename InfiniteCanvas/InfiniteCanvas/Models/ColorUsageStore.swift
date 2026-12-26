import Foundation
import Observation

/// Counts how often each color is drawn with, so the panels can offer the most used ones first.
@Observable
final class ColorUsageStore {
    enum Slot: String {
        case ink
        case highlighter

        var defaults: [RGBAColor] {
            self == .ink ? Palette.strokeColors : Palette.highlightColors
        }
    }

    private struct Entry: Codable {
        var color: RGBAColor
        var count: Int
        var lastUsed: Date
    }

    static let shared = ColorUsageStore(storage: .standard)

    @ObservationIgnored private let storage: UserDefaults
    private var entries: [String: [Entry]] = [:]
    @ObservationIgnored private var unsaved: Set<String> = []
    private static let maxEntries = 48

    init(storage: UserDefaults) {
        self.storage = storage
        for slot in [Slot.ink, .highlighter] {
            guard let data = storage.data(forKey: Self.key(slot)),
                  let saved = try? JSONDecoder().decode([Entry].self, from: data) else { continue }
            entries[slot.rawValue] = saved
        }
    }

    private static func key(_ slot: Slot) -> String { "colorUsage.\(slot.rawValue)" }

    func record(_ color: RGBAColor, slot: Slot) {
        var list = entries[slot.rawValue] ?? []
        if let index = list.firstIndex(where: { $0.color == color }) {
            list[index].count += 1
            list[index].lastUsed = .now
        } else {
            list.append(Entry(color: color, count: 1, lastUsed: .now))
        }
        if list.count > Self.maxEntries {
            // Drop the color that has gone unused the longest.
            if let oldest = list.indices.min(by: { list[$0].lastUsed < list[$1].lastUsed }) {
                list.remove(at: oldest)
            }
        }
        entries[slot.rawValue] = list
        unsaved.insert(slot.rawValue)
    }

    /// Writes the counts to disk. Called with the board's own saves instead of after every stroke.
    func save() {
        for slot in [Slot.ink, .highlighter] where unsaved.contains(slot.rawValue) {
            if let data = try? JSONEncoder().encode(entries[slot.rawValue] ?? []) {
                storage.set(data, forKey: Self.key(slot))
            }
        }
        unsaved = []
    }

    /// Most used first; the built-in colors fill the remaining places until there is enough history.
    func mostUsed(_ slot: Slot, limit: Int) -> [RGBAColor] {
        let used = (entries[slot.rawValue] ?? [])
            .sorted { ($0.count, $0.lastUsed) > ($1.count, $1.lastUsed) }
            .map(\.color)
        let fill = slot.defaults.filter { !used.contains($0) }
        return Array((used + fill).prefix(limit))
    }
}
