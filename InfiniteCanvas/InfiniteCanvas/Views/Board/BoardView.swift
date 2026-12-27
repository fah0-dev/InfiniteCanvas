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
    @State private var openFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color(uiColor: Theme.dynamic(0xFDFDFB, 0x141416)).ignoresSafeArea()
            if let engine {
                BoardScreen(item: item, engine: engine)
            } else if openFailed {
                ContentUnavailableView {
                    Label("Couldn't Open Board", systemImage: "doc.badge.ellipsis")
                } description: {
                    Text("The board couldn't be read. Its file has been left unchanged.")
                } actions: {
                    Button("Back to Files") { dismiss() }
                }
            } else {
                ProgressView()
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            guard engine == nil else { return }
            CrashDiagnostics.shared.recordBreadcrumb("Opening board \(item.name)")
            do {
                let document = try await BoardStore.shared.openDocument(id: item.itemID)
                engine = CanvasEngine(boardID: item.itemID, document: document)
            } catch {
                openFailed = true
            }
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
    @AppStorage("partialEraser") private var partialEraser = false
    @AppStorage("holdToSnapShapes") private var holdToSnapShapes = true
    @AppStorage(ToolbarEdge.key) private var toolbarEdge: ToolbarEdge = .bottom

    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showImageSource = false
    @State private var exportFile: ExportFile?
    @State private var translation: TranslationRequest?
    @State private var structuredModal: StructuredModalTarget?
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            CanvasHostRepresentable(engine: engine) { target in
                structuredModal = target
            }
            .ignoresSafeArea()

            if engine.isPresenting {
                presentationOverlay
            } else {
                VStack(spacing: 12) {
                    BoardTopBar(
                        title: item.name,
                        engine: engine,
                        fingerDrawing: $fingerDrawing,
                        partialEraser: $partialEraser,
                        holdToSnapShapes: $holdToSnapShapes,
                        onBack: saveAndClose,
                        onExportPNG: { exportBoard(asPDF: false) },
                        onExportPDF: { exportBoard(asPDF: true) },
                        onExportFramesPDF: exportFramesPDF,
                        onExportArchive: exportEditableArchive,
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
            }

            TextEditorOverlay(engine: engine)
            HandwritingConversionOverlay(engine: engine)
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
        .sheet(item: $structuredModal) { modal in
            switch modal {
            case .table(let id):
                TableEditorSheet(engine: engine, elementID: id)
            case .kpi(let id):
                KPIEditorSheet(engine: engine, elementID: id)
            case .chart(let id):
                ChartEditorSheet(engine: engine, elementID: id)
            }
        }
        .alert("Something Went Wrong", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task {
            HandwritingReader.prewarm()
            engine.fingerDraws = fingerDrawing
            engine.enhancesHandwriting = enhancesHandwriting
            engine.partialEraser = partialEraser
            engine.holdToSnapShapes = holdToSnapShapes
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
        .onChange(of: partialEraser) { _, newValue in
            engine.partialEraser = newValue
        }
        .onChange(of: holdToSnapShapes) { _, newValue in
            engine.holdToSnapShapes = newValue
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

    // MARK: Presentation / Pitch Mode

    private var presentationOverlay: some View {
        let allFrames = engine.frames
        let idx = min(max(engine.activePresentationFrameIndex, 0), max(allFrames.count - 1, 0))
        let currentTitle = idx < allFrames.count ? (allFrames[idx].text.isEmpty ? "Section \(idx + 1)" : allFrames[idx].text) : titleText
        return VStack {
            Spacer()
            HStack(spacing: 12) {
                Button {
                    engine.stepPresentation(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .disabled(idx <= 0)
                .opacity(idx <= 0 ? 0.35 : 1)

                Text("\(idx + 1) / \(max(allFrames.count, 1)) — \(currentTitle)")
                    .font(Theme.uiFont(15, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: 320)

                Button {
                    engine.stepPresentation(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .disabled(idx >= allFrames.count - 1)
                .opacity(idx >= allFrames.count - 1 ? 0.35 : 1)

                Divider().frame(height: 20)

                Button {
                    engine.stopPresentation()
                } label: {
                    Text("Exit")
                        .font(Theme.uiFont(14, weight: .bold))
                        .foregroundStyle(Color.danger)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .floatingCard(cornerRadius: 18)
            .padding(.bottom, 16)
        }
    }

    private var titleText: String { item.name }

    // MARK: Floating bars

    private static let rowSpace: CGFloat = 70
    private static let columnSpace: CGFloat = 62

    private func openTranslator() {
        engine.commitTextEditing()
        translation = TranslationRequest(elementIDs: engine.selection)
    }

    private func runCalculation() {
        engine.commitTextEditing()
        Task {
            if await engine.calculateSelectionMath() == nil {
                errorMessage = "Select or write a clear arithmetic expression (e.g. 4500 * 12) to calculate."
            }
        }
    }

    @ViewBuilder
    private var contextualPanel: some View {
        if engine.activeTool.isInkTool {
            PenPanel(engine: engine, startInsets: panelInsets)
        } else if !engine.selection.isEmpty {
            PropertiesPanel(
                engine: engine,
                startInsets: panelInsets,
                onTranslate: openTranslator,
                onOpenModal: { structuredModal = $0 },
                onCalculateMath: runCalculation
            )
        }
    }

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

    @State private var reportedSaveFailure = false

    private func autosave() async {
        guard engine.isDirty else { return }
        let revision = engine.revision
        if await BoardStore.shared.saveDocument(engine.snapshotDocument(), id: item.itemID) {
            engine.markSaved(revision: revision)
            reportedSaveFailure = false
        } else if engine.isDirty && !reportedSaveFailure && errorMessage == nil {
            reportedSaveFailure = true
            errorMessage = "Autosave failed. Check available storage. The app will retry while this board is open."
        }
    }

    @discardableResult
    private func saveNow() -> Bool {
        if engine.isDirty {
            guard BoardStore.shared.saveDocumentImmediately(engine.snapshotDocument(), id: item.itemID) else {
                errorMessage = "The board couldn't be saved. Check available storage and try again."
                return false
            }
            engine.markSaved(revision: engine.revision)
            reportedSaveFailure = false
        }
        ColorUsageStore.shared.save()
        guard engine.thumbnailIsOutdated else { return true }
        engine.thumbnailIsOutdated = false
        let currentElements = engine.elements
        writeThumbnail(for: currentElements)
        SearchIndexStore.shared.updateIndex(for: item.itemID, elements: currentElements)
        item.updatedAt = .now
        try? modelContext.save()
        return true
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
        if saveNow() { dismiss() }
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
        writeAndShareExport(data, ext: asPDF ? "pdf" : "png")
    }

    private func exportFramesPDF() {
        engine.commitTextEditing()
        guard !engine.frames.isEmpty else {
            exportBoard(asPDF: true)
            return
        }
        let data = BoardRenderer.framesPDFData(elements: engine.elements, isDark: colorScheme == .dark)
        writeAndShareExport(data, ext: "pdf")
    }

    private func exportEditableArchive() {
        engine.commitTextEditing()
        let data = BoardArchive.pack(title: item.name, document: engine.snapshotDocument())
        writeAndShareExport(data, ext: BoardArchive.fileExtension)
    }

    private func writeAndShareExport(_ data: Data?, ext: String) {
        guard let data else {
            errorMessage = "The export couldn't be created."
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(exportBaseName).\(ext)")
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
