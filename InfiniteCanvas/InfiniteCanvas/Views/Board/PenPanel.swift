import SwiftUI

struct PenPanel: View {
    let engine: CanvasEngine
    let startInsets: EdgeInsets
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("handwritingEnhancer") private var enhancesHandwriting = true
    @AppStorage("holdToSnapShapes") private var holdToSnapShapes = true

    private var isHighlighter: Bool { engine.activeTool == .highlighter }
    private var color: RGBAColor { isHighlighter ? engine.highlighterColor : engine.penColor }

    var body: some View {
        FloatingPanel(id: "pen", title: isHighlighter ? "Highlighter" : "Pen", startInsets: startInsets) {
            VStack(alignment: .leading, spacing: 10) {
                ColorSection(
                    slot: isHighlighter ? .highlighter : .ink,
                    selected: color,
                    onPick: setColor,
                    onDrag: setColor
                )

                ThicknessSection(
                    width: isHighlighter ? engine.highlighterWidth : engine.penWidth,
                    range: isHighlighter ? Palette.highlighterWidthRange : Palette.penWidthRange
                ) { width in
                    if isHighlighter {
                        engine.highlighterWidth = width
                    } else {
                        engine.penWidth = width
                    }
                }

                if !isHighlighter {
                    compactToggle("Handwriting enhancer", isOn: $enhancesHandwriting)
                }
                compactToggle("Hold to snap shapes", isOn: $holdToSnapShapes)
            }
        } badge: {
            Image(systemName: engine.activeTool.symbolName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(color.adapted(forDarkMode: colorScheme == .dark).color)
        }
    }

    private func compactToggle(_ label: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(Theme.uiFont(12, weight: .semibold))
                .foregroundStyle(Color.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            Toggle(label, isOn: isOn)
                .labelsHidden()
                .tint(.accent)
                .scaleEffect(0.75, anchor: .trailing)
                .frame(height: 24)
        }
    }

    private func setColor(_ color: RGBAColor) {
        if isHighlighter {
            engine.highlighterColor = color
        } else {
            engine.penColor = color
        }
    }
}
