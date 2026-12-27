import SwiftUI

/// Compact floating card for both **Feature 1 (`Replace` — Handwriting to Text)** and
/// **Feature 2 (`Correction Tool` — Lasso Inline Correction)**.
///
/// Designed to feel native to the canvas without heavy full-screen modals: anchors near the target
/// strokes/text, can be dragged anywhere, previews the exact approved font & original color live,
/// blocks silent font fallback when glyphs are unsupported, and never deletes original content until confirmed.
struct HandwritingConversionOverlay: View {
    let engine: CanvasEngine

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            if let session = engine.activeConversionSession {
                ConversionCard(
                    engine: engine,
                    session: session,
                    viewportSize: proxy.size,
                    isDark: colorScheme == .dark
                )
                .id(session.id)
            }
        }
        .allowsHitTesting(engine.activeConversionSession != nil)
    }
}

private struct ConversionCard: View {
    let engine: CanvasEngine
    let session: HandwritingConversionSession
    let viewportSize: CGSize
    let isDark: Bool

    @State private var draftText: String = ""
    @State private var initialRecognizedText: String = ""
    @State private var selectedFont: BoardFontStyle = .arNotes
    @State private var hasUserPickedFont = false
    @State private var isRecognizing = false
    @State private var recognitionResult: HandwritingRecognitionResult?
    @State private var recognitionFailed = false
    @State private var learningEnabled: Bool = HandwritingLearningStore.shared.isLearningEnabled
    @State private var learnedCount: Int = HandwritingLearningStore.shared.summaryStats.prototypes
    @State private var dragOffset: CGSize = .zero
    @State private var committedOffset: CGSize = .zero
    @FocusState private var isEditorFocused: Bool

    private static let cardWidth: CGFloat = 376

    private var isReplaceMode: Bool { session.isReplaceSelectionMode }
    private var isDigitalTextMode: Bool { session.isDigitalTextCorrection }

    private var effectiveFontForPreview: BoardFontStyle? {
        if case .lassoDigitalText(_, _, _, _, let existingStyle) = session.mode {
            if let oldFont = existingStyle.fontStyle {
                // Keep existing font unless user added characters unsupported by it and picked an alternative.
                if BoardFontRegistry.verifyGlyphSupport(for: draftText, style: oldFont).isFullySupported {
                    return oldFont
                }
                return hasUserPickedFont ? selectedFont : oldFont
            }
            return nil
        }
        return selectedFont
    }

    private var glyphSupport: FontGlyphSupportResult? {
        guard let fontToCheck = effectiveFontForPreview else { return nil }
        return BoardFontRegistry.verifyGlyphSupport(for: draftText, style: fontToCheck)
    }

    private var hasGlyphConflict: Bool {
        guard let glyphSupport else { return false }
        return !glyphSupport.isFullySupported
    }

    private var trimmedDraft: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canCommit: Bool {
        !isRecognizing && !trimmedDraft.isEmpty && !hasGlyphConflict
    }

