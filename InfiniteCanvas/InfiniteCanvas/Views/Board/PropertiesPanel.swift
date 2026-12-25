import SwiftUI

struct PropertiesPanel: View {
    let engine: CanvasEngine
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    private var selected: [BoardElement] { engine.selectedElements }

    private var currentStyle: ElementStyle? { engine.primarySelectedStyle }
    private var currentStrokeColor: RGBAColor? { currentStyle?.stroke }
    private var currentFill: RGBAColor? { currentStyle?.fill ?? nil }
    private var currentStrokeWidth: CGFloat? { currentStyle?.strokeWidth }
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

    private var widthOptions: [CGFloat] {
        usesHighlighterWidths ? Palette.highlighterWidths : Palette.shapeStrokeWidths
    }

    var body: some View {
        FloatingPanel(title: selected.count == 1 ? "Selection" : "\(selected.count) selected") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Stroke")
                    HStack(spacing: 6) {
                        ForEach(Array(Palette.strokeColors.enumerated()), id: \.offset) { _, color in
                            strokeSwatch(color: color, isSelected: currentStrokeColor == color) {
                                engine.updateSelectionStyle { $0.stroke = color }
                            }
                        }
                    }
                }

                if hasShape {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel("Fill")
                        HStack(spacing: 4) {
                            ForEach(Array(Palette.fillColors.enumerated()), id: \.offset) { _, color in
                                fillSwatch(color: color, isSelected: currentFill == color) {
                                    engine.updateSelectionStyle { $0.fill = color }
                                }
                            }
                        }
                    }
                }

                if hasStrokable {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel("Stroke width")
                        HStack(spacing: 8) {
                            ForEach(Array(widthOptions.enumerated()), id: \.offset) { index, width in
                                widthButton(
                                    width: width,
                                    index: index,
                                    isSelected: currentStrokeWidth == width
                                ) {
                                    engine.updateSelectionStyle { $0.strokeWidth = width }
                                }
                            }
                        }
                    }
                }

                if hasText {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel("Text size")
                        HStack(spacing: 5) {
                            ForEach(Array(Palette.fontSizes.enumerated()), id: \.offset) { _, size in
                                sizeButton(size: size, isSelected: currentFontSize == size) {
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
                            onEditingChanged: { editing in
                                if editing {
                                    engine.beginGestureEdit()
                                } else {
                                    engine.commitGestureEdit()
                                }
                            }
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
        }
    }

    // MARK: Controls

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Theme.uiFont(11, weight: .bold))
            .tracking(0.9)
            .foregroundStyle(Color.textSecondary)
    }

    private func strokeSwatch(color: RGBAColor, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(color.adapted(forDarkMode: isDark).color)
                .frame(width: 26, height: 26)
                .overlay(Circle().stroke(Color.black.opacity(0.12), lineWidth: 1))
                .padding(3)
                .overlay(Circle().stroke(isSelected ? Color.accent : Color.clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stroke color")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
            .frame(width: 24, height: 24)
            .padding(3)
            .overlay(Circle().stroke(isSelected ? Color.accent : Color.clear, lineWidth: 2))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color == nil ? "No fill" : "Fill color")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func widthButton(width: CGFloat, index: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let sampleHeight: CGFloat = usesHighlighterWidths ? 5 + CGFloat(index) * 3.5 : 2.5 + CGFloat(index) * 3.5
        return Button(action: action) {
            Capsule()
                .fill(isSelected ? Color.accent : Color.textPrimary.opacity(0.75))
                .frame(width: 26, height: sampleHeight)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(
                    isSelected ? Color.accentSoft : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stroke width \(index + 1)")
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
                    Color(uiColor: Theme.dynamic(0xF3F2EE, 0x2A2A30)),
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
                    Color(uiColor: Theme.dynamic(0xF3F2EE, 0x2A2A30)),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
