import SwiftUI

struct BoardTopBar: View {
    let title: String
    let engine: CanvasEngine
    @Binding var fingerDrawing: Bool
    let onBack: () -> Void
    let onExportPNG: () -> Void
    let onExportPDF: () -> Void
    let onSelectAll: () -> Void
    let onZoomToFit: () -> Void
    let onTranslate: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                        .frame(width: 38, height: 38)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to files")

                Text(title)
                    .font(Theme.uiFont(17, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 240, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.panelBorder, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.10), radius: 16, x: 0, y: 5)

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                barButton("arrow.uturn.backward", label: "Undo", action: { engine.undo() })
                    .disabled(!engine.canUndo)
                    .opacity(engine.canUndo ? 1 : 0.35)
                barButton("arrow.uturn.forward", label: "Redo", action: { engine.redo() })
                    .disabled(!engine.canRedo)
                    .opacity(engine.canRedo ? 1 : 0.35)

                barDivider

                barButton(
                    "grid",
                    label: engine.gridEnabled ? "Hide grid" : "Show grid",
                    isActive: engine.gridEnabled,
                    action: { engine.toggleGrid() }
                )

                barButton("character.bubble", label: "Translate", action: onTranslate)

                Menu {
                    Button { onExportPNG() } label: { Label("PNG Image", systemImage: "photo") }
                    Button { onExportPDF() } label: { Label("PDF Document", systemImage: "doc.richtext") }
                } label: {
                    barIcon("square.and.arrow.up")
                }
                .accessibilityLabel("Export board")

                Menu {
                    Button { onSelectAll() } label: { Label("Select All", systemImage: "square.dashed") }
                    Button {
                        engine.duplicateSelection()
                    } label: {
                        Label("Duplicate Selection", systemImage: "plus.square.on.square")
                    }
                    .disabled(engine.selection.isEmpty)
                    Button {
                        engine.copySelection()
                    } label: {
                        Label("Copy Selection", systemImage: "doc.on.doc")
                    }
                    .disabled(engine.selection.isEmpty)
                    Button {
                        engine.paste()
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard")
                    }
                    .disabled(!engine.canPaste)
                    Divider()
                    Button { onZoomToFit() } label: { Label("Zoom to Fit", systemImage: "arrow.up.left.and.arrow.down.right") }
                    Toggle(isOn: $fingerDrawing) { Label("Draw with Finger", systemImage: "hand.draw") }
                } label: {
                    barIcon("ellipsis")
                }
                .accessibilityLabel("More board actions")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(Color.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.panelBorder, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.10), radius: 16, x: 0, y: 5)
        }
    }

    private func barButton(_ symbol: String, label: String, isActive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isActive ? Color.accent : Color.textPrimary)
                .frame(width: 36, height: 36)
                .background(isActive ? Color.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func barIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color.textPrimary)
            .frame(width: 36, height: 36)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.panelBorder)
            .frame(width: 1, height: 22)
            .padding(.horizontal, 3)
    }
}
