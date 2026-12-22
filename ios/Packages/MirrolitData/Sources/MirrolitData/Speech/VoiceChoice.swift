import Foundation

/// One installed voice, as the output lists it (AVSpeechSynthesisVoice's fields the choice needs).
public struct VoiceInfo: Equatable, Sendable {
    public let identifier: String
    /// The voice's BCP-47 tag ("en-GB").
    public let language: String
    /// 1 default, 2 enhanced, 3 premium (AVSpeechSynthesisVoiceQuality's raw values).
    public let quality: Int
    public let isNovelty: Bool
    public let isPersonal: Bool

    public init(identifier: String, language: String, quality: Int = 1, isNovelty: Bool = false, isPersonal: Bool = false) {
        self.identifier = identifier
        self.language = language
        self.quality = quality
        self.isNovelty = isNovelty
        self.isPersonal = isPersonal
    }
}

/// The voice for a code (plan "Differs" 6). Pure.
public enum VoiceChoice {
    /// `system` (AVSpeechSynthesisVoice(language: code)) when it is there, speaks `code`'s language
    /// (its primary subtag) and is neither a novelty nor a personal voice. Else among `installed`
    /// without novelty and personal voices, compared on tags case-insensitively with "_" read as "-":
    ///   1. those whose tag equals `code`;
    ///   2. else those whose primary subtag equals `code`'s, preferring the tag of `deviceLanguage`
    ///      ("en-GB"), then the tag of `code`'s likely region (`Locale.Language(identifier: code)
    ///      .maximalIdentifier`'s region: "pt" → "pt-BR", "zh" → "zh-CN"), then any;
    ///   within the chosen group, the highest quality, then the smallest identifier.
    /// Nil for an empty code or when no voice speaks the language: never another language's voice.
    public static func choose(code: String, system: VoiceInfo?, installed: [VoiceInfo], deviceLanguage: String) -> String? {
        let tag = normalized(code)
        let primary = primarySubtag(tag)
        guard !primary.isEmpty else { return nil }
        if let system, takes(system: system, for: code) {
            return system.identifier
        }
        let sameLanguage = installed.filter { usable($0) && primarySubtag(normalized($0.language)) == primary }
        let exact = sameLanguage.filter { normalized($0.language) == tag }
        if !exact.isEmpty { return best(exact) }

        let device = normalized(deviceLanguage)
        let deviceGroup = sameLanguage.filter { normalized($0.language) == device }
        if !deviceGroup.isEmpty { return best(deviceGroup) }
        if let likely = likelyTag(code: code, primary: primary) {
            let likelyGroup = sameLanguage.filter { normalized($0.language) == likely }
            if !likelyGroup.isEmpty { return best(likelyGroup) }
        }
        return best(sameLanguage)
    }

    /// Whether `choose` takes `system` for `code`: neither a novelty nor a personal voice, and of
    /// `code`'s language (its primary subtag); false for an empty code. When it does not, the
    /// installed voices decide (the synthesizer lists them only then).
    public static func takes(system: VoiceInfo, for code: String) -> Bool {
        let primary = primarySubtag(normalized(code))
        return !primary.isEmpty && usable(system) && primarySubtag(normalized(system.language)) == primary
    }

    private static func usable(_ voice: VoiceInfo) -> Bool { !voice.isNovelty && !voice.isPersonal }

    /// Highest quality, then the smallest identifier; nil for an empty group.
    private static func best(_ voices: [VoiceInfo]) -> String? {
        voices.min { a, b in
            a.quality != b.quality ? a.quality > b.quality : a.identifier < b.identifier
        }?.identifier
    }

    private static func normalized(_ tag: String) -> String {
        tag.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    private static func primarySubtag(_ normalizedTag: String) -> String {
        String(normalizedTag.prefix { $0 != "-" })
    }

    /// `primary` + "-" + the region of `code`'s maximal identifier ("pt" → "pt-br"); nil without one.
    private static func likelyTag(code: String, primary: String) -> String? {
        let maximal = Locale.Language(identifier: code).maximalIdentifier
        guard let region = Locale.Language(identifier: maximal).region?.identifier, !region.isEmpty else {
            return nil
        }
        return normalized("\(primary)-\(region)")
    }
}
