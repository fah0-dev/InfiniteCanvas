import SwiftUI

struct PropertiesPanel: View {
    let engine: CanvasEngine
    let startInsets: EdgeInsets
    let onTranslate: () -> Void
    var onOpenModal: (StructuredModalTarget) -> Void = { _ in }
    var onCalculateMath: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme
    @State private var sizeDrag: (snapshot: [BoardElement], scale: CGFloat)?
    @State private var fontGlyphAlertMessage: String?

    private var isDark: Bool { colorScheme == .dark }
    private var selected: [BoardElement] { engine.selectedElements }
    private var isLockedSelection: Bool { engine.selectionHasLocked }

    private var currentStyle: ElementStyle? { engine.primarySelectedStyle }
    private var currentStrokeColor: RGBAColor? { currentStyle?.stroke }
    private var currentFill: RGBAColor? { currentStyle?.fill ?? nil }
    private var currentOpacity: Double { currentStyle?.opacity ?? 1 }
    private var currentFontSize: CGFloat? { currentStyle?.fontSize }

    private var hasText: Bool { selected.contains { $0.kind == .text } }
    private var hasSticky: Bool { selected.contains { $0.kind == .stickyNote } }
    private var hasFillable: Bool { selected.contains { $0.isShape || $0.kind == .stickyNote || $0.kind == .kpiCard } }

    private var strokableElements: [BoardElement] {
        selected.filter {
            switch $0.kind {
            case .stroke, .rectangle, .ellipse, .triangle, .diamond, .arrow, .line, .frame:
                return true
            default:
                return false
            }
        }
    }

    private var hasStrokable: Bool { !strokableElements.isEmpty }

    private var usesHighlighterWidths: Bool {
        !strokableElements.isEmpty && strokableElements.allSatisfy { $0.style.isHighlighter }
    }

    private var widthRange: ClosedRange<CGFloat> {
        usesHighlighterWidths ? Palette.highlighterWidthRange : Palette.penWidthRange
    }

    private var hasInk: Bool { selected.contains { $0.isPenStroke } }

    private func trackDrag(_ dragging: Bool) {
        if dragging {
            engine.beginGestureEdit()
        } else {
            engine.commitGestureEdit()
        }
    }

