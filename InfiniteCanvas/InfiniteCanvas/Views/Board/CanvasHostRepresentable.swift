import SwiftUI

struct CanvasHostRepresentable: UIViewRepresentable {
    let engine: CanvasEngine

    func makeUIView(context: Context) -> CanvasHostView {
        let view = CanvasHostView(engine: engine)
        view.refreshFromEngine()
        return view
    }

    func updateUIView(_ uiView: CanvasHostView, context: Context) {
        uiView.refreshFromEngine()
    }
}
