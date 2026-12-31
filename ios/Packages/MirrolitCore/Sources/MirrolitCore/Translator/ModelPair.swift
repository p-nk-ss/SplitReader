import Foundation

/// One Offline HQ model (Mozilla's models all have English on one side):
/// `domain/translator/OfflineModelStore.kt`'s `ModelPair`. Kotlin's `require` becomes a failable
/// init: nil unless one side is English and the two sides differ.
public struct ModelPair: Hashable, Sendable {
    public let source: Language
    public let target: Language

    public init?(source: Language, target: Language) {
        guard source != target, source == .english || target == .english else { return nil }
        self.source = source
        self.target = target
    }

    /// "en-ru": the pack's folder and manifest name.
    public var id: String { "\(source.code)-\(target.code)" }
}

/// An installed pack and its size on disk.
public struct InstalledPack: Equatable, Sendable {
    public let pair: ModelPair
    public let bytes: Int64

    public init(pair: ModelPair, bytes: Int64) {
        self.pair = pair
        self.bytes = bytes
    }
}

/// The models that translate `source` into `target` (`data/bergamot/BergamotRoutes.kt`): none for
/// one language, one when either side is English, otherwise two through English.
public func routeFor(_ source: Language, _ target: Language) -> [ModelPair] {
    if source == target { return [] }
    if let direct = ModelPair(source: source, target: target) { return [direct] }
    // Both sides differ from English here, so both legs exist.
    return [ModelPair(source: source, target: .english)!, ModelPair(source: .english, target: target)!]
}

// MARK: Errors (`domain/translator/OfflinePackExceptions.kt`, and the HTTP error of an online engine)

/// A pack's download failed after `bytes` bytes of it were fetched.
public struct OfflinePackDownloadError: Error, Sendable, CustomStringConvertible {
    public let pair: ModelPair
    public let bytes: Int64
    public let cause: (any Error)?

    public init(pair: ModelPair, bytes: Int64, cause: (any Error)? = nil) {
        self.pair = pair
        self.bytes = bytes
        self.cause = cause
    }

    public var description: String { "Offline pack \(pair.id) download failed" }
}

/// An installed pack is damaged; it was deleted and is downloaded again on the next ensure.
public struct OfflinePackCorruptError: Error, Equatable, Sendable, CustomStringConvertible {
    public let pair: ModelPair

    public init(pair: ModelPair) { self.pair = pair }

    public var description: String { "Offline pack \(pair.id) is corrupted" }
}

/// Not enough free space for a pack.
public struct InsufficientStorageError: Error, Equatable, Sendable, CustomStringConvertible {
    public let neededBytes: Int64

    public init(neededBytes: Int64) { self.neededBytes = neededBytes }

    public var description: String { "Need \(neededBytes) bytes free" }
}

/// The Offline HQ engine cannot run (library missing, a load that keeps failing).
public struct OfflineEngineUnavailableError: Error, Equatable, Sendable, CustomStringConvertible {
    public let detail: String

    public init(detail: String) { self.detail = detail }

    public var description: String { "Offline HQ engine unavailable: \(detail)" }
}

/// An installed pack failed while translating and must be downloaded again: thrown by Offline HQ's
/// translate instead of downloading it there, so the use case runs `prepare` (its progress shown, in
/// background work) and asks once more (Plan 2C "Differs from Android" 7).
public struct OfflinePackRepairNeededError: Error, Equatable, Sendable, CustomStringConvertible {
    public let pair: ModelPair

    public init(pair: ModelPair) { self.pair = pair }

    public var description: String { "Offline pack \(pair.id) needs to be downloaded again" }
}

// MARK: Errors of System (Apple) translation (iOS only)

/// System translation supports `source` → `target`, but iOS has not downloaded those languages.
public struct SystemLanguagesNotInstalledError: Error, Equatable, Sendable, CustomStringConvertible {
    public let source: Language
    public let target: Language

    public init(source: Language, target: Language) {
        self.source = source
        self.target = target
    }

    public var description: String { "System languages \(source.code)-\(target.code) are not downloaded" }
}

/// A failure of Apple's translation other than languages not downloaded, with what the reader is told
/// about it. Apple's own error goes to the log (`SystemTranslationLog`), not here.
public struct SystemTranslationUnavailableError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Reason: Equatable, Sendable {
        /// This system has no translation for apps.
        case unavailable
        case pairUnsupported(Language, Language)
        case timedOut
        /// Anything else, with a short code the reader can report ("internalError", "Translation 16").
        case failed(code: String)
    }

    public let reason: Reason

    public init(_ reason: Reason = .unavailable) { self.reason = reason }

    /// The card's text; it may name the card's buttons.
    public var description: String {
        switch reason {
        case .unavailable: "\(short) on this device."
        case .pairUnsupported: "\(short) on this device — tap Switch translator"
        case .timedOut: "\(short) to answer. Retry, or tap Switch translator."
        case .failed: "\(short). Retry, or tap Switch translator."
        }
    }

    /// One line without the names of any button (the compact pill, the word bubble).
    public var short: String {
        switch reason {
        case .unavailable:
            "System translation isn't available"
        case let .pairUnsupported(source, target):
            "\(TranslationProvider.system.displayName) doesn't support \(source.code.uppercased())→\(target.code.uppercased())"
        case .timedOut:
            "System translation took too long"
        case .failed(let code):
            "System translation failed (\(code))"
        }
    }

    /// The same request would only be refused again.
    public var isPersistent: Bool {
        if case .pairUnsupported = reason { true } else { false }
    }
}

/// A non-2xx answer from an online engine: its status code and reason phrase (Android:
/// `retrofit2.HttpException`; a Core type here so the use case can match 401/403/429).
public struct TranslationHTTPError: Error, Equatable, Sendable, CustomStringConvertible {
    public let status: Int
    public let reason: String

    public init(status: Int, reason: String) {
        self.status = status
        self.reason = reason
    }

    public var description: String { "HTTP \(status) \(reason)" }
}

/// A rate limit (`cause`, a 429) that outlasted the retries already made for it: Quick Translate
/// repeats a failed piece of a long paragraph itself, with `TranslateTextUseCase.RATE_LIMIT_BACKOFF`.
/// The use case reports it as `cause` and never repeats the paragraph for it.
public struct RateLimitRetriesSpentError: Error, Equatable, Sendable, CustomStringConvertible {
    public let cause: TranslationHTTPError

    public init(cause: TranslationHTTPError) {
        self.cause = cause
    }

    public var description: String { cause.description }
}
