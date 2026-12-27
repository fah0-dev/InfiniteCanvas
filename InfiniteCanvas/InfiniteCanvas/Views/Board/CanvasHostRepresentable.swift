import SwiftUI

struct CanvasHostRepresentable: UIViewRepresentable {
    let engine: CanvasEngine
    var onOpenModal: (StructuredModalTarget) -> Void = { _ in }

    func makeUIView(context: Context) -> CanvasHostView {
        let view = CanvasHostView(engine: engine)
        view.onOpenModal = onOpenModal
        view.refreshFromEngine()
        return view
    }

    func updateUIView(_ uiView: CanvasHostView, context: Context) {
        uiView.onOpenModal = onOpenModal
        uiView.refreshFromEngine()
    }
}
