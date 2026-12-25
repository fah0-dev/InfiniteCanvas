import SwiftUI

/// Shared floating card used by the contextual panels on the board.
struct FloatingPanel<Content: View>: View {
    let title: String
    private let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(Theme.uiFont(11, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(Color.textSecondary)
            content
        }
        .padding(14)
        .frame(width: 236, alignment: .leading)
        .background(Color.panel.opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.panelBorder, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.10), radius: 18, x: 0, y: 6)
    }
}

struct PenPanel: View {
    let engine: CanvasEngine
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    private var isHighlighter: Bool { engine.activeTool == .highlighter }

    private var colors: [RGBAColor] {
        isHighlighter ? Palette.highlightColors : Palette.strokeColors
    }

    private var widths: [CGFloat] {
        isHighlighter ? Palette.highlighterWidths : Palette.penWidths
    }

    private var selectedColor: RGBAColor {
        isHighlighter ? engine.highlighterColor : engine.penColor
    }

    private var selectedWidth: CGFloat {
        isHighlighter ? engine.highlighterWidth : engine.penWidth
    }

    var body: some View {
        FloatingPanel(title: isHighlighter ? "Highlighter" : "Pen") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("COLOR")
                        .font(Theme.uiFont(11, weight: .bold))
                        .tracking(0.9)
                        .foregroundStyle(Color.textSecondary)
                    HStack(spacing: 7) {
                        ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
                            Button {
                                if isHighlighter {
                                    engine.highlighterColor = color
                                } else {
                                    engine.penColor = color
                                }
                            } label: {
                                Circle()
                                    .fill(color.adapted(forDarkMode: isDark).color)
                                    .frame(width: 26, height: 26)
                                    .overlay(Circle().stroke(Color.black.opacity(0.12), lineWidth: 1))
                                    .padding(3)
                                    .overlay(Circle().stroke(selectedColor == color ? Color.accent : Color.clear, lineWidth: 2))
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Pen color")
                            .accessibilityAddTraits(selectedColor == color ? .isSelected : [])
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("THICKNESS")
                        .font(Theme.uiFont(11, weight: .bold))
                        .tracking(0.9)
                        .foregroundStyle(Color.textSecondary)
                    HStack(spacing: 8) {
                        ForEach(Array(widths.enumerated()), id: \.offset) { index, width in
                            let isSelected = selectedWidth == width
                            Button {
                                if isHighlighter {
                                    engine.highlighterWidth = width
                                } else {
                                    engine.penWidth = width
                                }
                            } label: {
                                Capsule()
                                    .fill(isSelected ? Color.accent : Color.textPrimary.opacity(0.75))
                                    .frame(width: 26, height: isHighlighter ? 5 + CGFloat(index) * 3.5 : 2.5 + CGFloat(index) * 3.5)
                                    .frame(maxWidth: .infinity, minHeight: 32)
                                    .background(
                                        isSelected ? Color.accentSoft : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(isHighlighter ? "Highlighter" : "Pen") thickness \(index + 1)")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }

                Text(isHighlighter
                     ? "Draw translucent strokes over notes."
                     : "Apple Pencil adds pressure and tilt. Use two fingers to pan and pinch to zoom.")
                    .font(Theme.uiFont(12))
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct EraserHintPanel: View {
    var body: some View {
        FloatingPanel(title: "Eraser") {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "eraser")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.accent)
                Text("Drag across ink or a shape to remove it. Grouped items are erased together.")
                    .font(Theme.uiFont(13))
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
