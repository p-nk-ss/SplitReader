import Foundation
import Testing
@testable import MirrolitCore

/// `domain/model/TranslationProvider.kt` with System (Apple) in ML Kit's place: names (the persistence
/// id), flags and the picker's strings, verbatim.
@Suite struct TranslationProviderTests {

    @Test("six providers in the picker's order: Android's, with System after Offline HQ")
    func casesInOrder() {
        #expect(TranslationProvider.allCases.map(\.rawValue) == [
            "BERGAMOT", "SYSTEM", "QUICK_TRANSLATE", "GOOGLE_CLOUD", "DEEPL", "AZURE",
        ])
    }

    @Test("the five Android providers keep their persistence ids")
    func oldRawValues() {
        #expect(TranslationProvider(rawValue: "BERGAMOT") == .bergamot)
        #expect(TranslationProvider(rawValue: "QUICK_TRANSLATE") == .quickTranslate)
        #expect(TranslationProvider(rawValue: "GOOGLE_CLOUD") == .googleCloud)
        #expect(TranslationProvider(rawValue: "DEEPL") == .deepl)
        #expect(TranslationProvider(rawValue: "AZURE") == .azure)
        #expect(TranslationProvider(rawValue: "SYSTEM") == .system)
    }

    @Test("every online translator names who receives the text, and no on-device one does")
    func sendsTextToIffNetwork() {
        for p in TranslationProvider.allCases {
            #expect((p.sendsTextTo != nil) == p.requiresNetwork, "\(p)")
        }
        #expect(TranslationProvider.allCases.map(\.sendsTextTo) == [
            nil, nil, "Google", "Google Cloud", "DeepL", "Microsoft Azure",
        ])
    }

    @Test("a key provider is exactly an advanced one, and exactly one whose usage is tracked")
    func keyIffAdvancedIffUsage() {
        for p in TranslationProvider.allCases {
            #expect(p.requiresApiKey == (p.category == .advanced), "\(p)")
            #expect(p.requiresApiKey == p.tracksUsage, "\(p)")
        }
        #expect(TranslationProvider.allCases.filter(\.requiresApiKey) == [.googleCloud, .deepl, .azure])
    }

    @Test("Offline HQ and System work without a network")
    func network() {
        #expect(TranslationProvider.allCases.filter { !$0.requiresNetwork } == [.bergamot, .system])
    }

    @Test("only Offline HQ has model packs of its own and splits sentences")
    func offlineHQOnlyFlags() {
        #expect(TranslationProvider.allCases.filter(\.usesModelPacks) == [.bergamot])
        #expect(TranslationProvider.allCases.filter(\.splitsSentences) == [.bergamot])
    }

    @Test("display names and descriptions are Android's, System's its own")
    func strings() {
        #expect(TranslationProvider.allCases.map(\.displayName) == [
            "Offline HQ", "System (Apple)", "Quick Translate (free, online)", "Google Cloud Translation", "DeepL",
            "Azure Translator",
        ])
        #expect(TranslationProvider.allCases.map(\.description) == [
            "Higher-quality on-device translation (Mozilla models). ~30 MB per language, downloads on first use. Non-English pairs go through English.",
            "Apple's on-device translation. Languages are downloaded by iOS and shared with the Translate app.",
            "Fast online translation. No setup; needs internet.",
            "Official API. 500K characters/month free, paid after.",
            "DeepL Free API. 500K characters/month free with own key.",
            "Microsoft Azure Translator. 2M characters/month free (F0 tier).",
        ])
        #expect(TranslationProvider.allCases.map(\.helpUrl) == [
            nil, nil, nil,
            "console.cloud.google.com → Translation API → API key",
            "deepl.com/pro-api (free plan)",
            "portal.azure.com → Translator resource → Keys and Endpoint",
        ])
        #expect(TranslationProvider.allCases.map(\.stabilityNote) == [
            nil, nil, "Unofficial endpoint — may be rate-limited or break without notice.", nil, nil, nil,
        ])
    }

    @Test("only Azure has a secondary field, its region")
    func secondary() {
        #expect(TranslationProvider.allCases.map(\.secondaryLabel) == [nil, nil, nil, nil, nil, "Region"])
        #expect(TranslationProvider.allCases.map(\.secondaryPlaceholder) == [nil, nil, nil, nil, nil, "global"])
    }

    @Test("the rated free translators carry their rating; System and the paid ones none")
    func stars() {
        #expect(TranslationProvider.allCases.map(\.qualityStars) == [2.5, nil, 4, nil, nil, nil])
        #expect(TranslationProvider.allCases.map(\.category) == [.free, .free, .free, .advanced, .advanced, .advanced])
    }
}
