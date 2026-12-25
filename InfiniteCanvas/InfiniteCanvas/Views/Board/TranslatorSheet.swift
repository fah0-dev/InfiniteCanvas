import SwiftUI
import UIKit

/// What the translator was opened with: the selected elements, or nothing for free typing.
struct TranslationRequest: Identifiable {
    let id = UUID()
    let elementIDs: Set<UUID>
}

/// Translates between Arabic and English. Selected text is filled in directly and selected handwriting
/// is read first; the result can replace the selection, be added under it, or be copied.
struct TranslatorSheet: View {
    let engine: CanvasEngine
    let request: TranslationRequest

    @Environment(\.dismiss) private var dismiss
    @State private var sourceText = ""
    @State private var resultText = ""
    @State private var direction: TranslationDirection = .arabicToEnglish
    /// Off once the user picks a direction by hand.
    @State private var detectsDirection = true
    @State private var job: TranslationJob?
    @State private var isReading = false
    @State private var message: String?

    private var isTranslating: Bool { job != nil }
    private var trimmedSource: String { sourceText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isSupported: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    /// Text and handwriting from the selection; anything else in it is never replaced.
    private var sourceIDs: Set<UUID> {
        Set(engine.elements
            .filter { request.elementIDs.contains($0.id) && ($0.kind == .text || $0.isPenStroke) }
            .map(\.id))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Direction", selection: Binding(
                        get: { direction },
                        set: { newValue in
                            detectsDirection = false
                            direction = newValue
                        }
                    )) {
                        ForEach(TranslationDirection.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    editor("Text", text: $sourceText, identifier: "translatorSource")
                        .overlay {
                            if isReading { ProgressView("Reading handwriting…") }
                        }

                    Button(action: translate) {
                        HStack(spacing: 8) {
                            if isTranslating { ProgressView() }
                            Text(isTranslating ? "Translating…" : "Translate")
                        }
                        .font(Theme.uiFont(16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(trimmedSource.isEmpty || isTranslating || !isSupported)

                    if let message {
                        Text(message)
                            .font(Theme.uiFont(13))
                            .foregroundStyle(Color.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("translatorMessage")
                    }

                    if !resultText.isEmpty {
                        editor("Translation", text: $resultText, identifier: "translatorResult")
                        HStack(spacing: 10) {
                            if !sourceIDs.isEmpty {
                                Button("Replace") { insert(replacing: true) }
                            }
                            Button("Add to Board") { insert(replacing: false) }
                            Button("Copy") { UIPasteboard.general.string = resultText }
                        }
                        .buttonStyle(.bordered)
                        .font(Theme.uiFont(15, weight: .semibold))
                    }
                }
                .padding(20)
            }
            .background(Color.appBackground)
            .navigationTitle("Translate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .tint(.accent)
        .task { await loadSource() }
        .onChange(of: sourceText) { _, text in
            if detectsDirection, !text.isEmpty { direction = .detect(text) }
        }
        .runsTranslation(job, onFinish: finish)
    }

    private func editor(_ title: String, text: Binding<String>, identifier: String) -> some View {
        let rightToLeft = TextLayout.isRightToLeft(text.wrappedValue)
        return VStack(alignment: .leading, spacing: 8) {
            PanelLabel(title)
            TextEditor(text: text)
                .font(Theme.uiFont(17))
                .multilineTextAlignment(rightToLeft ? .trailing : .leading)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 110, maxHeight: 200)
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.panelBorder, lineWidth: 1))
                .accessibilityIdentifier(identifier)
        }
    }

    private func loadSource() async {
        if !isSupported {
            message = "Translation needs iPadOS 18 or later."
        }
        let selected = engine.elements.filter { sourceIDs.contains($0.id) }
        var parts = selected.filter { $0.kind == .text }.map(\.text)

        let ink = selected.filter(\.isPenStroke)
        if !ink.isEmpty {
            isReading = true
            defer { isReading = false }
            let written = (try? await HandwritingReader.text(in: ink)) ?? ""
            if written.isEmpty {
                message = "The handwriting couldn't be read. Type it here to translate it."
            } else {
                parts.append(written)
                message = "Check that the handwriting was read correctly before translating."
            }
        }
        // Keep anything typed while the handwriting was being read.
        if sourceText.isEmpty { sourceText = parts.joined(separator: "\n") }
    }

    private func translate() {
        message = nil
        resultText = ""
        job = TranslationJob(text: trimmedSource, direction: direction)
    }

    private func finish(_ finished: TranslationJob, _ result: Result<String, Error>) {
        guard finished == job else { return }
        job = nil
        switch result {
        case .success(let text):
            resultText = text
        case .failure(let error):
            message = "The translation didn't work: \(error.localizedDescription) "
                + "Make sure Arabic and English are downloaded in Settings › Apps › Translate."
        }
    }

    private func insert(replacing: Bool) {
        engine.insertText(resultText, sourceIDs: sourceIDs, replacing: replacing)
        dismiss()
    }
}