    var body: some View {
        let anchor = anchoredCenter(in: viewportSize)
        VStack(alignment: .leading, spacing: 11) {
            headerBar
            statusBanner

            if let result = recognitionResult, !result.uncertainTokens.isEmpty {
                uncertainSuggestionsRow(tokens: result.uncertainTokens)
            }

            livePreviewEditor

            if !isDigitalTextMode || hasGlyphConflict {
                fontPickerSection
            } else {
                preservedFormatBadge
            }

            if let warning = glyphSupport?.warningMessage, hasGlyphConflict {
                glyphWarningBanner(message: warning, suggestion: glyphSupport?.suggestedAlternative)
            }

            if !isDigitalTextMode {
                personalLearningFooter
            }

            actionButtons
        }
        .padding(14)
        .frame(width: Self.cardWidth)
        .floatingCard(cornerRadius: 20)
        .position(
            x: min(max(anchor.x + committedOffset.width + dragOffset.width, Self.cardWidth / 2 + 12), max(viewportSize.width - Self.cardWidth / 2 - 12, Self.cardWidth / 2 + 12)),
            y: min(max(anchor.y + committedOffset.height + dragOffset.height, 150), max(viewportSize.height - 150, 150))
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isReplaceMode ? "handwritingReplaceCard" : "correctionPopoverCard")
        .task {
            await runInitialLoad()
        }
        .onChange(of: draftText) { _, updated in
            if !hasUserPickedFont && !isDigitalTextMode && !updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                selectedFont = BoardFontStyle.recommended(for: updated)
            }
        }
    }

    // MARK: Placement

    private func anchoredCenter(in area: CGSize) -> CGPoint {
        let screenTarget = engine.camera.screenRect(for: session.targetWorldBox)
        let cardEstHeight: CGFloat = isDigitalTextMode ? 250 : 370
        let preferBelowY = screenTarget.maxY + 16 + cardEstHeight * 0.5
        let preferAboveY = screenTarget.minY - 16 - cardEstHeight * 0.5

        let chosenY: CGFloat
        if preferBelowY + cardEstHeight * 0.5 < area.height - 76 {
            chosenY = max(preferBelowY, cardEstHeight * 0.5 + 58)
        } else if preferAboveY - cardEstHeight * 0.5 > 58 {
            chosenY = preferAboveY
        } else {
            chosenY = area.height * 0.48
        }

        let clampedX = min(
            max(screenTarget.midX, Self.cardWidth * 0.5 + 16),
            max(area.width - Self.cardWidth * 0.5 - 16, Self.cardWidth * 0.5 + 16)
        )
        return CGPoint(x: clampedX, y: chosenY)
    }

    // MARK: Sections

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: isReplaceMode ? "character.textbox" : BoardTool.correction.symbolName)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.accent)

            Text(isReplaceMode ? "Replace with Text • تحويل لنص" : "Correction • تصحيح الكتابة")
                .font(Theme.uiFont(13, weight: .bold))
                .foregroundStyle(Color.textPrimary)

            Spacer(minLength: 4)

            Button {
                engine.cancelConversionSession()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.textSecondary.opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { dragOffset = $0.translation }
                .onEnded { value in
                    committedOffset.width += value.translation.width
                    committedOffset.height += value.translation.height
                    dragOffset = .zero
                }
        )
    }

    @ViewBuilder
    private var statusBanner: some View {
        if isRecognizing {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("جارٍ تحليل حركة القلم والسياق اللغوي…")
                    .font(Theme.uiFont(12, weight: .medium))
                    .foregroundStyle(Color.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.controlFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if recognitionFailed {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.orange)
                Text("تعذر التعرف تلقائيًا — لم يُحذف خطك الأصلي. اكتب النص يدويًا أو اضغط Cancel.")
                    .font(Theme.uiFont(11.5, weight: .medium))
                    .foregroundStyle(Color.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if let res = recognitionResult, !res.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.green)
                Text("دقة التقدير \(Int((res.confidence * 100).rounded()))%")
                    .font(Theme.uiFont(11.5, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)

                Text("• \(Int(res.latencyMs.rounded()))ms")
                    .font(Theme.uiFont(11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.textSecondary.opacity(0.8))

                if res.tokens.contains(where: \.matchedPersonalPrototype) {
                    Label("تعلم شخصي", systemImage: "sparkles")
                        .font(Theme.uiFont(10.5, weight: .bold))
                        .foregroundStyle(Color.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentSoft, in: Capsule())
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func uncertainSuggestionsRow(tokens: [RecognizedWordToken]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("كلمات محتملة للتصحيح السريع:")
                .font(Theme.uiFont(11, weight: .semibold))
                .foregroundStyle(Color.textSecondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tokens) { token in
                        ForEach(token.alternatives, id: \.self) { alt in
                            Button {
                                replaceWordInDraft(target: token.text, replacement: alt)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(token.text)
                                        .strikethrough()
                                        .foregroundStyle(Color.textSecondary)
                                    Image(systemName: "arrow.left.and.right")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Color.accent)
                                    Text(alt)
                                        .foregroundStyle(Color.accent)
                                }
                                .font(Theme.uiFont(12, weight: .semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var livePreviewEditor: some View {
        let rightToLeft = TextLayout.isRightToLeft(draftText.isEmpty ? "ا" : draftText)
        let previewColor = session.dominantColor.adapted(forDarkMode: isDark).color
        let chosenStyle = effectiveFontForPreview
        let basePreviewSize: CGFloat = 22 * (chosenStyle?.previewScaleMultiplier ?? 1.0)
        let uiPreviewFont = TextLayout.font(size: basePreviewSize, fontStyle: chosenStyle)

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                PanelLabel("Preview & Edit • معاينة وتعديل")
                Spacer()
                Text(rightToLeft ? "RTL • عربي" : "LTR • EN")
                    .font(Theme.uiFont(10.5, weight: .bold))
                    .foregroundStyle(Color.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.controlFill, in: Capsule())
            }

            TextField(
                rightToLeft ? "اكتب أو عدّل النص هنا…" : "Type or edit text…",
                text: $draftText,
                axis: .vertical
            )
            .font(Font(uiPreviewFont))
            .foregroundStyle(previewColor)
            .tint(Color.accent)
            .multilineTextAlignment(rightToLeft ? .trailing : .leading)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .lineLimit(1...6)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 54)
            .background(
                Color(uiColor: Theme.canvasColor(isDark: isDark)),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(hasGlyphConflict ? Color.danger : Color.panelBorder, lineWidth: hasGlyphConflict ? 1.5 : 1)
            )
            .focused($isEditorFocused)
            .accessibilityIdentifier("conversionPreviewField")
        }
    }

    private var fontPickerSection: some View {
        let columns = [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)]
        return VStack(alignment: .leading, spacing: 6) {
            PanelLabel("Approved Fonts • الخطوط المعتمدة")
            LazyVGrid(columns: columns, spacing: 7) {
                ForEach(BoardFontStyle.allCases) { style in
                    fontOptionButton(style)
                }
            }
        }
    }

    private func fontOptionButton(_ style: BoardFontStyle) -> some View {
        let isSelected = selectedFont == style
        let support = BoardFontRegistry.verifyGlyphSupport(for: draftText, style: style)
        let isCompatible = support.isFullySupported || trimmedDraft.isEmpty
        let sampleSize: CGFloat = 15 * style.previewScaleMultiplier

        return Button {
            hasUserPickedFont = true
            selectedFont = style
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(style.styleCode)
                            .font(Theme.uiFont(10, weight: .bold).monospaced())
                            .foregroundStyle(isSelected ? Color.accent : Color.textSecondary)
                        if !isCompatible {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Color.orange)
                        }
                    }
                    Text(style.fontDisplayName)
                        .font(Font(BoardFontRegistry.uiFont(for: style, size: min(max(sampleSize, 14), 21))))
                        .foregroundStyle(Color.textPrimary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.accent)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected ? Color.accentSoft : Color.controlFill,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(isSelected ? Color.accent : Color.clear, lineWidth: 1.5)
            )
            .opacity(isCompatible ? 1 : 0.72)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(style.styleCode) \(style.fontDisplayName)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var preservedFormatBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "textformat.size")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accent)
            Text("سيتم الحفاظ على الخط والحجم واللون الحالي للنص الرقمي")
                .font(Theme.uiFont(11.5, weight: .medium))
                .foregroundStyle(Color.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.controlFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func glyphWarningBanner(message: String, suggestion: BoardFontStyle?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message)
                .font(Theme.uiFont(11.5, weight: .medium))
                .foregroundStyle(Color.danger)
                .fixedSize(horizontal: false, vertical: true)

            if let suggestion {
                Button {
                    hasUserPickedFont = true
                    selectedFont = suggestion
                } label: {
                    Label("استخدام خط متوافق: \(suggestion.fontDisplayName) (\(suggestion.styleCode))", systemImage: "checkmark.shield.fill")
                        .font(Theme.uiFont(11.5, weight: .bold))
                        .foregroundStyle(Color.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var personalLearningFooter: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { learningEnabled },
                set: { enabled in
                    learningEnabled = enabled
                    HandwritingLearningStore.shared.isLearningEnabled = enabled
                }
            )) {
                Text("تعلم خطي محليًا")
                    .font(Theme.uiFont(11.5, weight: .medium))
                    .foregroundStyle(Color.textSecondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(.accent)

            if learnedCount > 0 {
                Button {
                    HandwritingLearningStore.shared.clearAllPersonalData()
                    HandwritingReader.clearCache()
                    learnedCount = 0
                } label: {
                    Text("مسح (\(learnedCount))")
                        .font(Theme.uiFont(11, weight: .semibold))
                        .foregroundStyle(Color.danger)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset personal handwriting learning")
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 10) {
            Button {
                engine.cancelConversionSession()
            } label: {
                Text("Cancel")
                    .font(Theme.uiFont(13.5, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color.controlFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")

            Button {
                commitConversion()
            } label: {
                Text(isReplaceMode ? "Replace" : "Apply")
                    .font(Theme.uiFont(13.5, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(
                        canCommit ? Color.accent : Color.textSecondary.opacity(0.35),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canCommit)
            .accessibilityLabel(isReplaceMode ? "Confirm Replace" : "Apply")
            .accessibilityIdentifier(isReplaceMode ? "confirmReplaceButton" : "applyCorrectionButton")
        }
    }

    // MARK: Actions

    private func runInitialLoad() async {
        learningEnabled = HandwritingLearningStore.shared.isLearningEnabled
        learnedCount = HandwritingLearningStore.shared.summaryStats.prototypes

        switch session.mode {
        case .replaceSelection(_, let strokes), .lassoHandwriting(let strokes, _, _):
            isRecognizing = true
            recognitionFailed = false
            do {
                let res = try await HandwritingReader.recognize(in: strokes)
                isRecognizing = false
                recognitionResult = res
                if res.isEmpty {
                    recognitionFailed = true
                    isEditorFocused = true
                } else {
                    initialRecognizedText = res.text
                    draftText = res.text
                    selectedFont = BoardFontStyle.recommended(for: res.text)
                }
            } catch {
                isRecognizing = false
                recognitionFailed = true
                isEditorFocused = true
            }

        case .lassoDigitalText(_, _, let extractedText, _, let existingStyle):
            initialRecognizedText = extractedText
            draftText = extractedText
            if let existingFont = existingStyle.fontStyle {
                selectedFont = existingFont
            } else {
                selectedFont = BoardFontStyle.recommended(for: extractedText)
            }
            try? await Task.sleep(for: .milliseconds(60))
            isEditorFocused = true

        case .lassoEmpty:
            recognitionFailed = true
            try? await Task.sleep(for: .milliseconds(60))
            isEditorFocused = true
        }
    }

    private func replaceWordInDraft(target: String, replacement: String) {
        if let range = draftText.range(of: target) {
            draftText.replaceSubrange(range, with: replacement)
        } else {
            draftText = replacement
        }
    }

    private func commitConversion() {
        let fontToApply: BoardFontStyle?
        if isDigitalTextMode {
            fontToApply = hasUserPickedFont ? selectedFont : nil
        } else {
            fontToApply = selectedFont
        }
        _ = engine.applyConversionSession(
            session,
            confirmedText: draftText,
            fontStyle: fontToApply,
            recognizedTextForLearning: initialRecognizedText
        )
    }
}
