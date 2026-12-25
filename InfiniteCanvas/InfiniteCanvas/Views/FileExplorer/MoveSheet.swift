import SwiftUI
import SwiftData

struct MoveSheet: View {
    let item: FileItem

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \FileItem.name) private var allItems: [FileItem]
    @State private var destination: UUID?

    private var library: FileLibrary { FileLibrary(context: modelContext) }

    private var blockedIDs: Set<UUID> {
        guard item.isFolder else { return [] }
        return Set([item.itemID]).union(library.descendantFolderIDs(of: item.itemID))
    }

    private var folderOptions: [FileItem] {
        let blocked = blockedIDs
        return allItems
            .filter { $0.isFolder && !blocked.contains($0.itemID) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var canConfirm: Bool {
        destination != item.parentID && library.canMove(item, into: destination)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    locationRow(title: "Boards", systemImage: "house.fill", target: nil, depth: 0)
                } header: {
                    Text("Home")
                }

                Section {
                    ForEach(folderOptions) { folder in
                        locationRow(
                            title: folder.name,
                            systemImage: "folder.fill",
                            target: folder.itemID,
                            depth: max(library.path(of: folder.itemID).count - 1, 0)
                        )
                    }
                } header: {
                    Text("Folders")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Move “\(item.name)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        library.move(item, into: destination)
                        dismiss()
                    }
                    .disabled(!canConfirm)
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            destination = item.parentID
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func locationRow(title: String, systemImage: String, target: UUID?, depth: Int) -> some View {
        Button {
            destination = target
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.accent)
                    .frame(width: 24)
                Text(title)
                    .font(Theme.uiFont(16, weight: .medium))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                Spacer()
                if destination == target {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.accent)
                }
            }
            .padding(.leading, CGFloat(depth) * 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
