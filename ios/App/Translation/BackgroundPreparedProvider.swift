import Foundation
import MirrolitCore

/// Offline HQ's provider as the repository sees it ("Differs from Android" 5): a pack download
/// survives a short trip to the background, whoever asks for it — the reader's segment
/// (`TranslateTextUseCase` → `repository.prepare`), "Download and translate", a retry, either leg of
/// a pivot.
///
/// `prepare` of a pair that is ready forwards the inner stream with no background task (the common
/// case: an installed pack). Otherwise the inner `prepare` runs inside one piece of background
/// work (both legs of a pivot), its progress forwarded, and ends with a cancellation check, so a
/// download the system cut (expiry cancels the body; the store ends quietly and keeps its `.part`)
/// never ends as a silent finish: background work reports it as `BackgroundWorkCutError`, which
/// ends the stream. Ending the iteration cancels the work. Every other member forwards unchanged. A damaged pack is repaired through `prepare`
/// too: the inner `translate` never downloads (a missing or damaged pack throws
/// `OfflinePackRepairNeededError`), and the use case calls `prepare` again (its progress shown,
/// inside background work: the pack is not installed). So `translate` needs no background work.
struct BackgroundPreparedProvider: TranslationProviderApi {
    let inner: any TranslationProviderApi
    let background: any BackgroundWork

    var id: TranslationProvider { inner.id }

    func isConfigured() -> Bool { inner.isConfigured() }

    func supports(_ source: Language, _ target: Language) -> Bool { inner.supports(source, target) }

    func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        try await inner.translate(text, source, target)
    }

    func readiness(_ source: Language, _ target: Language) async -> PairReadiness {
        await inner.readiness(source, target)
    }

    func prepare(_ source: Language, _ target: Language) -> AsyncThrowingStream<Float, any Error> {
        let inner = inner
        let background = background
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if await inner.readiness(source, target) == .installed {
                        for try await progress in inner.prepare(source, target) { continuation.yield(progress) }
                    } else {
                        try await background.run("Offline HQ \(source.code)→\(target.code)") {
                            for try await progress in inner.prepare(source, target) { continuation.yield(progress) }
                            try Task.checkCancellation()
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
