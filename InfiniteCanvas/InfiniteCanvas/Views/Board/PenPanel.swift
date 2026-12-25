import SwiftUI

/// Shared floating card used by the contextual panels on the board. Its header has the button that
/// moves the panel, and tall content scrolls instead of running off the screen.
struct FloatingPanel<Content: View>: View {
    let title: String
    private let content: Content
    @AppStorage(DockPosition.panelKey) private var dock: DockPosition = .bottomLeft
    @State private var contentHeight: CGFloat = 400

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                PanelLabel(title)
                Spacer()
                DockMenu(title: "Move panel", position: $dock)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 6)

            ScrollView {
                content
                    .padding(.horizontal, 14)
                    .padding(.top, 2)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: PanelHeightKey.self, value: proxy.size.height)
                    })
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: contentHeight)
            .onPreferenceChange(PanelHeightKey.self) { contentHeight = $0 }
        }
        .frame(width: 256)
        .background(Color.panel.opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.panelBorder, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.10), radius: 18, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("floatingPanel")
    }
}

private struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct PenPanel: View {
    let engine: CanvasEngine
    @AppStorage("handwritingEnhancer") private var enhancesHandwriting = true

    private var isHighlighter: Bool { engine.activeTool == .highlighter }

    var body: some View {
        FloatingPanel(title: isHighlighter ? "Highlighter" : "Pen") {
            VStack(alignment: .leading, spacing: 14) {
                ColorSection(
                    title: "Color",
                    slot: isHighlighter ? .highlighter : .ink,
                    selected: isHighlighter ? engine.highlighterColor : engine.penColor,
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
                    Toggle(isOn: $enhancesHandwriting) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Handwriting enhancer")
                                .font(Theme.uiFont(13, weight: .semibold))
                                .foregroundStyle(Color.textPrimary)
                            Text("Smooths Arabic & English writing")
                                .font(Theme.uiFont(11))
                                .foregroundStyle(Color.textSecondary)
                        }
                    }
                    .tint(.accent)
                }
            }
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
