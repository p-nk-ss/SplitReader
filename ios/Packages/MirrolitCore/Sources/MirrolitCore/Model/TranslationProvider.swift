import Foundation

/// `TranslationProviderCategory` (Kotlin): free engines need no key; advanced ones need the reader's.
public enum TranslationProviderCategory: Sendable {
    case free, advanced
}

/// `domain/model/TranslationProvider.kt` without ML Kit (iOS has none). The raw value is Android's
/// enum name: the persistence id (the chosen-provider preference, cache-key and usage-key prefixes).
/// Case order is Android's. Strings are Android's, verbatim.
///
/// Rules: `requiresApiKey` ⇔ `.advanced` ⇔ `tracksUsage`; `sendsTextTo != nil` ⇔ `requiresNetwork`;
/// `requiresNetwork == false` marks the on-device engine (model packs, sentence splitting).
public enum TranslationProvider: String, CaseIterable, Sendable {
    case bergamot = "BERGAMOT"
    case quickTranslate = "QUICK_TRANSLATE"
    case googleCloud = "GOOGLE_CLOUD"
    case deepl = "DEEPL"
    case azure = "AZURE"

    public var displayName: String {
        switch self {
        case .bergamot: "Offline HQ"
        case .quickTranslate: "Quick Translate (free, online)"
        case .googleCloud: "Google Cloud Translation"
        case .deepl: "DeepL"
        case .azure: "Azure Translator"
        }
    }

    public var category: TranslationProviderCategory {
        switch self {
        case .bergamot, .quickTranslate: .free
        case .googleCloud, .deepl, .azure: .advanced
        }
    }

    // Each flag stated on its own, as Android's constructor arguments are: the rules between them
    // are pinned by tests, not by deriving one from another.

    public var requiresApiKey: Bool {
        switch self {
        case .bergamot, .quickTranslate: false
        case .googleCloud, .deepl, .azure: true
        }
    }

    public var requiresNetwork: Bool {
        switch self {
        case .bergamot: false
        case .quickTranslate, .googleCloud, .deepl, .azure: true
        }
    }

    public var tracksUsage: Bool {
        switch self {
        case .bergamot, .quickTranslate: false
        case .googleCloud, .deepl, .azure: true
        }
    }

    public var description: String {
        switch self {
        case .bergamot:
            "Higher-quality on-device translation (Mozilla models). ~30 MB per language, downloads on first use. Non-English pairs go through English."
        case .quickTranslate: "Fast online translation. No setup; needs internet."
        case .googleCloud: "Official API. 500K characters/month free, paid after."
        case .deepl: "DeepL Free API. 500K characters/month free with own key."
        case .azure: "Microsoft Azure Translator. 2M characters/month free (F0 tier)."
        }
    }

    /// The label of the provider's second setting (Azure's region); nil when it has none.
    public var secondaryLabel: String? { self == .azure ? "Region" : nil }

    public var secondaryPlaceholder: String? { self == .azure ? "global" : nil }

    /// Where the reader gets a key.
    public var helpUrl: String? {
        switch self {
        case .bergamot, .quickTranslate: nil
        case .googleCloud: "console.cloud.google.com → Translation API → API key"
        case .deepl: "deepl.com/pro-api (free plan)"
        case .azure: "portal.azure.com → Translator resource → Keys and Endpoint"
        }
    }

    public var stabilityNote: String? {
        self == .quickTranslate ? "Unofficial endpoint — may be rate-limited or break without notice." : nil
    }

    /// Who receives the text sent for translation; nil for an on-device engine.
    public var sendsTextTo: String? {
        switch self {
        case .bergamot: nil
        case .quickTranslate: "Google"
        case .googleCloud: "Google Cloud"
        case .deepl: "DeepL"
        case .azure: "Microsoft Azure"
        }
    }

    /// Our rating out of 5, shown for the free translators only.
    public var qualityStars: Float? {
        switch self {
        case .bergamot: 2.5
        case .quickTranslate: 4
        case .googleCloud, .deepl, .azure: nil
        }
    }
}
