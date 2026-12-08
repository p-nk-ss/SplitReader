import MirrolitCore
import SwiftUI

/// What the translator picker shows (`TranslatorPickerDialog`, `TranslatorPickerDialog.kt:59-180`;
/// notes §6.2), as plain values: the two sections and each row's lines, the fill bar, and what a tap
/// on a row does. Shared by the reader and Settings: it never reads a model — each caller passes the
/// settings' state and whether System translates its pair.
struct TranslatorPickerContent: Equatable {
    static let eyebrow = "Translator"
    static let title = "Choose provider"
    static let freeSection = "FREE, NO SETUP"
    static let advancedSection = "ADVANCED (OWN API KEY)"
    static let keyConfigured = "KEY CONFIGURED"
    static let tapToAddKey = "TAP TO ADD API KEY"
    static let ourRating = "OUR RATING"
    static let fillChapter = "Translate the rest of this chapter"
    static let resetCounter = "Reset counter"
    static let reset = "Reset"
    static let cancel = "Cancel"
    /// System's note when it is the current translator but the device lacks the book's pair.
    static let systemUnavailableNote = "Not available for this book's languages"

    /// The reset confirmation's body (`ResetUsageDialog`).
    static func resetMessage(_ provider: TranslationProvider) -> String {
        "Reset the local character counter for \(provider.displayName)? The provider's actual quota on its servers is not affected — this only resets the in-app estimate."
    }

    /// The month's character count of a provider that tracks it (`UsageBar`).
    struct UsageLine: Equatable {
        enum Tone: Equatable {
            case normal
            /// At least 70 % of the monthly limit (`WarnTone`).
            case warn
            /// At least 90 % (`DangerTone`).
            case danger
        }

        let text: String
        let tone: Tone
    }

    struct Row: Equatable, Identifiable {
        let provider: TranslationProvider
        let selected: Bool
        /// "KEY CONFIGURED" / "TAP TO ADD API KEY" for a key provider; nil for a free one.
        let keyLine: String?
        /// Our rating out of 5 (the rated free translators only).
        let stars: Float?
        /// Only for a provider that tracks usage, once it counted a character this month.
        let usage: UsageLine?
        /// The stability note (Quick Translate's unofficial endpoint), or System's "not available"
        /// note when it is current without the book's pair.
        let note: String?

        var id: TranslationProvider { provider }
        /// A key provider: its row has the pencil, which always opens the key sheet.
        var hasKey: Bool { provider.requiresApiKey }
    }

    let free: [Row]
    let advanced: [Row]
    /// "Translate the rest of this chapter" (the reader only, for a key provider with the pane shown).
    let showsFillChapter: Bool

    /// The picker for `state`. System is listed when `systemSupportsPair` ("Differs" 1: the device
    /// translates the reader's pair — in Settings, any pair) or when it is the current translator
    /// (the choice is always shown, and selected); listed for that reason alone, with a book's pair
    /// (`hasPair`: the reader, not Settings), its row says it is not available. Offline HQ is always
    /// listed.
    static func make(
        _ state: TranslatorConfigState, systemSupportsPair: Bool, hasPair: Bool, canFillChapter: Bool
    ) -> TranslatorPickerContent {
        let unavailable = hasPair && state.current == .system && !systemSupportsPair
        let rows = TranslationProvider.allCases.map { row($0, state, systemUnavailable: unavailable) }
        let listsSystem = systemSupportsPair || state.current == .system
        return TranslatorPickerContent(
            free: rows.filter { $0.provider.category == .free && ($0.provider != .system || listsSystem) },
            advanced: rows.filter { $0.provider.category == .advanced },
            showsFillChapter: canFillChapter)
    }

    private static func row(
        _ provider: TranslationProvider, _ state: TranslatorConfigState, systemUnavailable: Bool
    ) -> Row {
        let usage = state.usage[provider].flatMap { usage in
            provider.tracksUsage && usage.charactersThisMonth > 0 ? usageLine(usage) : nil
        }
        let note = provider == .system && systemUnavailable ? systemUnavailableNote : provider.stabilityNote
        return Row(
            provider: provider, selected: provider == state.current,
            keyLine: provider.requiresApiKey ? (configured(provider, state) ? keyConfigured : tapToAddKey) : nil,
            stars: provider.qualityStars, usage: usage, note: note)
    }

    /// A key is stored (Kotlin: an unknown config is "not configured" for a key provider).
    private static func configured(_ provider: TranslationProvider, _ state: TranslatorConfigState) -> Bool {
        state.configs[provider]?.configured ?? false
    }

    /// Kotlin `formatChars`: "1.2M" from a million, "12K" from a thousand (whole thousands, cut, not
    /// rounded), else the number.
    static func formatChars(_ n: Int64) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", locale: Locale(identifier: "en_US_POSIX"), Double(n) / 1_000_000) }
        if n >= 1_000 { return "\(n / 1_000)K" }
        return "\(n)"
    }

    /// "<used> / <limit> THIS MONTH", or "<used> THIS MONTH" without a limit; warn from 70 % of the
    /// limit, danger from 90 % (Kotlin's `(limit * 0.9).toLong()`, cut toward zero).
    static func usageLine(_ u: TranslationUsage) -> UsageLine {
        let used = u.charactersThisMonth
        guard let limit = u.monthlyLimit else {
            return UsageLine(text: "\(formatChars(used)) this month".uppercased(), tone: .normal)
        }
        let tone: UsageLine.Tone =
            if used >= Int64(Double(limit) * 0.9) { .danger }
            else if used >= Int64(Double(limit) * 0.7) { .warn }
            else { .normal }
        return UsageLine(text: "\(formatChars(used)) / \(formatChars(limit)) this month".uppercased(), tone: tone)
    }

    /// The stars' spoken label: "<displayName>: our rating <n> of 5" ("4", "2.5"); nil for an unrated one.
    static func ratingLabel(_ p: TranslationProvider) -> String? {
        guard let stars = p.qualityStars else { return nil }
        let spoken = stars.rounded() == stars ? String(Int(stars)) : String(stars)
        return "\(p.displayName): our rating \(spoken) of 5"
    }

    /// One star's look at `index` (0…4) for `stars` (`QualityStars`).
    enum Star: Equatable { case full, half, empty }

    static func star(_ index: Int, of stars: Float) -> Star {
        if stars >= Float(index + 1) { return .full }
        if stars >= Float(index) + 0.5 { return .half }
        return .empty
    }

    enum Tap: Equatable { case select, openKeySheet }

    /// What a tap on `row` does, decided on `config` as it is now (not as the row was drawn): a key
    /// provider without a key opens the key sheet — a key cleared meanwhile (in Settings) never
    /// selects a provider that cannot translate.
    static func tap(_ row: Row, config: TranslatorConfigState) -> Tap {
        guard row.provider.requiresApiKey else { return .select }
        return configured(row.provider, config) ? .select : .openKeySheet
    }
}

/// The usage line's colours (Android `WarnTone`, `DangerTone`; the same in every theme).
enum UsageTone {
    static let warn = UIColor(red: 0xB3 / 255, green: 0x7D / 255, blue: 0x1F / 255, alpha: 1)
    static let danger = UIColor(red: 0xB2 / 255, green: 0x3A / 255, blue: 0x2A / 255, alpha: 1)
}
