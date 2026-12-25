import SwiftUI

struct ZoomControls: View {
    let engine: CanvasEngine

    var body: some View {
        HStack(spacing: 2) {
            zoomButton("minus", label: "Zoom out") { engine.zoomOut() }

            Button {
                engine.resetZoom()
            } label: {
                Text("\(Int((engine.camera.zoom * 100).rounded()))%")
                    .font(Theme.uiFont(13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.textPrimary)
                    .frame(minWidth: 52, minHeight: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reset zoom to 100 percent")

            zoomButton("plus", label: "Zoom in") { engine.zoomIn() }

            Rectangle()
                .fill(Color.panelBorder)
                .frame(width: 1, height: 20)
                .padding(.horizontal, 2)

            zoomButton("arrow.up.left.and.arrow.down.right", label: "Zoom to fit") { engine.zoomToFit() }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(Color.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.panelBorder, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.10), radius: 14, x: 0, y: 5)
    }

    private func zoomButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.textPrimary)
                .frame(width: 34, height: 34)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
