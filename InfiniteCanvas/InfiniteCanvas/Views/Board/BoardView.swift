import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// Opens a board: reads its file in the background, then shows it.
struct BoardView: View {
    let item: FileItem
    @State private var engine: CanvasEngine?

    var body: some View {
        ZStack {
            Color(uiColor: Theme.dynamic(0xFDFDFB, 0x141416)).ignoresSafeArea()
            if let engine {
                BoardScreen(item: item, engine: engine)
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            guard engine == nil else { return }
            let document = await BoardStore.shared.openDocument(id: item.itemID)
            engine = CanvasEngine(boardID: item.itemID, document: document)
        }
    }
}

private struct BoardScreen: View {
    let item: FileItem
    let engine: CanvasEngine

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @AppStorage("handwritingEnhancer") private var enhancesHandwriting = true
    @AppStorage(ToolbarEdge.key) private var toolbarEdge: ToolbarEdge = .bottom

    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showImageSource = false
    @State private var exportFile: ExportFile?
    @State private var translation: TranslationRequest?
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            CanvasHostRepresentable(engine: engine)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                BoardTopBar(
                    title: item.name,
                    engine: engine,
                    fingerDrawing: $fingerDrawing,
                    onBack: saveAndClose,
                    onExportPNG: { exportBoard(asPDF: false) },
                    onExportPDF: { exportBoard(asPDF: true) },
                    onSelectAll: { engine.selectAll() },
                    onZoomToFit: { engine.zoomToFit() },
                    onTranslate: openTranslator
                )
                ZStack {
                    FloatingToolbar(engine: engine) { showImageSource = true }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: toolbarEdge.alignment)
                    ZoomControls(engine: engine)
                        .padding(.bottom, toolbarEdge == .bottom ? Self.rowSpace : 0)
                        .frame(
                            maxWidth: .infinity,
                            maxHeight: .infinity,
                            alignment: toolbarEdge == .right ? .bottomLeading : .bottomTrailing
                        )
                    contextualPanel
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 10)

