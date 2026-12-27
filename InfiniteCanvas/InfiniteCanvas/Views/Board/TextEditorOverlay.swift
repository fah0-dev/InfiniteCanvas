import SwiftUI

/// Live text field positioned over the element being edited: freeform text, sticky notes, section
/// frame headers or smart connector midpoint labels. Typing `expr =` solves automatically on commit.
struct TextEditorOverlay: View {
    let engine: CanvasEngine
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { _ in
            if let id = engine.editingTextID, let element = engine.element(id) {
                editor(for: element)
            }
        }
        .allowsHitTesting(engine.editingTextID != nil)
        .task(id: engine.editingTextID) {
            guard engine.editingTextID != nil else { return }
            try? await Task.sleep(for: .milliseconds(80))
            isFocused = true
        }
        .onChange(of: isFocused) { _, focused in
            if !focused, engine.editingTextID != nil {
                engine.commitTextEditing()
            }
        }
    }

    @ViewBuilder
    private func editor(for element: BoardElement) -> some View {
        let id = element.id
        let zoom = engine.camera.zoom
        let rightToLeft = TextLayout.isRightToLeft(element.text)

        switch element.kind {
        case .stickyNote:
            let cardRect = engine.camera.screenRect(for: element.frame)
            let fontSize = max(element.style.fontSize * zoom, 13)
            let inkColor = colorScheme == .dark ? Color.white : element.style.stroke.color

            TextField("Write note… (tip: 120*12=)", text: Binding(
                get: { engine.element(id)?.text ?? "" },
                set: { engine.updateEditingText($0) }
            ), axis: .vertical)
            .font(Font(TextLayout.font(size: fontSize, fontStyle: element.style.fontStyle)))
            .foregroundStyle(inkColor)
            .tint(Color.accent)
            .textFieldStyle(.plain)
            .multilineTextAlignment(rightToLeft ? .trailing : .leading)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .frame(width: max(cardRect.width - 28, 80), alignment: rightToLeft ? .trailing : .leading)
            .padding(8)
            .background(Color.panel.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.accent, lineWidth: 2))
            .focused($isFocused)
            .offset(x: cardRect.minX + 6, y: cardRect.minY + 6)

        case .frame:
            let topOrigin = engine.camera.screenPoint(for: CGPoint(x: element.frame.minX, y: element.frame.minY - 34))
            TextField("Section title", text: Binding(
                get: { engine.element(id)?.text ?? "" },
                set: { engine.updateEditingText($0) }
            ))
            .font(Theme.uiFont(16, weight: .bold))
            .foregroundStyle(Color.textPrimary)
            .tint(Color.accent)
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: 180, maxWidth: 320)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.accent, lineWidth: 2))
            .focused($isFocused)
            .offset(x: topOrigin.x, y: topOrigin.y)

        case .arrow, .line:
            let midLocal = element.points.count >= 2
                ? CGPoint(x: (element.points[0].x + element.points[1].x) * 0.5, y: (element.points[0].y + element.points[1].y) * 0.5)
                : CGPoint(x: element.frame.width * 0.5, y: element.frame.height * 0.5)
            let midScreen = engine.camera.screenPoint(for: CanvasGeometry.worldPoint(fromLocal: midLocal, in: element))
            TextField("Connector label", text: Binding(
                get: { engine.element(id)?.text ?? "" },
                set: { engine.updateEditingText($0) }
            ))
            .font(Theme.uiFont(14, weight: .semibold))
            .foregroundStyle(Color.textPrimary)
            .multilineTextAlignment(.center)
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(width: 150)
            .background(Color.panel, in: Capsule())
            .overlay(Capsule().stroke(Color.accent, lineWidth: 2))
            .focused($isFocused)
            .offset(x: midScreen.x - 75, y: midScreen.y - 16)

        default:
            let origin = engine.camera.screenPoint(for: element.frame.origin)
            let fontSize = max(element.style.fontSize * zoom, 12)
            let color = element.style.stroke.adapted(forDarkMode: colorScheme == .dark).color
            let measured = TextLayout.size(
                of: element.text.isEmpty ? "Type here" : element.text,
                fontSize: element.style.fontSize,
                fontStyle: element.style.fontStyle
            )

            TextField("Type here", text: Binding(
                get: { engine.element(id)?.text ?? "" },
                set: { engine.updateEditingText($0) }
            ), axis: .vertical)
            .font(Font(TextLayout.font(size: fontSize, fontStyle: element.style.fontStyle)))
            .foregroundStyle(color)
            .tint(Color.accent)
            .textFieldStyle(.plain)
            .multilineTextAlignment(rightToLeft ? .trailing : .leading)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .lineLimit(1...40)
            .fixedSize(horizontal: true, vertical: true)
            .frame(minWidth: max(measured.width * zoom, 56), alignment: rightToLeft ? .trailing : .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(Color.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.accent.opacity(0.65), lineWidth: 1.5)
            )
            .focused($isFocused)
            .offset(x: origin.x - 6, y: origin.y - 4)
        }
    }
}
