import SwiftUI

struct PropertiesPanel: View {
    let engine: CanvasEngine
    let startInsets: EdgeInsets
    let onTranslate: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    /// The selection as it was when a size drag began, and the scale the slider is at.
    @State private var sizeDrag: (snapshot: [BoardElement], scale: CGFloat)?

    private var isDark: Bool { colorScheme == .dark }
    private var selected: [BoardElement] { engine.selectedElements }

    private var currentStyle: ElementStyle? { engine.primarySelectedStyle }
    private var currentStrokeColor: RGBAColor? { currentStyle?.stroke }
    private var currentFill: RGBAColor? { currentStyle?.fill ?? nil }
    private var currentOpacity: Double { currentStyle?.opacity ?? 1 }
    private var currentFontSize: CGFloat? { currentStyle?.fontSize }

    private var hasText: Bool { selected.contains { $0.kind == .text } }
    private var hasShape: Bool { selected.contains { $0.isShape } }

    private var strokableElements: [BoardElement] {
        selected.filter { $0.kind != .text && $0.kind != .image }
    }

    private var hasStrokable: Bool { !strokableElements.isEmpty }

    private var usesHighlighterWidths: Bool {
        !strokableElements.isEmpty && strokableElements.allSatisfy { $0.style.isHighlighter }
    }

    private var widthRange: ClosedRange<CGFloat> {
        usesHighlighterWidths ? Palette.highlighterWidthRange : Palette.penWidthRange
    }

    private var hasInk: Bool { selected.contains { $0.isPenStroke } }

    /// Groups everything a slider changes during one drag into a single undo step.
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
            title: selected.count == 1 ? "Selection" : "\(selected.count) selected",
            startInsets: startInsets
        ) {
            VStack(alignment: .leading, spacing: 12) {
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

                if hasShape {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel("Fill")
                        HStack(spacing: 3) {
                            ForEach(Array(Palette.fillColors.enumerated()), id: \.offset) { _, color in
                                fillSwatch(color: color, isSelected: currentFill == color) {
                                    engine.updateSelectionStyle { $0.fill = color }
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

                if hasText {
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
                    if hasInk || hasText {
                        HStack(spacing: 8) {
                            if hasInk {
                                actionButton("Enhance", "wand.and.stars") { engine.enhanceSelectedHandwriting() }
                            }
                            actionButton("Translate", "character.bubble", action: onTranslate)
                        }
                    }
                    HStack(spacing: 8) {
                        actionButton("Duplicate", "plus.square.on.square") { engine.duplicateSelection() }
                        actionButton("Delete", "trash", destructive: true) { engine.deleteSelection() }
                    }
                    HStack(spacing: 8) {
                        actionButton("Copy", "doc.on.doc") { engine.copySelection() }
                        actionButton("Paste", "doc.on.clipboard", disabled: !engine.canPaste) { engine.paste() }
                    }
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
        } badge: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.accent)
        }
    }

    // MARK: Size

    /// 100% is the size of something made on an unzoomed board, so writing done while zoomed far in or
    /// out shows up as 13% or 1000% and "Auto" brings it back in one tap.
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
                // Logarithmic, so halving and doubling are the same distance from the middle.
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
