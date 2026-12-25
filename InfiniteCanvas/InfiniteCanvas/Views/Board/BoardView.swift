import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct BoardView: View {
    let item: FileItem

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @AppStorage("handwritingEnhancer") private var enhancesHandwriting = true
    @AppStorage(DockPosition.toolbarKey) private var toolbarDock: DockPosition = .bottomCenter
    @AppStorage(DockPosition.panelKey) private var panelDock: DockPosition = .bottomLeft

    @State private var engine: CanvasEngine
    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showImageSource = false
    @State private var exportFile: ExportFile?
    @State private var translation: TranslationRequest?
    @State private var errorMessage: String?

    init(item: FileItem) {
        self.item = item
        let document = BoardStore.shared.loadDocument(id: item.itemID)
        _engine = State(initialValue: CanvasEngine(boardID: item.itemID, document: document))
    }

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
                if toolbarDock.isTop { toolbar }
                if panelDock.isTop {
                    contextualPanel
                        .frame(maxWidth: .infinity, alignment: panelDock.alignment)
                        .layoutPriority(1)
                }
                Spacer(minLength: 0)
                bottomRow
                    .layoutPriority(1)
                if !toolbarDock.isTop { toolbar }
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
                try? await Task.sleep(for: .seconds(1.2))
                if Task.isCancelled { break }
                autosave()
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
                saveNow(generateThumbnail: true)
            }
        }
        .onDisappear {
            engine.commitTextEditing()
            saveNow(generateThumbnail: true)
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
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

    private var toolbar: some View {
        FloatingToolbar(engine: engine) { showImageSource = true }
            .frame(maxWidth: .infinity, alignment: toolbarDock.alignment)
    }

    /// The zoom controls stay in the bottom right corner; a panel docked there stacks above them.
    private var bottomRow: some View {
        ZStack(alignment: .bottom) {
            HStack(alignment: .bottom, spacing: 12) {
                if panelDock == .bottomLeft { contextualPanel }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 12) {
                    if panelDock == .bottomRight { contextualPanel }
                    ZoomControls(engine: engine)
                }
            }
            if panelDock == .bottomCenter { contextualPanel }
        }
    }

    private func openTranslator() {
        engine.commitTextEditing()
        translation = TranslationRequest(elementIDs: engine.selection)
    }

    @ViewBuilder
    private var contextualPanel: some View {
        if engine.activeTool.isInkTool {
            PenPanel(engine: engine)
        } else if engine.activeTool == .eraser {
            EraserHintPanel()
        } else if !engine.selection.isEmpty {
            PropertiesPanel(engine: engine, onTranslate: openTranslator)
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    // MARK: Autosave

    private func autosave() {
        guard engine.consumeDirty() else { return }
        let document = engine.snapshotDocument()
        BoardStore.shared.saveDocument(document, id: item.itemID)
        writeThumbnail(for: document.elements)
        item.updatedAt = .now
        try? modelContext.save()
    }

    private func saveNow(generateThumbnail: Bool) {
        let document = engine.snapshotDocument()
        BoardStore.shared.saveDocumentImmediately(document, id: item.itemID)
        _ = engine.consumeDirty()
        if generateThumbnail {
            writeThumbnail(for: document.elements)
        }
        item.updatedAt = .now
        try? modelContext.save()
    }

    private func writeThumbnail(for elements: [BoardElement]) {
        let image = BoardRenderer.thumbnail(elements: elements, isDark: colorScheme == .dark)
        if let name = BoardStore.shared.saveThumbnail(image, for: item.itemID, previousName: item.thumbnailName) {
            item.thumbnailName = name
        }
    }

    private func saveAndClose() {
        engine.commitTextEditing()
        saveNow(generateThumbnail: true)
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
