import SwiftUI

/// A live text field positioned exactly over the text element being edited. It follows the camera
/// transform for its origin and font size, and commits through the engine when focus is lost.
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

    private func editor(for element: BoardElement) -> some View {
        let id = element.id
        let origin = engine.camera.screenPoint(for: element.frame.origin)
        let zoom = engine.camera.zoom
        let fontSize = max(element.style.fontSize * zoom, 12)
        let color = element.style.stroke.adapted(forDarkMode: colorScheme == .dark).color
        let rightToLeft = TextLayout.isRightToLeft(element.text)
        let measured = TextLayout.size(
            of: element.text.isEmpty ? "Type here" : element.text,
            fontSize: element.style.fontSize
        )

        return TextField("Type here", text: Binding(
            get: { engine.element(id)?.text ?? "" },
            set: { engine.updateEditingText($0) }
        ), axis: .vertical)
        .font(Font(TextLayout.font(size: fontSize)))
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
