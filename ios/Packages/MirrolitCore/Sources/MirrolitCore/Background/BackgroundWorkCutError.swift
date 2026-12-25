/// Work the system cut: the app's background time ran out while the work ran, and its caller had not
/// cancelled it. Thrown by the app's background work (`BackgroundWork.run`) itself, so no caller
/// guesses a cut from a `CancellationError`; the caller's own cancel stays `CancellationError`.
///
/// Not a failure: nothing is shown and nothing is reported. `TranslateTextUseCase` ends a request
/// whose pack download was cut as it ends a cancelled one; a download the reader or the Catalog asked
/// for is started again as `CutDownloadRule` decides.
public struct BackgroundWorkCutError: Error, Equatable, Sendable {
    public init() {}
}
