import MirrolitCore
import MirrolitData
import SwiftUI
// `TranslationSession` is not Sendable: the sheet's one call (`prepareTranslation`) is made from the
// task SwiftUI gives it, as Apple's own samples do.
@preconcurrency import Translation

/// A request for iOS's own download sheet for System (Apple)'s languages of a pair ("Differs" 2:
/// the app never downloads them itself). Raised only by a button the reader tapped.
struct SystemDownloadRequest: Equatable, Identifiable, Sendable {
    let source: Language
    let target: Language

    var id: String { "\(source.code)→\(target.code)" }
}

extension View {
    /// Hosts iOS's download sheet for `request`: while it is set, the system asks the reader to
    /// download the pair's languages (`prepareTranslation()`). However that ends — downloaded, the
    /// reader's refusal, the progress view dismissed while the download goes on, the view gone —
    /// `onFinished` is called once with the request and `request` is set back to nil (unless another
    /// request took its place). With `-debugTranslators` (Debug builds) no sheet shows: the debug
    /// System engine "installs" the pair (`DebugSystemDownloads.install`) instead.
    func systemLanguageDownload(
        _ request: Binding<SystemDownloadRequest?>, onFinished: @escaping (SystemDownloadRequest) -> Void
    ) -> some View {
        modifier(SystemLanguageDownload(request: request, debugInstall: SystemLanguageDownload.debugInstall, onFinished: onFinished))
    }
}

/// `systemLanguageDownload`'s modifier. `debugInstall`: where the debug build "downloads" instead of
/// showing iOS's sheet (nil: the sheet; tests pass their own).
struct SystemLanguageDownload: ViewModifier {
    @Binding var request: SystemDownloadRequest?
    let debugInstall: ((SystemDownloadRequest) -> Void)?
    let onFinished: (SystemDownloadRequest) -> Void

    /// `-debugTranslators`: the debug System engine's downloads; nil otherwise (and in Release).
    static var debugInstall: ((SystemDownloadRequest) -> Void)? {
        #if DEBUG
        guard DebugLaunch.current.translators else { return nil }
        return { DebugSystemDownloads.install(source: $0.source, target: $0.target) }
        #else
        return nil
        #endif
    }

    func body(content: Content) -> some View {
        if let debugInstall {
            content.onChange(of: request, initial: true) { _, asked in
                guard let asked else { return }
                debugInstall(asked)
                finish(asked)
            }
        } else {
            // The configuration form, not `translationTask(source:target:)`: that one runs when the
            // view appears, and with no source or target it would prepare a pair nobody asked for.
            // A nil configuration runs nothing; a new one cancels the task of the one before.
            let asked = request
            content.translationTask(asked.map(Self.configuration)) { session in
                guard let asked else { return }
                // Success, refusal and cancellation end alike: the reader's model asks the system
                // what is installed now. Apple documents that dismissing the progress view throws
                // `userCancelled` while the download goes on, but not what a refusal throws, and that
                // the call returns at once, without a sheet, for languages already downloading: the
                // end tells nothing certain, so it only goes to the log.
                do {
                    try await session.prepareTranslation()
                    SystemTranslationLog.sheetEnded(asked.source, asked.target, error: nil)
                } catch {
                    SystemTranslationLog.sheetEnded(asked.source, asked.target, error: error)
                }
                finish(asked)
            }
        }
    }

    @MainActor
    private func finish(_ asked: SystemDownloadRequest) {
        if request == asked { request = nil }
        onFinished(asked)
    }

    /// The pair as the framework names it: the plain code, Chinese as Simplified (the framework
    /// matches a regional entry itself; `AppleTranslationBackend.locale(for:in:)`'s fallback).
    static func configuration(_ request: SystemDownloadRequest) -> TranslationSession.Configuration {
        TranslationSession.Configuration(source: locale(request.source), target: locale(request.target))
    }

    static func locale(_ language: Language) -> Locale.Language {
        Locale.Language(identifier: language == .chinese ? "zh-Hans" : language.code)
    }
}
