import Foundation
import MirrolitCore
import Synchronization
@testable import MirrolitData

/// A scripted `SystemTranslationBackend`: answers from its fields, records every call. With
/// `holdsLanguages` set, `supportedLanguages` waits until `releaseLanguages` (and reports through
/// `languagesAsked` that it is waiting).
final class FakeSystemBackend: SystemTranslationBackend, Sendable {
    enum Call: Equatable, Sendable {
        case supportedLanguages
        case status(Language, Language)
        case translate(String, Language, Language)
    }

    private struct State {
        var languages: Set<Language> = []
        var statuses: [String: SystemPairStatus] = [:]
        var translation: Result<String, any Error> = .success("")
        var calls: [Call] = []
        var holdsLanguages = false
        var held: [CheckedContinuation<Set<Language>, Never>] = []
    }

    private let state = Mutex(State())
    private let asked = AsyncStream<Void>.makeStream()

    init(languages: Set<Language> = []) {
        state.withLock { $0.languages = languages }
    }

    var calls: [Call] { state.withLock { $0.calls } }

    /// Yields once each time `supportedLanguages` starts waiting while held.
    var languagesAsked: AsyncStream<Void> { asked.stream }

    func setLanguages(_ languages: Set<Language>) { state.withLock { $0.languages = languages } }
    func setStatus(_ status: SystemPairStatus, _ source: Language, _ target: Language) {
        state.withLock { $0.statuses["\(source.code)-\(target.code)"] = status }
    }
    func setTranslation(_ result: Result<String, any Error>) { state.withLock { $0.translation = result } }
    func holdLanguages() { state.withLock { $0.holdsLanguages = true } }

    /// Ends every held `supportedLanguages` call with `languages`.
    func releaseLanguages(_ languages: Set<Language>) {
        let held = state.withLock { state -> [CheckedContinuation<Set<Language>, Never>] in
            state.holdsLanguages = false
            defer { state.held = [] }
            return state.held
        }
        for continuation in held { continuation.resume(returning: languages) }
    }

    func supportedLanguages() async -> Set<Language> {
        let (holds, languages) = state.withLock { state in
            state.calls.append(.supportedLanguages)
            return (state.holdsLanguages, state.languages)
        }
        guard holds else { return languages }
        return await withCheckedContinuation { continuation in
            state.withLock { $0.held.append(continuation) }
            asked.continuation.yield()
        }
    }

    func status(_ source: Language, _ target: Language) async -> SystemPairStatus {
        state.withLock { state in
            state.calls.append(.status(source, target))
            return state.statuses["\(source.code)-\(target.code)"] ?? .unsupported
        }
    }

    func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        let result = state.withLock { state in
            state.calls.append(.translate(text, source, target))
            return state.translation
        }
        return try result.get()
    }
}
