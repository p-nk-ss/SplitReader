import Foundation

/// Two languages, one translated into the other.
public struct LanguagePair: Hashable, Sendable {
    public let source: Language
    public let target: Language

    public init(_ source: Language, _ target: Language) {
        self.source = source
        self.target = target
    }
}

/// What an engine says about translating a pair now, without downloading anything. Offline HQ answers
/// `installed` or `missing`, an online engine `installed`; System (Apple) all four.
public enum PairReadiness: Sendable, Equatable {
    /// Translates now.
    case installed
    /// It can translate the pair, but what it needs is not downloaded: a pack, or System's languages
    /// (only iOS's own sheet downloads those).
    case missing
    /// It does not translate the pair on this device: nothing to download.
    case unsupported
    /// The system did not answer in time: nothing is known, neither "missing" nor "unsupported".
    case noAnswer
}
