import UIKit
import Vision

/// Reads handwriting on the board with on-device text recognition.
enum HandwritingReader {
    private static let wanted: Set<String> = ["ar", "ars", "en"]

    static func text(in elements: [BoardElement]) async throws -> String {
        // Plain black pen on white paper at a comfortable size reads best.
        let ink = elements.filter(\.isPenStroke).map { element in
            var element = element
            element.style.stroke = RGBAColor(red: 0, green: 0, blue: 0)
            element.style.opacity = 1
            return element
        }
        guard let box = CanvasGeometry.boundingBox(of: ink) else { return "" }
        let scale = min(max(1200 / max(box.width, box.height, 1), 0.5), 12)
        guard let image = BoardRenderer.renderImage(elements: ink, scale: scale, isDark: false).cgImage else { return "" }

        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let languages = try request.supportedRecognitionLanguages().filter { identifier in
                wanted.contains(identifier.split(separator: "-").first.map(String.init) ?? "")
            }
            // Arabic first: its models also read Latin letters, not the other way around.
            request.recognitionLanguages = languages.sorted { $0.hasPrefix("ar") && !$1.hasPrefix("ar") }
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
        }.value
    }
}
