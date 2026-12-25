import SwiftUI
import Translation

struct TranslationJob: Equatable {
    let id = UUID()
    let text: String
    let direction: TranslationDirection
}

/// Runs jobs through Apple's on-device translation. The system asks to download Arabic or English the
/// first time; after that it works offline.
@available(iOS 18.0, *)
struct TranslationRunner: ViewModifier {
    let job: TranslationJob?
    let onFinish: (TranslationJob, Result<String, Error>) -> Void

    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onChange(of: job) { _, job in
                guard let job else { return }
                if configuration?.source == job.direction.source, configuration?.target == job.direction.target {
                    // Same languages again: ask for a fresh run instead of a new session setup.
                    configuration?.invalidate()
                } else {
                    configuration = TranslationSession.Configuration(
                        source: job.direction.source,
                        target: job.direction.target
                    )
                }
            }
            .translationTask(configuration) { session in
                guard let job else { return }
                do {
                    let response = try await session.translate(job.text)
                    onFinish(job, .success(response.targetText))
                } catch {
                    onFinish(job, .failure(error))
                }
            }
    }
}

extension View {
    @ViewBuilder
    func runsTranslation(
        _ job: TranslationJob?,
        onFinish: @escaping (TranslationJob, Result<String, Error>) -> Void
    ) -> some View {
        if #available(iOS 18.0, *) {
            modifier(TranslationRunner(job: job, onFinish: onFinish))
        } else {
            self
        }
    }
}
