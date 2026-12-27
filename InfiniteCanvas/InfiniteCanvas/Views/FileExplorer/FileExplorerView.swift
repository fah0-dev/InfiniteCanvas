import SwiftUI
import SwiftData
import UniformTypeIdentifiers

enum ExplorerLayout: String {
    case grid
    case list
}

struct BoardRoute: Hashable {
    let boardID: UUID
}

struct FileExplorerView: View {
    var body: some View {
        NavigationStack {
            ExplorerContentView(parentID: nil, isRoot: true)
        }
        .tint(.accent)
    }
}

struct BoardRouteView: View {
    let boardID: UUID
    @Query private var matches: [FileItem]

    init(boardID: UUID) {
        self.boardID = boardID
        let target = boardID
        _matches = Query(filter: #Predicate<FileItem> { $0.itemID == target })
    }

    var body: some View {
        if let item = matches.first, !item.isFolder {
            BoardView(item: item)
        } else {
            ContentUnavailableView(
                "Board Not Found",
                systemImage: "questionmark.folder",
                description: Text("This board may have been deleted.")
            )
            .background(Color.appBackground.ignoresSafeArea())
        }
    }
}

struct ExplorerContentView: View {
    let parentID: UUID?
    let isRoot: Bool

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \FileItem.name) private var allItems: [FileItem]
    @AppStorage("explorerLayout") private var layoutRaw = ExplorerLayout.grid.rawValue

    @State private var searchText = ""
    @State private var renamingItem: FileItem?
    @State private var renameText = ""
    @State private var deletingItem: FileItem?
    @State private var movingItem: FileItem?
    @State private var openedBoard: BoardRoute?
    @State private var showArchiveImporter = false
    @State private var showDiagnostics = false
    @State private var libraryError: String?

    private var library: FileLibrary { FileLibrary(context: modelContext) }
    private let diagnostics = CrashDiagnostics.shared
    private let searchIndex = SearchIndexStore.shared

    init(parentID: UUID?, isRoot: Bool) {
        self.parentID = parentID
        self.isRoot = isRoot
    }

    private var layout: ExplorerLayout {
        ExplorerLayout(rawValue: layoutRaw) ?? .grid
    }

    private var folder: FileItem? {
        guard let parentID else { return nil }
        return allItems.first { $0.itemID == parentID }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayedItems: [FileItem] {
        let base: [FileItem]
        if isSearching {
            base = allItems.filter { item in
                searchIndex.matches(boardID: item.itemID, title: item.name, query: searchText)
            }
        } else {
            base = allItems.filter { $0.parentID == parentID }
        }
        return base.sorted { lhs, rhs in
            if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private var pageTitle: String {
        isRoot ? "Boards" : (folder?.name ?? "Folder")
    }

    var body: some View {
        ZStack {
            Color.appBackground.ignoresSafeArea()

            if displayedItems.isEmpty {
                if isSearching {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    emptyState
                }
            } else {
                content
            }
        }
        .navigationTitle(pageTitle)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: "Search boards, notes & handwriting…")
        .toolbar { toolbarContent }
        .navigationDestination(for: UUID.self) { folderID in
            ExplorerContentView(parentID: folderID, isRoot: false)
        }
        .navigationDestination(item: $openedBoard) { route in
            BoardRouteView(boardID: route.boardID)
        }
        .fileImporter(
            isPresented: $showArchiveImporter,
            allowedContentTypes: [.data, .json],
            allowsMultipleSelection: false
        ) { result in
            handleArchiveImport(result)
        }
        .sheet(isPresented: $showDiagnostics) {
            DiagnosticsSheet()
        }
        .alert("File Error", isPresented: Binding(
            get: { libraryError != nil },
            set: { if !$0 { libraryError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(libraryError ?? "")
        }
        .alert("Rename", isPresented: renameBinding) {
            TextField("Name", text: $renameText)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) { renamingItem = nil }
            Button("Save") {
                if let item = renamingItem {
                    library.rename(item, to: renameText)
                }
                renamingItem = nil
            }
        } message: {
            Text(renamingItem?.isFolder == true ? "Choose a new name for this folder." : "Choose a new name for this board.")
        }
        .confirmationDialog(deleteTitle, isPresented: deleteBinding, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let item = deletingItem {
                    library.delete(item)
                }
                deletingItem = nil
            }
            Button("Cancel", role: .cancel) { deletingItem = nil }
        } message: {
            Text("This can't be undone.")
        }
        .sheet(item: $movingItem) { item in
            MoveSheet(item: item)
        }
        .onOpenURL { url in
            guard isRoot else { return }
            importArchiveURL(url)
        }
    }

    // MARK: Content

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isRoot && !isSearching {
                    Text("Sketches, study maps, feasibility plans and budgets — saved automatically.")
                        .font(Theme.uiFont(15))
                        .foregroundStyle(Color.textSecondary)
                        .padding(.horizontal, 2)
                }

                if layout == .grid && !isSearching {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 24, alignment: .top)],
                        alignment: .leading,
                        spacing: 26
                    ) {
                        ForEach(displayedItems) { item in
                            gridTile(for: item)
                        }
                    }
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(displayedItems) { item in
                            listRow(for: item)
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 6)
            .padding(.bottom, 40)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(Color.accentSoft)
                    .frame(width: 108, height: 108)
                Image(systemName: isRoot ? "pencil.and.outline" : "folder")
                    .font(.system(size: 40, weight: .medium))
                    .foregroundStyle(Color.accent)
            }