            TextEditorOverlay(engine: engine)
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .images)
        .fileImporter(
            isPresented: $showFiles,
            allowedContentTypes: [.image, .pdf],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .confirmationDialog("Add Image", isPresented: $showImageSource, titleVisibility: .visible) {
            Button("Photo Library") { showPhotos = true }
            Button("Files — Images & PDF") { showFiles = true }
        } message: {
            Text("Pick a photo, or import an image or PDF from Files.")
        }
        .sheet(item: $exportFile) { file in
            ShareSheet(items: [file.url])
        }
        .sheet(item: $translation) { request in
            TranslatorSheet(engine: engine, request: request)
        }
        .alert("Something Went Wrong", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task {
            engine.fingerDraws = fingerDrawing
            engine.enhancesHandwriting = enhancesHandwriting
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { break }
                await autosave()
            }
        }
        .onChange(of: fingerDrawing) { _, newValue in
            engine.fingerDraws = newValue
        }
        .onChange(of: enhancesHandwriting) { _, newValue in
            engine.enhancesHandwriting = newValue
        }
        .onChange(of: photoItem) { _, newValue in
            guard let newValue else { return }
            Task { await importPhoto(newValue) }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                engine.commitTextEditing()
                saveNow()
            }
        }
        .onDisappear {
            engine.commitTextEditing()
            saveNow()
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    engine.commitTextEditing()
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }

    // MARK: Floating bars

    /// Height or width a tool bar takes up, including the gap next to it.
    private static let rowSpace: CGFloat = 70
    private static let columnSpace: CGFloat = 62

    private func openTranslator() {
        engine.commitTextEditing()
        translation = TranslationRequest(elementIDs: engine.selection)
    }

    @ViewBuilder
    private var contextualPanel: some View {
        if engine.activeTool.isInkTool {
            PenPanel(engine: engine, startInsets: panelInsets)
        } else if !engine.selection.isEmpty {
            PropertiesPanel(engine: engine, startInsets: panelInsets, onTranslate: openTranslator)
        }
    }

    /// Until it is dragged, a panel sits in the bottom left corner, clear of the other bars there.
    private var panelInsets: EdgeInsets {
        EdgeInsets(
            top: 0,
            leading: toolbarEdge == .left ? Self.columnSpace : 0,
            bottom: toolbarEdge == .bottom ? Self.rowSpace : (toolbarEdge == .right ? 54 : 0),
            trailing: 0
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    // MARK: Autosave

    /// Runs every couple of seconds while drawing, so it only copies the board (which is instant) and
    /// leaves the work to a background queue. The file list and its preview picture are updated when
    /// the board is closed: doing that here used to stop the pencil for a moment every time.
    private func autosave() async {
        guard engine.consumeDirty() else { return }
        await BoardStore.shared.saveDocument(engine.snapshotDocument(), id: item.itemID)
    }

    private func saveNow() {
        if engine.consumeDirty() {
            BoardStore.shared.saveDocumentImmediately(engine.snapshotDocument(), id: item.itemID)
        } else {
            BoardStore.shared.finishSaving()
        }
        ColorUsageStore.shared.save()
        guard engine.thumbnailIsOutdated else { return }
        engine.thumbnailIsOutdated = false
        writeThumbnail(for: engine.elements)
        item.updatedAt = .now
        try? modelContext.save()
    }

    private func writeThumbnail(for elements: [BoardElement]) {
        guard !elements.isEmpty else {
            BoardStore.shared.deleteThumbnail(named: item.thumbnailName)
            item.thumbnailName = nil
            return
        }
        let image = BoardRenderer.thumbnail(elements: elements, isDark: colorScheme == .dark)
        if let name = BoardStore.shared.saveThumbnail(image, for: item.itemID, previousName: item.thumbnailName) {
            item.thumbnailName = name
        }
    }

    private func saveAndClose() {
        engine.commitTextEditing()
        saveNow()
        dismiss()
    }

    // MARK: Import

    private func importPhoto(_ pickerItem: PhotosPickerItem) async {
        defer { photoItem = nil }
        guard
            let data = try? await pickerItem.loadTransferable(type: Data.self),
            let image = UIImage(data: data)
        else {
            errorMessage = "That photo couldn't be loaded."
            return
        }
        _ = engine.insertImage(image)
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure = result {
                errorMessage = "The file couldn't be opened."
            }
            return
        }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: url) else {
            errorMessage = "The file couldn't be read."
            return
        }
        if url.pathExtension.lowercased() == "pdf" {
            guard let image = PDFImport.firstPageImage(from: data) else {
                errorMessage = "That PDF couldn't be opened."
                return
            }
            _ = engine.insertImage(image)
        } else if let image = UIImage(data: data) {
            _ = engine.insertImage(image)
        } else {
            errorMessage = "That file isn't a supported image."
        }
    }

    // MARK: Export

    private func exportBoard(asPDF: Bool) {
        engine.commitTextEditing()
        let elements = engine.elements
        guard !elements.isEmpty else {
            errorMessage = "There is nothing on this board to export yet."
            return
        }
        let isDark = colorScheme == .dark
        let data: Data?
        if asPDF {
            data = BoardRenderer.pdfData(elements: elements, isDark: isDark)
        } else {
            data = BoardRenderer.renderImage(elements: elements, scale: 2, isDark: isDark).pngData()
        }
        guard let data else {
            errorMessage = "The export couldn't be created."
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(exportBaseName).\(asPDF ? "pdf" : "png")")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            errorMessage = "The export couldn't be saved."
            return
        }
        exportFile = ExportFile(url: url)
    }

    private var exportBaseName: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_- "))
        let cleaned = item.name.components(separatedBy: allowed.inverted).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Board" : trimmed
    }
}
