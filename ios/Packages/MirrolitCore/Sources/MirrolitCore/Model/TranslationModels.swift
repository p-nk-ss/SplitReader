import Foundation

/// Why `TranslationRepository.resolve` served another provider than the one asked
/// (`domain/model/Resolution.kt`).
public enum FallbackReason: Sendable {
    /// The provider runs but cannot translate this pair (DeepL and Hindi; a pair not in the manifest).
    case unsupportedPair
    /// A keyless engine that is not running.
    case engineUnavailable
}

/// Who translates a segment (`domain/model/Resolution.kt`): the provider asked, an announced
/// replacement, or nobody until the reader adds a key. Never a silent fallback.
public enum Resolution: Equatable, Sendable {
    case ready(TranslationProvider)
    case fallback(requested: TranslationProvider, servedBy: TranslationProvider, reason: FallbackReason)
    case notConfigured(TranslationProvider)
}

/// Why a paragraph's translation is not an ordinary one from the book's language
/// (`domain/model/ParagraphNote.kt`).
public enum ParagraphNote: Equatable, Sendable {
    /// Translated from this language, not the book's.
    case translatedFrom(Language)
    /// Shown as it is: already in the target language, or in one that cannot be translated (its code).
    case original(String)
    /// In this language, whose on-device model for the provider is not downloaded: shown as it is
    /// until the reader asks for the download (never started on its own).
    case needsModel(Language, TranslationProvider)
}

/// `domain/model/TranslationState.kt`.
public enum TranslationState: Equatable, Sendable {
    case idle
    /// Progress 0…1, or nil when unknown: the model's `prepare`, which for an installed pack is only
    /// a check (every Offline HQ segment starts with one).
    case downloadingModel(Float?)
    /// Progress 0…1, or nil when unknown: a pack that was not installed when the use case asked is
    /// really being downloaded (a first download, or the repair of a damaged or deleted pack). The
    /// reader shows it whatever segment asked (Plan 2C "Differs" 7); `ReaderTranslationEngine`
    /// publishes it as `downloadingModel`, so `TranslationUpdate.state` never holds it. The reader
    /// model reads it as `downloadingModel`; `SelectionTranslator` ignores both (a lookup never
    /// prepares a pack: it reads the reader's download from the engine instead).
    case fetchingModel(Float?)
    case translating(Int)
    /// Paragraph `index`'s translation; `note` says when it is not an ordinary one.
    case partial(index: Int, text: String, note: ParagraphNote?)
    /// A failure: `message` for the banner (may name its buttons); `persistent` when retrying will
    /// not help (no or invalid key) so scrolling does not clear it; `short` without button
    /// references, for the popup (Kotlin defaults it to `message`). `systemPair`: the pair System
    /// (Apple) gave no answer about, or (persistent) does not translate; nil for any other failure.
    case error(message: String, persistent: Bool = false, short: String, systemPair: LanguagePair? = nil)
    /// The chosen provider cannot serve this segment; `servedBy` translated it instead.
    case fallbackNotice(requested: TranslationProvider, servedBy: TranslationProvider, reason: FallbackReason)
    /// `provider` (System) can translate `source` → `target`, but iOS has not downloaded those
    /// languages: nothing is translated until the reader downloads them (iOS's own sheet, opened only
    /// by a button the reader taps). An iOS state, not Android's: handled as a persistent error.
    case needsDownload(source: Language, target: Language, provider: TranslationProvider)

    /// A transient error whose popup text is the banner's (Kotlin's `Error(message)` defaults).
    public static func transientError(_ message: String) -> TranslationState {
        .error(message: message, persistent: false, short: message)
    }
}

/// Characters sent to a key provider this month (UTC) and its free monthly allowance
/// (`domain/model/TranslationUsage.kt`).
public struct TranslationUsage: Equatable, Sendable {
    public let charactersThisMonth: Int64
    public let monthlyLimit: Int64?

    public init(charactersThisMonth: Int64, monthlyLimit: Int64?) {
        self.charactersThisMonth = charactersThisMonth
        self.monthlyLimit = monthlyLimit
    }
}

/// One provider's setup as the settings show it (`domain/model/TranslatorConfig.kt`).
public struct ProviderConfig: Equatable, Sendable {
    public let configured: Bool
    /// The secondary setting's value (Azure's region), "" when unset or not applicable.
    public let secondaryValue: String

    public init(configured: Bool, secondaryValue: String = "") {
        self.configured = configured
        self.secondaryValue = secondaryValue
    }
}

/// The translator settings now (`TranslatorConfigState`, without Android's LibreTranslate `notice`).
public struct TranslatorConfigState: Equatable, Sendable {
    /// The provider in use: the reader's choice, or the default (Offline HQ).
    public let current: TranslationProvider
    public let configs: [TranslationProvider: ProviderConfig]
    public let usage: [TranslationProvider: TranslationUsage]

    public init(
        current: TranslationProvider,
        configs: [TranslationProvider: ProviderConfig],
        usage: [TranslationProvider: TranslationUsage] = [:]
    ) {
        self.current = current
        self.configs = configs
        self.usage = usage
    }
}

/// What a book (or a paragraph) is written in, as detected from its text
/// (`domain/model/SourceDetection.kt`).
public enum SourceDetection: Equatable, Sendable {
    /// One of the languages the app translates from.
    case supported(Language)
    /// A language the app cannot translate from, by its normalised tag: "fi", "fil", or romanised
    /// text of a non-Latin-script language ("hi-latn").
    case unsupported(String)
    /// No language could be told from the text.
    case unknown

    /// Supported languages not written in Latin script: their "-Latn" text is romanised.
    private static let nonLatinScript: Set<Language> = [
        .ukrainian, .russian, .chinese, .japanese, .korean, .arabic, .hindi,
    ]

    /// A detector tag reduced to what matters for translation: lowercased (locale-invariant), its
    /// base before "-" ("de-Latn" → "de", "zh-Hant" → "zh"), except romanised text of a language
    /// written in another script ("hi-Latn" → "hi-latn"): the engines expect Devanagari, so to them
    /// it is unsupported.
    public static func normalizeTag(_ tag: String) -> String {
        let lower = tag.kotlinLowercased()
        let base = lower.kotlinSubstringBefore("-")
        let romanised = lower.kotlinHasSuffix("-latn")
            && Language.fromCodeOrNull(base).map(nonLatinScript.contains) == true
        return romanised ? lower : base
    }

    /// A detector tag as a detection: one of the 18 languages, or an unsupported one.
    public static func fromTag(_ tag: String) -> SourceDetection {
        let normalized = normalizeTag(tag)
        return Language.fromCodeOrNull(normalized).map(SourceDetection.supported) ?? .unsupported(normalized)
    }
}
