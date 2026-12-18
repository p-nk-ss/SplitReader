import Foundation
import MirrolitCore
import Observation

/// The reader's Save (ReaderViewModel.kt:668-691's `saveWord` and ReaderScreen.kt:103-114's Toast,
/// as its own unit beside the reader's view model): builds what a Save stores from the translation
/// model's public state, runs `SaveWordUseCase` and shows its result on `notice`.
///
/// Differs from Android (the plan's "Differs from Android" 1, 2 and 9): the result is a
/// `TransientNotice`, not a Toast; a Save while the previous Save runs is dropped; a failed write is
/// reported, never a crash, and shows nothing.
@MainActor
@Observable
final class ReaderWordSaver {
    static let saveFailedMessage = "Word save failed"

    let uri: String
    let notice: TransientNotice
    /// A save is running: another `save` is dropped.
    private(set) var isSaving = false

    @ObservationIgnored private let saveWord: SaveWordUseCase
    @ObservationIgnored private let crashReporter: any CrashReporter

    init(uri: String, save: SaveWordUseCase, crashReporter: any CrashReporter, notice: TransientNotice) {
        self.uri = uri
        saveWord = save
        self.crashReporter = crashReporter
        self.notice = notice
    }

    /// `SaveWordRequest.make` from the model's selection, that paragraph's note, `source`, `target`
    /// and `uri`: nil unless a WORD selection's translation is `.ready` (Save never translates).
    func request(from translation: ReaderTranslationModel, book: Book) -> SaveWordRequest? {
        let selection = translation.selection
        return SaveWordRequest.make(
            selection: selection, book: book, bookUri: uri,
            note: selection.flatMap { translation.snapshot.note($0.chapter, $0.paragraph) },
            bookSource: translation.source, target: translation.target)
    }

    /// Nil, and nothing runs, for a nil request or while a save runs. Shows `text(result)`; a thrown
    /// error is reported once (a CancellationError is not) and shows nothing.
    @discardableResult
    func save(_ request: SaveWordRequest?) -> Task<Void, Never>? {
        guard let request, !isSaving else { return nil }
        isSaving = true
        let saveWord = saveWord
        return Task {
            defer { isSaving = false }
            do {
                let result = try await saveWord(request)
                notice.show(Self.text(result))
            } catch is CancellationError {
            } catch {
                crashReporter.recordNonFatal(error, message: Self.saveFailedMessage)
            }
        }
    }

    /// The notice for `result` (Android's `saved_to_dictionary`, `already_in_dictionary`,
    /// `nothing_to_save`).
    static func text(_ result: SaveWordResult) -> String {
        switch result {
        case .saved: "Saved to dictionary"
        case .duplicate: "Already in your dictionary"
        case .empty: "Nothing to save"
        }
    }
}