    var body: some View {
        FloatingPanel(
            id: "selection",
            title: isLockedSelection
                ? "Locked"
                : (selected.count == 1 ? "Selection" : "\(selected.count) selected"),
            startInsets: startInsets
        ) {
            if isLockedSelection {
                lockedContent
            } else {
                unlockedContent
            }
        } badge: {
            Image(systemName: isLockedSelection ? "lock.fill" : "slider.horizontal.3")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.accent)
        }
    }

    private var lockedContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Locked items stay pinned while you draw, erase and select over them.")
                .font(Theme.uiFont(12))
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            actionButton("Unlock", "lock.open.fill") {
                engine.setSelectionLocked(false)
            }
            HStack(spacing: 8) {
                actionButton("Copy", "doc.on.doc") { engine.copySelection() }
                actionButton("Duplicate", "plus.square.on.square") { engine.duplicateSelection() }
            }
        }
    }

    private var unlockedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            structuredEditSection

            sizeSection

            if hasStrokable || hasText {
                ColorSection(
                    slot: usesHighlighterWidths ? .highlighter : .ink,
                    selected: currentStrokeColor ?? Palette.ink,
                    startsFolded: true,
                    onPick: { color in engine.updateSelectionStyle { $0.stroke = color } },
                    onDrag: { color in engine.updateSelectionStyleLive { $0.stroke = color } },
                    onDragging: trackDrag
                )
            }

            if hasFillable {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel(hasSticky ? "Card color" : "Fill")
                    HStack(spacing: 3) {
                        ForEach(Array(Palette.fillColors.enumerated()), id: \.offset) { _, color in
                            if !hasSticky || color != nil {
                                fillSwatch(color: color, isSelected: currentFill == color) {
                                    engine.updateSelectionStyle { $0.fill = color }
                                }
                            }
                        }
                    }
                }
            }

            if hasStrokable {
                ThicknessSection(
                    title: "Stroke width",
                    width: strokableElements.first?.style.strokeWidth ?? 1,
                    range: widthRange,
                    onChange: { width in
                        engine.updateSelectionStyleLive { $0.strokeWidth = width }
                    },
                    onDragging: trackDrag
                )
            }

            if hasText || hasSticky {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Text size")
                    HStack(spacing: 5) {
                        ForEach(Array(Palette.fontSizes.enumerated()), id: \.offset) { _, size in
                            let isSelected = currentFontSize.map { abs($0 - size) < 0.5 } ?? false
                            sizeButton(size: size, isSelected: isSelected) {
                                engine.setSelectionFontSize(size)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Font")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                        ForEach(BoardFontStyle.allCases) { fontStyle in
                            let isPicked = currentStyle?.fontStyle == fontStyle
                            Button {
                                if let issue = engine.setSelectionFontStyle(fontStyle), let msg = issue.warningMessage {
                                    fontGlyphAlertMessage = msg
                                } else {
                                    fontGlyphAlertMessage = nil
                                }
                            } label: {
                                Text(fontStyle.fontDisplayName)
                                    .font(Theme.uiFont(11.5, weight: .semibold))
                                    .foregroundStyle(isPicked ? Color.accent : Color.textPrimary)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, minHeight: 28)
                                    .background(
                                        isPicked ? Color.accentSoft : Color.controlFill,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Font \(fontStyle.fontDisplayName)")
                        }
                    }
                    if let fontGlyphAlertMessage {
                        Text(fontGlyphAlertMessage)
                            .font(Theme.uiFont(10.5, weight: .medium))
                            .foregroundStyle(Color.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                sectionLabel("Opacity")
                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: { currentOpacity },
                            set: { newValue in
                                engine.updateSelectionStyleLive { $0.opacity = newValue }
                            }
                        ),
                        in: 0.1...1,
                        onEditingChanged: trackDrag
                    )
                    .tint(.accent)

                    Text("\(Int((currentOpacity * 100).rounded()))%")
                        .font(Theme.uiFont(12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.textSecondary)
                        .frame(width: 38, alignment: .trailing)
                }
            }

            Divider().overlay(Color.panelBorder)

            VStack(spacing: 8) {
                if hasInk {
                    actionButton("Replace", "character.textbox") {
                        engine.beginReplaceSelectedHandwriting()
                    }
                }
                if hasInk || hasText || hasSticky {
                    HStack(spacing: 8) {
                        if hasInk {
                            actionButton("Enhance", "wand.and.stars") { engine.enhanceSelectedHandwriting() }
                        }
                        actionButton("Translate", "character.bubble", action: onTranslate)
                    }
                    actionButton("Calculate =", "function", action: onCalculateMath)
                }
                HStack(spacing: 8) {
                    actionButton("Duplicate", "plus.square.on.square") { engine.duplicateSelection() }
                    actionButton("Delete", "trash", destructive: true) { engine.deleteSelection() }
                }
                HStack(spacing: 8) {
                    actionButton("Copy", "doc.on.doc") { engine.copySelection() }
                    actionButton("Paste", "doc.on.clipboard", disabled: !engine.canPaste) { engine.paste() }
                }
                HStack(spacing: 8) {
                    actionButton("Lock", "lock") { engine.setSelectionLocked(true) }
                    if selected.count > 1 {
                        actionButton(
                            engine.selectionIsGrouped ? "Ungroup" : "Group",
                            "rectangle.3.group"
                        ) {
                            if engine.selectionIsGrouped {
                                engine.ungroupSelection()
                            } else {
                                engine.groupSelection()
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                sectionLabel("Order")
                HStack(spacing: 6) {
                    iconButton("arrow.down.to.line", label: "Send to back") { engine.sendToBack() }
                    iconButton("chevron.down", label: "Send backward") { engine.sendBackward() }
                    iconButton("chevron.up", label: "Bring forward") { engine.bringForward() }
                    iconButton("arrow.up.to.line", label: "Bring to front") { engine.bringToFront() }
                }
            }
        }
    }

    @ViewBuilder
    private var structuredEditSection: some View {
        if selected.count == 1, let single = selected.first {
            switch single.kind {
            case .table:
                VStack(spacing: 6) {
                    actionButton("Edit Financial Table", "tablecells") {
                        onOpenModal(.table(single.id))
                    }
                    HStack(spacing: 6) {
                        actionButton("Bar Chart", "chart.bar.fill") {
                            _ = engine.addChartFromTable(single.id, kind: .bar)
                        }
                        actionButton("Donut", "chart.pie.fill") {
                            _ = engine.addChartFromTable(single.id, kind: .donut)
                        }
                    }
                }
            case .kpiCard:
                actionButton("Edit KPI Metric", "number.square") {
                    onOpenModal(.kpi(single.id))
                }
            case .chart:
                actionButton("Edit Chart Data", "chart.bar.xaxis") {
                    onOpenModal(.chart(single.id))
                }
            case .stickyNote, .frame, .arrow, .line:
                actionButton(
                    single.kind == .arrow || single.kind == .line ? "Label Arrow" : "Edit Text",
                    "character.cursor.ibeam"
                ) {
                    engine.beginEditingText(single.id)
                }
            case .studyTape:
                actionButton(
                    engine.revealedTapeIDs.contains(single.id) ? "Cover Answer" : "Reveal Answer",
                    engine.revealedTapeIDs.contains(single.id) ? "eye.slash" : "eye"
                ) {
                    engine.toggleStudyTape(single.id)
                }
            default:
                EmptyView()
            }
        }
    }

    // MARK: Size

    private var sizeSection: some View {
        let range = CanvasEngine.sizeScaleRange
        let scale = sizeDrag?.scale ?? engine.selectionSizeScale
        let shown = min(max(scale, range.lowerBound), range.upperBound)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionLabel("Size")
                Spacer()
                Text(verbatim: "\(Int((scale * 100).rounded()))%")
                    .font(Theme.uiFont(12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityIdentifier("sizeValue")
            }
            HStack(spacing: 10) {
                Slider(
                    value: Binding(
                        get: { log10(shown) },
                        set: { value in
                            guard let drag = sizeDrag else { return }
                            let target = pow(10, value)
                            sizeDrag?.scale = target
                            engine.resize(drag.snapshot, toScale: target)
                        }
                    ),
                    in: log10(range.lowerBound)...log10(range.upperBound),
                    onEditingChanged: { editing in
                        sizeDrag = editing ? (engine.selectedElements, scale) : nil
                        trackDrag(editing)
                    }
                )
                .tint(.accent)
                .accessibilityLabel("Size")

                Button {
                    engine.autoSizeSelection()
                } label: {
                    Text("Auto")
                        .font(Theme.uiFont(12, weight: .bold))
                        .foregroundStyle(Color.accent)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Auto size")
            }
        }
    }

    // MARK: Controls

    private func sectionLabel(_ text: String) -> some View {
        PanelLabel(text)
    }

    private func fillSwatch(color: RGBAColor?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if let color {
                    Circle()
                        .fill(color.adapted(forDarkMode: isDark).color)
                        .overlay(Circle().stroke(Color.black.opacity(0.12), lineWidth: 1))
                } else {
                    Circle()
                        .stroke(Color.textSecondary, lineWidth: 1.5)
                    Image(systemName: "line.diagonal")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.textSecondary)
                }
            }
            .frame(width: 18, height: 18)
            .padding(2.5)
            .overlay(Circle().stroke(isSelected ? Color.accent : Color.clear, lineWidth: 2))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color == nil ? "No fill" : "Fill color")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func sizeButton(size: CGFloat, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(Int(size))")
                .font(Theme.uiFont(12, weight: .semibold).monospacedDigit())
                .foregroundStyle(isSelected ? Color.accent : Color.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(
                    isSelected ? Color.accentSoft : Color(uiColor: Theme.dynamic(0xF2F1ED, 0x2A2A30)),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Font size \(Int(size))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func actionButton(
        _ title: String,
        _ systemImage: String,
        destructive: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(Theme.uiFont(12, weight: .semibold))
                .foregroundStyle(destructive ? Color.danger : Color.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(
                    Color.controlFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(
                    Color.controlFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