            VStack(spacing: 6) {
                Text(isRoot ? "Your whiteboard starts here" : "This folder is empty")
                    .font(Theme.uiFont(22, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                Text(isRoot
                     ? "Create an infinite board or pick a study, business or financial template."
                     : "Add a board or a folder to keep things organized.")
                    .font(Theme.uiFont(15))
                    .foregroundStyle(Color.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
            }

            HStack(spacing: 12) {
                Button {
                    createBoard()
                } label: {
                    Label("New Board", systemImage: "plus")
                        .font(Theme.uiFont(15, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.accent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)

                Menu {
                    ForEach(BoardTemplateKind.allCases) { template in
                        Button {
                            createFromTemplate(template)
                        } label: {
                            Label(template.title, systemImage: template.symbolName)
                        }
                    }
                } label: {
                    Label("Templates", systemImage: "square.grid.2x2")
                        .font(Theme.uiFont(15, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)

                Button {
                    createFolder()
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .font(Theme.uiFont(15, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .padding(32)
    }

    // MARK: Tiles

    @ViewBuilder
    private func gridTile(for item: FileItem) -> some View {
        ZStack(alignment: .topTrailing) {
            if item.isFolder {
                NavigationLink(value: item.itemID) {
                    FolderCardView(name: item.name, itemCount: directChildCount(of: item.itemID))
                }
                .buttonStyle(.plain)
                .contextMenu { itemMenu(for: item) }
            } else {
                Button {
                    openedBoard = BoardRoute(boardID: item.itemID)
                } label: {
                    BoardCardView(item: item)
                }
                .buttonStyle(.plain)
                .contextMenu { itemMenu(for: item) }
            }

            Menu {
                itemMenu(for: item)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(Color.panel.opacity(0.92), in: Circle())
                    .overlay(Circle().stroke(Color.panelBorder, lineWidth: 1))
            }
            .padding(8)
            .accessibilityLabel("More actions for \(item.name)")
        }
    }

    @ViewBuilder
    private func listRow(for item: FileItem) -> some View {
        ZStack(alignment: .trailing) {
            if item.isFolder {
                NavigationLink(value: item.itemID) {
                    rowContent(for: item)
                }
                .buttonStyle(.plain)
                .contextMenu { itemMenu(for: item) }
            } else {
                Button {
                    openedBoard = BoardRoute(boardID: item.itemID)
                } label: {
                    rowContent(for: item)
                }
                .buttonStyle(.plain)
                .contextMenu { itemMenu(for: item) }
            }

            Menu {
                itemMenu(for: item)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .padding(.trailing, 8)
            .accessibilityLabel("More actions for \(item.name)")
        }
    }

    private func rowContent(for item: FileItem) -> some View {
        let snippet = isSearching ? searchIndex.snippet(for: item.itemID, query: searchText) : nil
        return FileRowContent(
            title: item.name,
            subtitle: snippet ?? ItemDateText.edited(item.updatedAt),
            detail: item.isFolder ? itemCountText(directChildCount(of: item.itemID)) : nil,
            thumbnailName: item.thumbnailName,
            isFolder: item.isFolder
        )
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.panelBorder, lineWidth: 1)
        )
    }

    // MARK: Menus

    @ViewBuilder
    private func itemMenu(for item: FileItem) -> some View {
        if !item.isFolder {
            Button {
                openedBoard = BoardRoute(boardID: item.itemID)
            } label: {
                Label("Open", systemImage: "arrow.up.forward.app")
            }
        }
        Button {
            beginRename(item)
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button {
            library.duplicate(item)
        } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }
        Button {
            movingItem = item
        } label: {
            Label("Move To…", systemImage: "folder")
        }
        Divider()
        Button(role: .destructive) {
            deletingItem = item
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Button {
                    createBoard()
                } label: {
                    Label("New Board", systemImage: "square.and.pencil")
                }

                Menu {
                    ForEach(BoardTemplateKind.allCases) { template in
                        Button {
                            createFromTemplate(template)
                        } label: {
                            Label(template.title, systemImage: template.symbolName)
                        }
                    }
                } label: {
                    Label("New from Template", systemImage: "square.grid.2x2")
                }

                Button {
                    createFolder()
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }

                Divider()

                Button {
                    showArchiveImporter = true
                } label: {
                    Label("Import Board (.icboard)", systemImage: "square.and.arrow.down")
                }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .accessibilityLabel("Add board or folder")

            Button {
                layoutRaw = layout == .grid ? ExplorerLayout.list.rawValue : ExplorerLayout.grid.rawValue
            } label: {
                Image(systemName: layout == .grid ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityLabel(layout == .grid ? "Switch to list view" : "Switch to grid view")

            Button {
                showDiagnostics = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: diagnostics.unreadCount > 0 ? "exclamationmark.shield.fill" : "checkmark.shield")
                        .foregroundStyle(diagnostics.unreadCount > 0 ? Color.danger : Color.textSecondary)
                    if diagnostics.unreadCount > 0 {
                        Circle()
                            .fill(Color.danger)
                            .frame(width: 8, height: 8)
                            .offset(x: 3, y: -2)
                    }
                }
            }
            .accessibilityLabel("Crash and hang logs")
        }
    }

    // MARK: Helpers

    private var renameBinding: Binding<Bool> {
        Binding(
            get: { renamingItem != nil },
            set: { if !$0 { renamingItem = nil } }
        )
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { deletingItem != nil },
            set: { if !$0 { deletingItem = nil } }
        )
    }

    private var deleteTitle: String {
        guard let item = deletingItem else { return "Delete?" }
        return item.isFolder ? "Delete “\(item.name)” and everything in it?" : "Delete “\(item.name)”?"
    }

    private func beginRename(_ item: FileItem) {
        renameText = item.name
        renamingItem = item
    }

    private func createBoard() {
        let item = library.createBoard(in: parentID)
        openedBoard = BoardRoute(boardID: item.itemID)
    }

    private func createFromTemplate(_ template: BoardTemplateKind) {
        guard let item = library.createBoard(fromTemplate: template, in: parentID, isDark: colorScheme == .dark) else {
            libraryError = "Couldn't save the template. Check available storage and try again."
            return
        }
        openedBoard = BoardRoute(boardID: item.itemID)
    }

    private func createFolder() {
        library.createFolder(in: parentID)
    }

    private func handleArchiveImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure = result { libraryError = "The selected file couldn't be opened." }
            return
        }
        importArchiveURL(url)
    }

    private func importArchiveURL(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let imported = library.importBoardArchive(from: data, in: parentID, isDark: colorScheme == .dark) else {
            libraryError = "Check that the file is a valid .icboard archive and that there is space to save it."
            return
        }
        openedBoard = BoardRoute(boardID: imported.itemID)
    }

    private func directChildCount(of folderID: UUID) -> Int {
        allItems.filter { $0.parentID == folderID }.count
    }

    private func itemCountText(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }
}
